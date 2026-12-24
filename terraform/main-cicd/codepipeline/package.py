"""Build one immutable Git release and prepare the CodeDeploy input artifact."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time

import yaml

VERSION = r"(0[.]([2-9]|[1-9][0-9]+)|[1-9][0-9]*[.](0|[1-9][0-9]*))[.](0|[1-9][0-9]*)"
CHARTS = Path("helm-charts")
HOOKS = Path("terraform/main-cicd/codedeploy")


def aws(*args):
    return json.loads(subprocess.check_output(["aws", *args, "--output", "json"], text=True))


def lookup(repo, tag):
    result = aws("ecr", "batch-get-image", "--repository-name", repo, "--image-ids", f"imageTag={tag}")
    if result["images"]:
        return result["images"][0]
    if not result["failures"] or result["failures"][0]["failureCode"] != "ImageNotFound":
        raise RuntimeError(result["failures"])
    return None


def build(projects, version, sha):
    tag = f"{version}-{sha}"
    pending = {}
    for name, spec in projects.items():
        repo = spec["repository"].split("/", 1)[1]
        if lookup(repo, tag):
            continue
        if lookup(repo, version):
            raise RuntimeError(f"{name}: version {version} is already bound to another commit")
        response = aws("codebuild", "start-build", "--project-name", spec["project"],
                       "--source-version", sha, "--environment-variables-override",
                       f"name=RELEASE_VERSION,value={version},type=PLAINTEXT",
                       f"name=RELEASE_COMMIT,value={sha},type=PLAINTEXT")
        job = response["build"]["id"]
        print(f"{name}: {job}", flush=True)
        pending[job] = name
    deadline = time.monotonic() + 6600
    while pending:
        if time.monotonic() > deadline:
            raise TimeoutError(list(pending))
        time.sleep(15)
        status = aws("codebuild", "batch-get-builds", "--ids", *pending)
        if status.get("buildsNotFound"):
            raise RuntimeError(status["buildsNotFound"])
        for job in status["builds"]:
            if job["buildStatus"] == "IN_PROGRESS":
                continue
            if job["buildStatus"] != "SUCCEEDED" or job.get("resolvedSourceVersion") != sha:
                raise RuntimeError(f"Failed or unexpected revision: {job['id']}")
            del pending[job["id"]]

    # Verify all images before assigning stable tags. Reuse completed builds on retry.
    release = {}
    manifests = {}
    for name, spec in projects.items():
        repo = spec["repository"].split("/", 1)[1]
        image = lookup(repo, tag)
        if not image:
            raise RuntimeError(f"Missing image {repo}:{tag}")
        digest = image["imageId"]["imageDigest"]
        if not re.fullmatch("sha256:[0-9a-f]{64}", digest):
            raise RuntimeError(f"Invalid digest for {repo}")
        existing = lookup(repo, version)
        if existing and existing["imageId"]["imageDigest"] != digest:
            raise RuntimeError(f"Immutable version conflict: {repo}:{version}")
        if not existing:
            manifests[repo] = image
        release[name] = dict(repository=spec["repository"], tag=version, digest=digest)
    for repo, image in manifests.items():
        aws("ecr", "put-image", "--repository-name", repo, "--image-tag", version,
            "--image-digest", image["imageId"]["imageDigest"], "--image-manifest", image["imageManifest"])
    return release


def package(projects, version, sha, chart_commit, bundle, frontend=None):
    if not re.fullmatch(VERSION, version) or not all(re.fullmatch("[0-9a-f]{40}", v) for v in (sha, chart_commit)):
        raise ValueError("Invalid release version or Git commit")
    if sha != chart_commit:
        raise ValueError("Use the same revision for chart and application")
    services = yaml.safe_load((CHARTS / "releases.yaml").read_text())["services"]
    if not services or len(services) != len(set(services)):
        raise ValueError("Expected a non-empty list of unique Helm releases")
    selected = {}
    for name in services:
        if (not re.fullmatch(r"[a-z]([a-z0-9-]{0,61}[a-z0-9])?", name)
                or name == "default" or name.startswith("kube-")):
            raise ValueError(f"Invalid chart name: {name}")
        src = CHARTS / name
        metadata = yaml.safe_load((src / "Chart.yaml").read_text())
        values = yaml.safe_load((src / "values.yaml").read_text())
        if metadata["name"] != name or metadata["type"] != "application":
            raise ValueError(f"Invalid service chart: {name}")
        image = values["image"]
        if image["source"] == "ecr":
            selected[name] = projects[name]
        elif image["source"] != "external" or not image["repository"] or not image["tag"]:
            raise ValueError(f"Invalid external image: {name}")

    images = build(selected, version, sha)
    for name in services:
        dst = bundle / "charts" / name
        shutil.copytree(CHARTS / name, dst, ignore=shutil.ignore_patterns("charts", "Chart.lock"))
        shutil.copytree(CHARTS / "common", dst / "charts/common")
        metadata = yaml.safe_load((dst / "Chart.yaml").read_text())
        metadata.update(version=version, appVersion=version)
        (dst / "Chart.yaml").write_text(yaml.safe_dump(metadata, sort_keys=False))
        values = yaml.safe_load((dst / "values.yaml").read_text())
        if name == "frontend" and frontend and values["ingress"]["enabled"]:
            # The infrastructure template also supports releases predating named ALBs.
            settings, template = frontend
            values["ingress"].update(settings)
            shutil.copyfile(template, dst / "templates/ingress.yaml")
        if name in images:
            values["image"].update(images[name])
        values.update(sourceCommit=sha, chartCommit=chart_commit)
        (dst / "values.yaml").write_text(yaml.safe_dump(values, sort_keys=False))

    (bundle / "releases.txt").write_bytes(("\n".join(services) + "\n").encode())
    for filename in ("appspec.yml", "deploy.sh"):
        shutil.copyfile(HOOKS / filename, bundle / filename)
    (bundle / "deploy.sh").chmod(0o755)
    print(f"Prepared {version}: {', '.join(services)}")


if __name__ == "__main__":
    settings = json.loads(Path("/tmp/frontend.json").read_text())
    package(json.loads(Path("/tmp/projects.json").read_text()), os.environ["RELEASE_VERSION"],
            os.environ["RELEASE_COMMIT"], os.environ["CHART_COMMIT"], Path("bundle"),
            (settings, Path("/tmp/frontend-ingress.yaml")) if settings else None)
