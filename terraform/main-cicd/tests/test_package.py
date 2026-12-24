"""Offline release integration checks from repository root."""
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "codepipeline"))
import package

SHA = "a" * 40
DIGEST = "sha256:" + "b" * 64
VERSION = "0.2.0"


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        self.services = yaml.safe_load((package.CHARTS / "releases.yaml").read_text())["services"]
        self.projects = {
            name: dict(project=name, repository="test.ecr/" + name)
            for name in self.services if name != "redis-cart"
        }
        self.registry = {}
        self.jobs = []
        self.status = "SUCCEEDED"

    def aws(self, service, action, *args):
        def arg(key):
            return args[args.index("--" + key) + 1]
        if action == "start-build":
            self.assertEqual(arg("source-version"), SHA)
            name = arg("project-name")
            self.jobs.append(name)
            return {"build": {"id": name}}
        if action == "batch-get-builds":
            for name in self.jobs:
                self.registry[name, f"{VERSION}-{SHA}"] = DIGEST
            return {"builds": [dict(id=k, buildStatus=self.status, resolvedSourceVersion=SHA) for k in self.jobs]}
        repo = arg("repository-name")
        if action == "put-image":
            self.registry[repo, arg("image-tag")] = arg("image-digest")
            return {}
        self.assertEqual(action, "batch-get-image")
        digest = self.registry.get((repo, arg("image-ids").split("=")[1]))
        if not digest:
            return {"images": [], "failures": [{"failureCode": "ImageNotFound"}]}
        return {"images": [{"imageId": {"imageDigest": digest}, "imageManifest": "{}"}]}

    @patch("time.sleep")
    def test_deployment(self, _):
        with tempfile.TemporaryDirectory() as tmp, patch.object(package, "aws", self.aws):
            bundle = Path(tmp)
            package.package(self.projects, VERSION, SHA, SHA, bundle)
            self.assertEqual(set(self.jobs), set(self.projects))
            self.jobs.clear()
            package.build(self.projects, VERSION, SHA)
            self.assertFalse(self.jobs)
            self.assertTrue((bundle / "appspec.yml").exists())
            if os.name == "posix":
                self.assertTrue((bundle / "deploy.sh").stat().st_mode & 0o111)
            self.assertEqual((bundle / "releases.txt").read_text().splitlines(), self.services)
            overrides = bundle / "overrides.yaml"
            overrides.write_text("""replicas: 0
nodeSelector: {pool: web}
tolerations: [{key: workload, operator: Equal, value: web, effect: NoSchedule}]
affinity: {nodeAffinity: {}}
""")
            for name in self.services:
                chart = str(bundle / "charts" / name)
                subprocess.run(["helm", "lint", chart], check=True, stdout=subprocess.PIPE)
                cmd = ["helm", "template", "online-boutique-" + name, chart, "--namespace", "application"]
                if name == "frontend":
                    cmd.extend(["-f", str(overrides)])
                docs = {d["kind"]: d for d in yaml.safe_load_all(subprocess.check_output(cmd))}
                for resource in docs.values():
                    self.assertEqual(resource["metadata"]["namespace"], "application")
                if name == "loadgenerator":
                    self.assertNotIn("Service", docs)
                else:
                    self.assertEqual(docs["Service"]["metadata"]["name"], name)
                spec = docs["Deployment"]["spec"]
                pod = spec["template"]["spec"]
                image = pod["containers"][0]["image"]
                if name in self.projects:
                    self.assertEqual(image, f"test.ecr/{name}:{VERSION}@{DIGEST}")
                else:
                    self.assertEqual(image, "redis:7.4-alpine")
                if name == "frontend":
                    self.assertEqual(docs["Ingress"]["metadata"]["annotations"]["alb.ingress.kubernetes.io/scheme"],
                                     "internet-facing")
                    self.assertEqual(spec["replicas"], 0)
                    self.assertEqual(pod["tolerations"][0]["effect"], "NoSchedule")
                    self.assertIn("nodeAffinity", pod["affinity"])
                    self.assertEqual(pod["nodeSelector"], {"pool": "web", "kubernetes.io/arch": "arm64"})
                else:
                    self.assertNotIn("tolerations", pod)

    def test_all_service_namespaces(self):
        # Verify DNS and the deploy hook for every chart.
        with tempfile.TemporaryDirectory() as tmp, patch.object(package, "build") as build:
            root = Path(tmp)
            src = root / "helm-charts"
            src.mkdir()
            services = self.services + [name for name in ("shoppingassistantservice", "loadgenerator")
                                        if name not in self.services]
            for name in ["common", *services]:
                (src / name).symlink_to((package.CHARTS / name).resolve(), target_is_directory=True)
            (src / "releases.yaml").write_text(yaml.safe_dump({"services": services}))
            projects = {name: {} for name in services if name != "redis-cart"}
            build.return_value = {n: dict(repository="test.ecr/" + n, tag=VERSION, digest=DIGEST)
                                  for n in projects}
            bundle = root / "bundle"
            with patch.object(package, "CHARTS", src):
                package.package(projects, VERSION, SHA, SHA, bundle)
            for service in services:
                rendered = subprocess.check_output(["helm", "template", "test", "--namespace", "application",
                                                    str(bundle / "charts" / service)])
                for obj in yaml.safe_load_all(rendered):
                    self.assertEqual(obj["metadata"]["namespace"], "application")
                    if obj["kind"] != "Deployment":
                        continue
                    for env in obj["spec"]["template"]["spec"]["containers"][0]["env"]:
                        if env["name"].endswith("_ADDR") and env["name"] != "COLLECTOR_SERVICE_ADDR":
                            host, port = env["value"].split(":")
                            target = host.split(".")[0]
                            self.assertIn(target, services)
                            self.assertEqual(host, f"{target}.application.svc.cluster.local")
                            values = yaml.safe_load((src / target / "values.yaml").read_text())
                            self.assertEqual(int(port), values.get("servicePort", values["port"]))

            # Run the packaged hook with Bash functions intercepting AWS and Helm.
            (bundle / "target.txt").write_text(
                "ap-northeast-2\ntest\n" + ",".join(services) + "\nonline-boutique\n10m\n5\ntrue\n", newline="\n")
            stub = """
aws() { :; }
helm() { echo "$*"; }
source "$0"
"""
            cmd = ["bash", "-c", stub, (bundle / "deploy.sh").as_posix()]
            lines = subprocess.check_output(cmd, text=True).splitlines()
            installs = [line for line in lines if line.startswith("upgrade ")]
            self.assertEqual(len(installs), len(services))
            for name, line in zip(services, installs):
                self.assertIn(f"--namespace application --create-namespace", line)
            (bundle / "releases.txt").write_text("frontend\nunknown\n")
            failed = subprocess.run(cmd, text=True, capture_output=True)
            self.assertNotEqual(failed.returncode, 0)
            self.assertNotIn("upgrade ", failed.stdout)

    def test_webhook_retries(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = root / "deploy.sh"
            script.write_bytes((package.HOOKS / "deploy.sh").read_bytes())
            (root / "target.txt").write_text("ap-northeast-2\ntest\nfrontend\napp\n10m\n5\ntrue\n", newline="\n")
            (root / "releases.txt").write_text("frontend\n", newline="\n")
            stub = """
aws() { :; }
sleep() { :; }
helm() {
  if [[ $1 != upgrade ]]; then return 0; fi
  echo attempt >> attempts
  if [[ $failure == transient && -f retry ]]; then return 0; fi
  touch retry
  if [[ $failure == other ]]; then echo 'access denied' >&2; else
    echo 'no endpoints available for service "aws-load-balancer-webhook-service"' >&2
  fi
  return 1
}
failure=$1
source "$0"
"""
            for mode, attempts, result in [("transient", 2, 0), ("persistent", 4, 1), ("other", 1, 1)]:
                with self.subTest(mode=mode):
                    log = root / "attempts"
                    log.write_text("")
                    (root / "retry").unlink(missing_ok=True)
                    run = subprocess.run(["bash", "-c", stub, script.as_posix(), mode], capture_output=True)
                    self.assertEqual(run.returncode, result, run.stderr)
                    self.assertEqual(len(log.read_text().splitlines()), attempts)

    def test_single_service(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(package, "build") as build:
            root = Path(tmp)
            src = root / "helm-charts"
            src.mkdir()
            for name in ["common", "frontend"]:
                (src / name).symlink_to((package.CHARTS / name).resolve(), target_is_directory=True)
            (src / "releases.yaml").write_text("services: [frontend]\n")
            build.return_value = {"frontend": dict(repository="test.ecr/frontend", tag=VERSION, digest=DIGEST)}
            settings = dict(loadBalancerName="dev-aiops-seoul-alb-ext-frontend",
                            certificateArn="arn:aws:acm:ap-northeast-2:123456789012:certificate/00000000-0000-0000-0000-000000000000",
                            targetGroupArn="arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:targetgroup/dev-aiops-seoul-tg-frontend/1234567890abcdef",
                            securityGroups=["sg-12345678"])
            with patch.object(package, "CHARTS", src):
                package.package(self.projects, VERSION, SHA, SHA, root / "bundle",
                                (settings, src / "frontend/templates/ingress.yaml"))
            chart = root / "bundle/charts/frontend"
            rendered = subprocess.check_output(["helm", "template", "test", str(chart), "--namespace", "application"])
            docs = {doc["kind"]: doc for doc in yaml.safe_load_all(rendered)}
            annotations = docs["Ingress"]["metadata"]["annotations"]
            prefix = "alb.ingress.kubernetes.io/"
            self.assertEqual(annotations[prefix + "load-balancer-name"], settings["loadBalancerName"])
            self.assertEqual(json.loads(annotations[prefix + "listen-ports"]), [{"HTTPS": 443}])
            self.assertEqual(annotations[prefix + "certificate-arn"], settings["certificateArn"])
            action = json.loads(annotations[prefix + "actions.forward-frontend"])
            self.assertEqual(action["targetGroupARN"], settings["targetGroupArn"])
            binding = docs["TargetGroupBinding"]["spec"]
            self.assertEqual(binding["targetGroupARN"], action["targetGroupARN"])
            self.assertEqual(binding["serviceRef"], {"name": "frontend", "port": 80})
            bootstrap = subprocess.check_output(["helm", "template", "test", str(chart),
                                                 "--namespace", "application", "--set-string", "ingress.certificateArn="])
            ingress = next(obj for obj in yaml.safe_load_all(bootstrap) if obj["kind"] == "Ingress")
            annotations = ingress["metadata"]["annotations"]
            self.assertNotIn(prefix + "certificate-arn", annotations)
            self.assertEqual(json.loads(annotations[prefix + "listen-ports"]), [{"HTTP": 80}])
            build.assert_called_once_with({"frontend": self.projects["frontend"]}, VERSION, SHA)
            self.assertEqual((root / "bundle/releases.txt").read_text(), "frontend\n")

    def test_legacy_sources_rejected_before_build(self):
        with self.assertRaises(ValueError):
            package.package(self.projects, "0.1.0", SHA, SHA, Path("."))

    @patch("time.sleep")
    def test_failed_or_conflicting_release(self, _):
        with patch.object(package, "aws", self.aws):
            self.status = "FAILED"
            with self.assertRaises(RuntimeError):
                package.build(self.projects, VERSION, SHA)
            self.registry["frontend", VERSION] = "sha256:" + "c" * 64
            with self.assertRaises(RuntimeError):
                package.build(self.projects, VERSION, SHA)
            with self.assertRaises(ValueError):
                package.package(self.projects, VERSION, SHA, "b"*40, Path("."))


if __name__ == "__main__":
    unittest.main()
