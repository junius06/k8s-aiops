"""Offline release integration checks from repository root."""
from pathlib import Path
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
VERSION = "0.1.1"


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
                cmd = ["helm", "template", "online-boutique-" + name, chart]
                if name == "frontend":
                    cmd.extend(["-f", str(overrides)])
                docs = {d["kind"]: d for d in yaml.safe_load_all(subprocess.check_output(cmd))}
                self.assertEqual(docs["Service"]["metadata"]["name"], name)
                spec = docs["Deployment"]["spec"]
                pod = spec["template"]["spec"]
                image = pod["containers"][0]["image"]
                if name in self.projects:
                    self.assertEqual(image, f"test.ecr/{name}:{VERSION}@{DIGEST}")
                else:
                    self.assertEqual(image, "redis:7.4-alpine")
                if name == "frontend":
                    self.assertEqual(spec["replicas"], 0)
                    self.assertEqual(pod["tolerations"][0]["effect"], "NoSchedule")
                    self.assertIn("nodeAffinity", pod["affinity"])
                    self.assertEqual(pod["nodeSelector"], {"pool": "web", "kubernetes.io/arch": "arm64"})
                else:
                    self.assertNotIn("tolerations", pod)

    def test_single_service(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(package, "build") as build:
            root = Path(tmp)
            src = root / "helm-charts"
            src.mkdir()
            for name in ["common", "frontend"]:
                (src / name).symlink_to((package.CHARTS / name).resolve(), target_is_directory=True)
            (src / "releases.yaml").write_text("services: [frontend]\n")
            build.return_value = {"frontend": dict(repository="test.ecr/frontend", tag=VERSION, digest=DIGEST)}
            with patch.object(package, "CHARTS", src):
                package.package(self.projects, VERSION, SHA, SHA, root / "bundle")
            build.assert_called_once_with({"frontend": self.projects["frontend"]}, VERSION, SHA)
            self.assertEqual((root / "bundle/releases.txt").read_text(), "frontend\n")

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
