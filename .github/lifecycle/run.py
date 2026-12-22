"""Run start or stop against only the workflow's two S3-backed roots."""
import json
import os
import re
import subprocess
import time
from pathlib import Path

from prepare import BUCKET, REGION

WORK = Path(os.environ["WORK"])
INFRA, CICD = WORK / "main-infra", WORK / "main-cicd"


def run(*args, capture=False):
    result = subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE if capture else None)
    if capture:
        return result.stdout.strip()


def aws(*args):
    return json.loads(run("aws", *args, "--output", "json", capture=True))


def tf(root, *args, capture=False):
    return run("terraform", f"-chdir={root}", *args, capture=capture)


def outputs(root):
    return {k: v["value"] for k, v in json.loads(tf(root, "output", "-json", capture=True)).items()}


def init(root):
    key = f"actions/dev/{root.name}/terraform.tfstate"
    tf(root, "init", "-input=false", "-reconfigure", f"-backend-config=key={key}")
    backend = json.loads((root / ".terraform/terraform.tfstate").read_text())["backend"]
    config = backend["config"]
    if (backend["type"] != "s3" or config["bucket"] != BUCKET or config["key"] != key
            or not config["use_lockfile"] or tf(root, "workspace", "show", capture=True) != "default"):
        raise RuntimeError("Unexpected Terraform backend")
    tf(root, "validate")


def connect(cluster):
    run("aws", "eks", "update-kubeconfig", "--name", cluster, "--region", REGION,
        "--kubeconfig", os.environ["KUBECONFIG"])


def ready(cluster, addons):
    run("aws", "eks", "wait", "cluster-active", "--name", cluster)
    groups = aws("eks", "list-nodegroups", "--cluster-name", cluster)["nodegroups"]
    if not groups:
        raise RuntimeError("No managed node group")
    for group in groups:
        run("aws", "eks", "wait", "nodegroup-active", "--cluster-name", cluster,
            "--nodegroup-name", group)
    for addon in addons:
        run("aws", "eks", "wait", "addon-active", "--cluster-name", cluster, "--addon-name", addon)
    connect(cluster)
    run("kubectl", "wait", "--for=condition=Ready", "node", "--all", "--timeout=10m")
    run("kubectl", "rollout", "status", "-n", "kube-system", "deployment/coredns", "--timeout=10m")


def release(pipeline):
    tags = run("git", "tag", "--merged", "HEAD", "--sort=-version:refname", capture=True)
    version = next((v for v in tags.splitlines() if re.fullmatch(
        r"(0\.[1-9][0-9]*|[1-9][0-9]*\.(0|[1-9][0-9]*))\.(0|[1-9][0-9]*)", v)), None)
    if not version:
        raise RuntimeError("No release tag >= 0.1.0 reachable from main")
    commit = run("git", "rev-parse", f"refs/tags/{version}^{{commit}}", capture=True)
    # The legacy 0.1.0 commit predates Helm. Use the workflow revision for its charts.
    chart = os.environ["GITHUB_SHA"] if version == "0.1.0" else commit
    execution = aws("codepipeline", "start-pipeline-execution", "--name", pipeline,
                    "--source-revisions", f"actionName=Source,revisionType=COMMIT_ID,revisionValue={chart}",
                    "--variables", f"name=ReleaseVersion,value={version}",
                    f"name=ReleaseCommit,value={commit}")["pipelineExecutionId"]
    print(f"{pipeline} {version} {commit} execution={execution}", flush=True)
    deadline = time.monotonic() + 150 * 60
    while time.monotonic() < deadline:
        status = aws("codepipeline", "get-pipeline-execution", "--pipeline-name", pipeline,
                     "--pipeline-execution-id", execution)["pipelineExecution"]["status"]
        if status == "Succeeded":
            return
        if status not in ("InProgress", "Stopping", "Queued"):
            raise RuntimeError(f"Pipeline {execution}: {status}")
        time.sleep(20)
    raise TimeoutError(execution)


def releases(config):
    names = json.loads(run("helm", "list", "--all", "--all-namespaces",
                           "--output", "json", capture=True))
    return {(item["namespace"], item["name"]): item["status"] for item in names
            if item["name"].startswith(config["prefix"] + "-")}


