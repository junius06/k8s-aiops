"""Build a disposable Terraform working tree for the manual dev environment."""
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

import yaml

BUCKET = "k8s-aiops-terraform"
ARTIFACT_BUCKET = "k8s-aiops-artifacts"
REGION = "ap-northeast-2"


def aws(*args):
    return subprocess.check_output(["aws", *args, "--output", "text"], text=True).strip()


def read(path):
    return yaml.safe_load(path.read_text())


def write(path, data):
    path.write_text(yaml.safe_dump(data, sort_keys=False, width=1024))


def prepare(work, operation):
    if operation not in ("start", "stop") or os.environ["AWS_REGION"] != REGION:
        raise ValueError("Unexpected operation or region")
    selection = os.environ.get("ROOT_MODULE", "all")
    source = Path("terraform")
    settings = dict(re.findall(r'^([a-z_]+)\s*=\s*"([^"]+)"', (
        source / "main-infra/dev.auto.tfvars").read_text(), re.M))
    account = aws("sts", "get-caller-identity", "--query", "Account")
    if (settings["account_id"] != account or settings["region"] != REGION
            or settings["env"] != "dev"):
        raise ValueError("Wrong account, region or environment")
    if aws("s3api", "get-bucket-versioning", "--bucket", BUCKET,
           "--expected-bucket-owner", account, "--query", "Status") != "Enabled":
        raise ValueError("Backend bucket versioning must be enabled")

    work.mkdir(mode=0o700 if os.name == "posix" else 0o777)
    for name in ("main-infra", "main-addons", "main-cicd", "modules"):
        shutil.copytree(source / name, work / name, ignore=shutil.ignore_patterns(
            ".terraform", "*.tfstate*", "terraform.tfvars", "*.auto.tfvars*", "tests"))
    infra, cicd = work / "main-infra", work / "main-cicd"
    frontend = Path("helm-charts/frontend/templates/ingress.yaml")
    shutil.copyfile(frontend, cicd / "frontend-ingress.yaml")
    # Use the existing project name and canonical state key for each root.
    for root in (infra, work / "main-addons", cicd):
        backend = dict(bucket=BUCKET, region=REGION, encrypt=True, use_lockfile=True,
                       key=f"{root.name}/terraform.tfstate",
                       expected_bucket_owner=account)
        (root / "backend_override.tf.json").write_text(json.dumps({
            "terraform": {"backend": {"s3": backend}}}))
        (root / "terraform.tfvars.json").write_text(json.dumps(settings))
    cicd_settings = {**settings, "artifact_bucket_name": ARTIFACT_BUCKET}
    frontend_host = os.getenv("FRONTEND_HOST", "").strip()
    certificate = os.getenv("FRONTEND_CERTIFICATE_ARN", "").strip()
    if operation == "start" and selection in ("all", "main-cicd") and (frontend_host or certificate):
        if not re.fullmatch(r"(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}", frontend_host):
            raise ValueError("Set FRONTEND_HOST to the DNS name covered by the certificate")
        if not re.fullmatch(fr"arn:aws:acm:{REGION}:{account}:certificate/[0-9a-f-]{{36}}", certificate):
            raise ValueError("Set FRONTEND_CERTIFICATE_ARN to an ACM certificate in the deployment account and region")
        cicd_settings["frontend_certificate_arn"] = certificate
    (infra / "frontend.auto.tfvars.json").write_text(json.dumps({"frontend_https": True}))
    (cicd / "terraform.tfvars.json").write_text(json.dumps(cicd_settings))

    eks_file = infra / "eks/eks-svc-cluster-01.yaml"
    eks = read(eks_file)
    version = eks["eks_cluster_version"]
    template, = eks["eks_launch_template"]
    group, = eks["eks_node_group"]
    if operation == "start" and selection in ("all", "main-infra"):
        ami = aws("ssm", "get-parameter", "--name",
                  f"/aws/service/eks/optimized-ami/{version}/amazon-linux-2023/arm64/standard/recommended/image_id",
                  "--query", "Parameter.Value")
        if not re.fullmatch(r"ami-[0-9a-f]+", ami):
            raise ValueError("Missing EKS ARM64 AMI")
        template["eks_launch_template_ami"] = ami
    for addon in eks["eks_cluster_addon"]:
        # Let EKS select a compatible version for a newly created cluster.
        addon["version"] = None
    write(eks_file, eks)

    deploy_file = cicd / "codedeploy/values.yaml"
    deploy = read(deploy_file)
    deploy["enabled"] = "true"
    deploy["runner"]["subnet_name"] = group["eks_node_group_subnets"][0]
    deploy["eks"]["cluster"] = eks["eks_cluster_name"]
    write(deploy_file, deploy)
    pipeline_file = cicd / "codepipeline/pipeline.yaml"
    pipeline = read(pipeline_file)
    # The workflow starts and tracks exactly one execution, including on retries.
    pipeline["initial_release"]["enabled"] = False
    write(pipeline_file, pipeline)
    # Store deletion flags at creation time, only for this disposable environment.
    (cicd / "ephemeral_override.tf").write_text(
        'resource "aws_ecr_repository" "build" { force_delete = true }\n')
    (work / "modules/artifact-store/ephemeral_override.tf").write_text(
        'resource "aws_s3_bucket" "this" { force_destroy = true }\n')
    services = read(Path("helm-charts/releases.yaml"))["services"]
    targets = []
    if operation == "start" and selection == "main-addons":
        scalers = read(work / "main-addons/helm/keda-scalers.yaml")["helm_values"]["scaledObjects"]
        targets = [item["targetDeployment"] for item in scalers.values()]
    (work / "config.json").write_text(json.dumps({
        "cluster": re.sub(r"\$\{(\w+)\}", lambda m: settings[m[1]], eks["eks_cluster_name"]),
        "account": account,
        "frontend_host": frontend_host,
        "frontend_alb": "{env}-{project}-{region_name}-alb-ext-frontend".format(**settings),
        "project": settings["project"],
        "prefix": deploy["eks"]["release_prefix"],
        "services": services, "scaler_targets": targets, "addons": [a["name"] for a in eks["eks_cluster_addon"]],
    }))


if __name__ == "__main__":
    prepare(Path(os.environ["WORK"]), os.environ["OPERATION"])