def start(config):
    tf(INFRA, "apply", "-auto-approve", "-lock-timeout=5m")
    cluster, = outputs(INFRA)["eks_cluster_endpoints"]
    ready(cluster, config["addons"])
    tf(CICD, "apply", "-auto-approve", "-lock-timeout=5m")
    info = outputs(CICD)
    if info["eks_deployment"] != {"cluster": cluster, "enabled": True}:
        raise RuntimeError("Missing EKS deploy stage")
    release(info["pipeline_name"]["pipeline"])
    installed = releases(config)
    for service in config["services"]:
        if installed.get((service, f"{config['prefix']}-{service}")) != "deployed":
            raise RuntimeError(f"Missing Helm deployment: {service}")
        run("kubectl", "-n", service, "rollout", "status",
            f"deployment/{service}", "--timeout=5m")


def uninstall(config):
    installed = releases(config)
    prefix = config["prefix"] + "-"
    # Only the matching service namespace or the previous default namespace is ours.
    known = {p.parent.name for p in Path("helm-charts").glob("*/Chart.yaml")
             if p.parent.name != "common"}
    allowed = {(ns, prefix + service) for service in known for ns in (service, "default")}
    if installed.keys() - allowed:
        raise RuntimeError("Unexpected Helm release or namespace under the configured prefix")
    order = list(reversed(config["services"])) + sorted(known - set(config["services"]))
    for service in order:
        name = prefix + service
        for namespace in (service, "default"):
            if (namespace, name) in installed:
                run("helm", "uninstall", name, "-n", namespace, "--wait", "--timeout", "10m")
    if releases(config):
        raise RuntimeError("Helm releases remain")
    objects = json.loads(run("kubectl", "get", "deployment,service,serviceaccount,pod",
                             "--all-namespaces", "-o", "json", capture=True))
    for obj in objects["items"]:
        meta = obj["metadata"]
        ns = meta["namespace"]
        release = meta.get("annotations", {}).get("meta.helm.sh/release-name")
        app = meta.get("labels", {}).get("app", "")
        if (ns, release) in allowed or (ns, prefix + app) in allowed:
            raise RuntimeError(f"Application resource remains: {ns}/{meta['name']}")


def managed(root):
    raw = tf(root, "state", "pull", capture=True)
    state = json.loads(raw) if raw else {}
    return [r for r in state.get("resources", []) if r["mode"] == "managed" and r["instances"]]


def verify_empty(root):
    if managed(root):
        raise RuntimeError(f"{root.name} still has managed resources")


def stop(config):
    resources = managed(INFRA)
    apps = managed(CICD)
    if not resources and not apps:
        print("No resources in the workflow states.")
        return
    clusters = [i["attributes"]["name"] for r in resources if r["type"] == "aws_eks_cluster"
                for i in r["instances"]]
    if not clusters:
        if apps:
            raise RuntimeError("Missing EKS state with CI/CD resources still present")
        # An interrupted infra apply or destroy can leave just IAM and VPC resources.
        destroy_infra()
        return
    cluster, = clusters
    cicd = outputs(CICD) if apps else {}
    if cicd.get("eks_deployment", {}).get("cluster", cluster) != cluster:
        raise RuntimeError("Mismatched EKS state")
    pipeline = cicd.get("pipeline_name", {}).get("pipeline")
    if pipeline:
        executions = aws("codepipeline", "list-pipeline-executions", "--pipeline-name", pipeline)
        if any(e["status"] in ("InProgress", "Stopping", "Queued")
               for e in executions["pipelineExecutionSummaries"]):
            raise RuntimeError("Wait for the running deployment before stopping")
    connect(cluster)
    uninstall(config)
    if apps:
        tf(CICD, "destroy", "-auto-approve", "-lock-timeout=5m")
    verify_empty(CICD)
    uninstall(config)
    destroy_infra()


def destroy_infra():
    # A regular apply would recreate the infrastructure. Apply only the saved destroy plan.
    tf(INFRA, "plan", "-destroy", "-out=stop.tfplan", "-lock-timeout=5m")
    tf(INFRA, "apply", "-lock-timeout=5m", "stop.tfplan")
    verify_empty(INFRA)


if __name__ == "__main__":
    for root in (INFRA, CICD):
        init(root)
    config = json.loads((WORK / "config.json").read_text())
    {"start": start, "stop": stop}[os.environ["OPERATION"]](config)
