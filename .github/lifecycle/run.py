"""Run start or stop against only the workflow's three S3-backed roots."""
import json
import os
import re
import subprocess
import tempfile
import time
import traceback
from pathlib import Path

import frontend_tls
from prepare import ARTIFACT_BUCKET, BUCKET, REGION

WORK = Path(os.environ["WORK"])
INFRA, ADDONS, CICD = ROOTS = tuple(WORK / name for name in ("main-infra", "main-addons", "main-cicd"))
NAMESPACE = "application"
LOCK_TIMEOUT = "15m"


def run(*args, capture=False):
    result = subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE if capture else None)
    if capture:
        return result.stdout.strip()


def aws(*args):
    return json.loads(run("aws", *args, "--output", "json", capture=True))


def tf(root, *args, capture=False):
    if args[0] in ("apply", "destroy"):
        print(f"Terraform {args[0]}: {root.name}", flush=True)
    return run("terraform", f"-chdir={root}", *args, capture=capture)


def outputs(root):
    return {k: v["value"] for k, v in json.loads(tf(root, "output", "-json", capture=True)).items()}


def init(root):
    key = f"{root.name}/terraform.tfstate"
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


def report_pipeline_failure(pipeline, execution):
    actions = aws("codepipeline", "list-action-executions", "--pipeline-name", pipeline,
                  "--filter", f"pipelineExecutionId={execution}")
    for action in actions["actionExecutionDetails"]:
        if action["status"] != "Failed":
            continue
        result = action.get("output", {}).get("executionResult", {})
        job = result.get("externalExecutionId", "")
        print(f"Failed: {action['stageName']}/{action['actionName']} {job} "
              f"{result.get('errorDetails', {}).get('code', '')}", flush=True)
        if action["actionName"] != "Build" or not job:
            continue
        for build in aws("codebuild", "batch-get-builds", "--ids", job)["builds"]:
            logs = build.get("logs", {})
            print(f"Package logs: {logs.get('deepLink', '')}", flush=True)
            if not logs.get("groupName") or not logs.get("streamName"):
                continue
            # Only expose child build IDs, never raw CloudWatch log contents.
            events = aws("logs", "filter-log-events", "--log-group-name", logs["groupName"],
                         "--log-stream-names", logs["streamName"],
                         "--filter-pattern", '"Failed or unexpected revision"')
            ids = sorted(set(re.findall(
                r"Failed or unexpected revision: ([\w.-]+:[0-9a-f-]{36})",
                "\n".join(event["message"] for event in events["events"]))))
            if ids:
                for child in aws("codebuild", "batch-get-builds", "--ids", *ids)["builds"]:
                    phases = [p["phaseType"] for p in child.get("phases", [])
                              if p.get("phaseStatus") in ("FAILED", "FAULT", "TIMED_OUT")]
                    print(f"Service build: {child['id']} {child['buildStatus']} {phases} "
                          f"{child.get('logs', {}).get('deepLink', '')}", flush=True)


def pipeline_status(pipeline, execution):
    # Capture stderr only for this lookup so release can identify the AWS error code.
    result = subprocess.run(
        ["aws", "codepipeline", "get-pipeline-execution", "--pipeline-name", pipeline,
         "--pipeline-execution-id", execution, "--output", "json"],
        check=True, text=True, capture_output=True)
    return json.loads(result.stdout)["pipelineExecution"]["status"]


def release(pipeline):
    tags = run("git", "tag", "--merged", "HEAD", "--sort=-version:refname", capture=True)
    version = next((v for v in tags.splitlines() if re.fullmatch(
        r"(0\.(?:[2-9]|[1-9][0-9]+)|[1-9][0-9]*\.(0|[1-9][0-9]*))\.(0|[1-9][0-9]*)", v)), None)
    if not version:
        raise RuntimeError("No release tag >= 0.2.0 reachable from main")
    commit = run("git", "rev-parse", f"refs/tags/{version}^{{commit}}", capture=True)
    execution = aws("codepipeline", "start-pipeline-execution", "--name", pipeline,
                    "--source-revisions", f"actionName=Source,revisionType=COMMIT_ID,revisionValue={commit}",
                    "--variables", f"name=ReleaseVersion,value={version}",
                    f"name=ReleaseCommit,value={commit}")["pipelineExecutionId"]
    print(f"{pipeline} {version} {commit} execution={execution}", flush=True)
    deadline = time.monotonic() + 150 * 60
    # The new execution can briefly be invisible to GetPipelineExecution.
    retry_delays = iter((2, 4, 8, 16, 30, 30))
    time.sleep(5)
    while time.monotonic() < deadline:
        try:
            status = pipeline_status(pipeline, execution)
        except subprocess.CalledProcessError as error:
            delay = next(retry_delays, None)
            if delay is None or "(PipelineExecutionNotFoundException)" not in (error.stderr or ""):
                if error.stderr:
                    print(error.stderr, flush=True)
                raise
            print(f"Execution {execution} not visible yet. Retrying in {delay}s", flush=True)
            time.sleep(delay)
            continue
        # After the first successful lookup, a missing execution is unexpected.
        retry_delays = iter(())
        if status == "Succeeded":
            return
        if status not in ("InProgress", "Stopping", "Queued"):
            try:
                report_pipeline_failure(pipeline, execution)
            except (subprocess.CalledProcessError, ValueError, KeyError) as error:
                print(f"Pipeline diagnostics unavailable: {type(error).__name__}", flush=True)
            raise RuntimeError(f"Pipeline {execution}: {status}")
        time.sleep(20)
    raise TimeoutError(execution)


def releases(config):
    names = json.loads(run("helm", "list", "--all", "--all-namespaces",
                           "--output", "json", capture=True))
    return {(item["namespace"], item["name"]): item["status"] for item in names
            if item["name"].startswith(config["prefix"] + "-")}


def reuse_artifacts(account):
    # Never change ownership of a bucket already managed by this state.
    if attributes(managed(CICD), "aws_s3_bucket"):
        return False
    result = subprocess.run(
        ["aws", "s3api", "get-bucket-location", "--bucket", ARTIFACT_BUCKET,
         "--expected-bucket-owner", account, "--output", "json"],
        capture_output=True, text=True)
    if result.returncode and "(NoSuchBucket)" in result.stderr:
        return False
    if result.returncode:
        raise RuntimeError(result.stderr)
    if json.loads(result.stdout)["LocationConstraint"] != REGION:
        raise RuntimeError("Artifact bucket is outside the deployment region")
    return True


def adopt_https_rule(config):
    # One-time migration from the manually enabled listener. Only consider the
    # ALB group already owned by this Terraform backend, never a name-only match.
    prefix = config["frontend_alb"].removesuffix("-alb-ext-frontend")
    resources = managed(INFRA)
    groups = [g["id"] for g in attributes(resources, "aws_security_group")
              if g.get("name") == prefix + "-sg-alb"]
    if not groups:
        return
    group, = groups
    if any(rule.get("security_group_id") == group and rule.get("from_port") == 443
           for rule in attributes(resources, "aws_security_group_rule")):
        return
    rules = aws("ec2", "describe-security-group-rules", "--filters",
                f"Name=group-id,Values={group}")["SecurityGroupRules"]
    if any(not r["IsEgress"] and r["IpProtocol"] == "tcp" and r["FromPort"] == r["ToPort"] == 443
           and r.get("CidrIpv4") == "0.0.0.0/0" for r in rules):
        (INFRA / "adopt_https.tf").write_text(
            'import {\n'
            f'  to = module.sg["{prefix}-vpc"].aws_security_group_rule.cidr_block_rules["302"]\n'
            f'  id = "{group}_ingress_tcp_443_443_0.0.0.0/0"\n'
            '}\n')


def adopt_application_namespace():
    """Import only the namespace previously managed by the CI/CD root."""
    legacy = [item["attributes"] for resource in managed(CICD)
              if resource.get("type") == "kubernetes_namespace_v1"
              and resource.get("name") == "application" and not resource.get("module")
              for item in resource["instances"]]
    if not legacy:
        return
    previous, = legacy
    uid = run("kubectl", "get", "namespace", NAMESPACE, "--ignore-not-found",
              "-o", "jsonpath={.metadata.uid}", capture=True)
    if not uid:
        return  # A fresh cluster needs a new namespace.
    if previous["id"] != NAMESPACE or previous["metadata"][0]["uid"] != uid:
        raise RuntimeError("Refusing to adopt a different application namespace")
    # The working tree is disposable. Import is idempotent if the last start
    # completed main-addons but failed before main-cicd forgot its old binding.
    (ADDONS / "adopt_namespace.tf").write_text(
        'import {\n'
        '  to = kubernetes_namespace_v1.application\n'
        f'  id = "{NAMESPACE}"\n'
        '}\n')


def apply_addons(*targets):
    # Avoid creating KEDA Services while the ALB admission webhook is starting.
    try:
        tf(ADDONS, "apply", "-auto-approve", "-parallelism=1", *targets, f"-lock-timeout={LOCK_TIMEOUT}")
    except subprocess.CalledProcessError:
        for namespace in ("aws-load-balancer", "keda"):
            subprocess.run(["kubectl", "-n", namespace, "get", "events",
                            "--field-selector=type=Warning", "--request-timeout=15s"])
        raise


def prepare_alb_webhook():
    print("Preparing AWS Load Balancer Controller before KEDA")
    apply_addons('-target=module.helm_tier3_controllers["aws-load-balancer-controller"]')
    ns = "aws-load-balancer"
    run("kubectl", "-n", ns, "rollout", "status",
        "deployment/aws-load-balancer-controller", "--timeout=5m")
    deadline = time.monotonic() + 180
    while True:
        data = run("kubectl", "-n", ns, "get", "endpointslices.discovery.k8s.io",
                   "-l", "kubernetes.io/service-name=aws-load-balancer-webhook-service",
                   "--request-timeout=10s", "-o", "json", capture=True)
        if any(ep.get("conditions", {}).get("ready") is True
               for item in json.loads(data)["items"] for ep in item.get("endpoints", [])):
            break
        if time.monotonic() >= deadline:
            print("::error::No ready AWS Load Balancer webhook endpoint after 180s")
            raise SystemExit(1)
        time.sleep(5)


def start(config, selection="all"):
    if selection in ("all", INFRA.name):
        adopt_https_rule(config)
        tf(INFRA, "apply", "-auto-approve", f"-lock-timeout={LOCK_TIMEOUT}")
        cluster, = outputs(INFRA)["eks_cluster_endpoints"]
    else:
        cluster = config["cluster"]
    ready(cluster, config["addons"])
    if selection == INFRA.name:
        return
    if selection in ("all", ADDONS.name):
        if selection == "all":
            adopt_application_namespace()
        prepare_alb_webhook()
        apply_addons("-target=module.helm_tier3_controllers",
                     "-target=kubernetes_namespace_v1.application")
        if selection == ADDONS.name:
            # KEDA admission requires the application Deployments to exist.
            deployments = json.loads(run("kubectl", "get", "deployments", "-n", NAMESPACE,
                                         "-o", "json", capture=True))
            names = {item["metadata"]["name"] for item in deployments["items"]}
            missing = set(config["scaler_targets"]) - names
            if missing:
                print(f"Deferring tier 4 until after main-cicd. Missing: {sorted(missing)}", flush=True)
            else:
                apply_addons()
            return
    run("kubectl", "-n", "aws-load-balancer", "rollout", "status",
        "deployment/aws-load-balancer-controller", "--timeout=10m")
    flags = []
    if reuse_artifacts(config["account"]):
        print(f"Using existing {ARTIFACT_BUCKET} outside Terraform management", flush=True)
        flags.append("-var=reuse_artifact_bucket=true")
    tf(CICD, "apply", "-auto-approve", *flags, f"-lock-timeout={LOCK_TIMEOUT}")
    info = outputs(CICD)
    if info["eks_deployment"] != {"cluster": cluster, "enabled": True}:
        raise RuntimeError("Missing EKS deploy stage")
    release(info["pipeline_name"]["pipeline"])
    installed = releases(config)
    for service in config["services"]:
        if installed.get((NAMESPACE, f"{config['prefix']}-{service}")) != "deployed":
            raise RuntimeError(f"Missing Helm deployment: {service}")
        run("kubectl", "-n", NAMESPACE, "rollout", "status",
            f"deployment/{service}", "--timeout=5m")

    if selection == "all":
        apply_addons()
    run("kubectl", "-n", NAMESPACE, "wait", "ingress/frontend",
        "--for=jsonpath={.status.loadBalancer.ingress[0].hostname}", "--timeout=10m")
    host = run("kubectl", "-n", NAMESPACE, "get", "ingress/frontend",
               "-o", "jsonpath={.status.loadBalancer.ingress[0].hostname}", capture=True)
    if not re.fullmatch(r"[a-zA-Z0-9-]+[.]" + re.escape(REGION) + r"[.]elb[.]amazonaws[.]com", host):
        raise RuntimeError(f"Unexpected ALB hostname: {host}")
    url = f"https://{config.get('frontend_host') or host}/"
    print(f"Frontend ALB: {host}", flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        trust = []
        if not config.get("frontend_host"):
            arn, pem = frontend_tls.enable(config, host, aws, run)
            cert = Path(tmp) / "frontend.pem"
            cert.write_text(pem, encoding="ascii")
            trust = ["--cacert", str(cert)]
            run("openssl", "x509", "-in", str(cert), "-noout", "-fingerprint", "-sha256", "-enddate")
        run("curl", "--fail", "--silent", "--show-error", "--retry", "40", "--retry-all-errors",
            "--retry-delay", "10", "--max-time", "10", *trust, "-o", "/dev/null", url)
        if trust:
            frontend_tls.cleanup(config, aws, keep=arn)
    print(f"Frontend: {url}", flush=True)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            summary.write(f"### Frontend\n\n[{url}]({url})\n")


def wait_until_clear(description, pending, timeout, interval):
    """Retry read-only checks. Never replay a deletion or suppress API failures."""
    deadline = time.monotonic() + timeout
    while True:
        items = pending()
        if not items:
            return
        remaining = deadline - time.monotonic()
        detail = f"{description}: {', '.join(sorted(items))}"
        if remaining <= 0:
            raise TimeoutError(f"Stop blocked after {timeout}s by {detail}")
        print(f"Waiting for {detail} ({remaining:.0f}s remaining)", flush=True)
        time.sleep(min(interval, remaining))


def active_executions(pipelines):
    active = []
    for pipeline in pipelines:
        name = pipeline["name"]
        executions = aws("codepipeline", "list-pipeline-executions", "--pipeline-name", name)
        for execution in executions["pipelineExecutionSummaries"]:
            if execution["status"] in ("InProgress", "Stopping", "Queued"):
                active.append(f"{name}/{execution['pipelineExecutionId']} ({execution['status']})")
    return active


def uninstall(config):
    installed = releases(config)
    prefix = config["prefix"] + "-"
    # Include legacy releases when stopping a previous deployment.
    known = {p.parent.name for p in Path("helm-charts").glob("*/Chart.yaml")
             if p.parent.name != "common"}
    allowed = {(ns, prefix + service) for service in known for ns in (NAMESPACE, service, "default")}
    if installed.keys() - allowed:
        raise RuntimeError("Unexpected Helm release or namespace under the configured prefix")
    order = list(reversed(config["services"])) + sorted(known - set(config["services"]))
    for service in order:
        name = prefix + service
        for namespace in (NAMESPACE, service, "default"):
            if (namespace, name) in installed:
                run("helm", "uninstall", name, "-n", namespace, "--wait", "--timeout", "10m")

    def remaining_apps():
        current = releases(config)
        if current.keys() - allowed:
            raise RuntimeError("Unexpected Helm release or namespace under the configured prefix")
        pending = [f"Helm {ns}/{name} ({status})" for (ns, name), status in current.items()]
        objects = json.loads(run("kubectl", "get", "deployment,service,serviceaccount,pod",
                                 "--all-namespaces", "-o", "json", capture=True))
        for obj in objects["items"]:
            meta = obj["metadata"]
            ns = meta["namespace"]
            release = meta.get("annotations", {}).get("meta.helm.sh/release-name")
            app = meta.get("labels", {}).get("app", "")
            if (ns, release) in allowed or (ns, prefix + app) in allowed:
                pending.append(f"{obj['kind']} {ns}/{meta['name']}")
        return pending

    wait_until_clear("application cleanup", remaining_apps, timeout=300, interval=5)


def managed(root):
    raw = tf(root, "state", "pull", capture=True)
    state = json.loads(raw) if raw else {}
    return [r for r in state.get("resources", []) if r["mode"] == "managed" and r["instances"]]


def attributes(resources, kind):
    return [i["attributes"] for r in resources if r["type"] == kind for i in r["instances"]]


def load_balancers(cluster):
    result = aws("resourcegroupstaggingapi", "get-resources",
                 "--resource-type-filters", "elasticloadbalancing:loadbalancer",
                 "--tag-filters", f"Key=elbv2.k8s.aws/cluster,Values={cluster}")
    return [item["ResourceARN"] for item in result["ResourceTagMappingList"]]


def empty_stores(apps):
    for repo in attributes(apps, "aws_ecr_repository"):
        name = repo["name"]
        images = aws("ecr", "list-images", "--repository-name", name)["imageIds"]
        digests = sorted({image["imageDigest"] for image in images})
        for offset in range(0, len(digests), 100):
            batch = [{"imageDigest": d} for d in digests[offset:offset + 100]]
            result = aws("ecr", "batch-delete-image", "--repository-name", name,
                         "--image-ids", json.dumps(batch))
            if result["failures"]:
                raise RuntimeError(result["failures"])
    for store in attributes(apps, "aws_s3_bucket"):
        bucket = store["bucket"]
        if bucket == BUCKET:
            raise RuntimeError("Refusing to empty Terraform backend")
        result = aws("s3api", "list-object-versions", "--bucket", bucket)
        objects = [{"Key": o["Key"], "VersionId": o["VersionId"]}
                   for key in ("Versions", "DeleteMarkers") for o in result.get(key, [])]
        for offset in range(0, len(objects), 100):
            batch = dict(Objects=objects[offset:offset + 100], Quiet=True)
            response = run("aws", "s3api", "delete-objects", "--bucket", bucket,
                           "--delete", json.dumps(batch), "--output", "json", capture=True)
            if response and json.loads(response).get("Errors"):
                raise RuntimeError(response)


def verify_empty(root):
    remaining = [r["type"] + "." + r["name"] for r in managed(root)]
    print(f"{root.name} remaining managed resources: {remaining}", flush=True)
    if remaining:
        raise RuntimeError(f"{root.name} still has managed resources")


def still_present(arn):
    if arn.startswith(f"arn:aws:acm:{REGION}:") and ":certificate/" in arn:
        return arn in frontend_tls.inventory()
    # Tagging can lag EC2 deletion. Filter by ID so a missing resource returns
    # an empty list, while API and permission errors still fail the audit.
    match = re.fullmatch(r"arn:aws:ec2:[^:]+:\d+:(instance|volume|security-group-rule|subnet)/([\w-]+)", arn)
    if not match:
        return True
    kind, identifier = match.groups()
    if kind == "subnet":
        result = aws("ec2", "describe-subnets", "--filters", f"Name=subnet-id,Values={identifier}")
        return bool(result["Subnets"])
    if kind == "security-group-rule":
        result = aws("ec2", "describe-security-group-rules", "--filters",
                     f"Name=security-group-rule-id,Values={identifier}")
        return bool(result["SecurityGroupRules"])
    if kind == "volume":
        result = aws("ec2", "describe-volumes", "--filters", f"Name=volume-id,Values={identifier}")
        return bool(result["Volumes"])
    result = aws("ec2", "describe-instances", "--filters", f"Name=instance-id,Values={identifier}")
    return any(instance["State"]["Name"] != "terminated"
               for reservation in result["Reservations"] for instance in reservation["Instances"])


def audit(project):
    for attempt in range(13):
        result = aws("resourcegroupstaggingapi", "get-resources", "--tag-filters",
                     f"Key=Project,Values={project}", "Key=Environment,Values=dev")
        remaining = [item["ResourceARN"] for item in result["ResourceTagMappingList"]
                     if still_present(item["ResourceARN"])]
        print(f"Remaining AWS resources tagged Project={project}, Environment=dev: {remaining}", flush=True)
        if not remaining:
            return
        if attempt < 12:
            time.sleep(10)
    raise RuntimeError("Tagged AWS resources remain")


def cleanup_cni(config, infra):
    # A failed destroy may have removed EKS but left detached worker ENIs.
    vpcs = attributes(infra, "aws_vpc")
    if len(vpcs) != 1 or attributes(infra, "aws_eks_cluster"):
        return
    cluster = config["cluster"]
    if cluster in aws("eks", "list-clusters")["clusters"]:
        return
    groups = {sg["id"] for sg in attributes(infra, "aws_security_group")}
    interfaces = aws("ec2", "describe-network-interfaces", "--filters",
                     f"Name=vpc-id,Values={vpcs[0]['id']}", "Name=status,Values=available",
                     f"Name=owner-id,Values={config['account']}",
                     "Name=tag:eks:eni:owner,Values=amazon-vpc-cni",
                     f"Name=tag:cluster.k8s.amazonaws.com/name,Values={cluster}")
    deleted = False
    for eni in interfaces["NetworkInterfaces"]:
        if (eni.get("Attachment") or eni.get("Association") or eni["RequesterManaged"]
                or not groups.intersection(g["GroupId"] for g in eni["Groups"])):
            continue
        print("Deleting detached CNI interface", eni["NetworkInterfaceId"], flush=True)
        run("aws", "ec2", "delete-network-interface",
            "--network-interface-id", eni["NetworkInterfaceId"])
        deleted = True
    return deleted


def unmanaged_addons(cluster, resources):
    """Compare chart ownership against the current cluster before tearing down EKS."""
    connect(cluster)
    installed = json.loads(run("helm", "list", "--all", "--all-namespaces",
                               "--output", "json", capture=True))
    charts = {path.stem for path in (ADDONS / "helm").glob("*.yaml")}
    managed_charts = {(h["namespace"], h["name"]) for h in attributes(resources, "helm_release")}
    return sorted(f"{h['namespace']}/{h['name']}" for h in installed
                  if h["name"] in charts and (h["namespace"], h["name"]) not in managed_charts)


def preview_destroy(root):
    # Terraform plans can contain secrets. Print only counts and diagnostic titles.
    raw = tf(root, "plan", "-destroy", "-lock=false", "-input=false", "-json", capture=True)
    for line in raw.splitlines():
        event = json.loads(line)
        if event.get("type") == "change_summary":
            changes = event["changes"]
            print(f"{root.name} plan: {changes['remove']} to destroy", flush=True)
            return
    raise RuntimeError(f"No destroy plan summary for {root.name}")


def stop(config, selection="all", *, dry_run=False):
    roots = selected_roots(selection)
    states = {root: managed(root) for root in roots}
    apps = states.get(CICD, [])
    clusters = attributes(states.get(INFRA, []), "aws_eks_cluster")
    for root, resources in states.items():
        count = sum(len(resource["instances"]) for resource in resources)
        print(f"{root.name} managed instances: {count}", flush=True)

    blockers = []
    live = bool(clusters)
    if not clusters and (INFRA in roots or ADDONS in roots):
        live = config["cluster"] in aws("eks", "list-clusters")["clusters"]
    if INFRA in roots and not clusters and live:
        blockers.append("Live EKS cluster missing from main-infra S3 state. Reconcile the original Terraform state.")
    if clusters and (len(clusters) != 1 or clusters[0]["name"] != config["cluster"]):
        blockers.append("Unexpected EKS cluster in main-infra state")
    if ADDONS in roots and live and (not clusters or not blockers):
        missing = unmanaged_addons(config["cluster"], states[ADDONS])
        if missing:
            blockers.append(f"Live releases missing from main-addons S3 state: {', '.join(missing)}")
    if selection == "all" and (apps or states[ADDONS]) and not clusters and not blockers:
        blockers.append("Expected one EKS cluster in infrastructure state")
    if dry_run:
        for root in reversed(roots):
            if not states[root]:
                continue
            try:
                preview_destroy(root)
            except subprocess.CalledProcessError as error:
                for line in (error.stdout or "").splitlines():
                    event = json.loads(line)
                    if event.get("type") == "diagnostic":
                        print(f"{root.name}: {event['diagnostic']['summary']}", flush=True)
                blockers.append(f"Destroy plan failed for {root.name}")
        if apps:
            active = active_executions(attributes(apps, "aws_codepipeline"))
            print(f"Pipeline executions to wait for: {active}", flush=True)
    if blockers:
        for message in blockers:
            print(f"::error::{message}", flush=True)
        raise RuntimeError("; ".join(blockers))
    if selection != "all":
        root, = roots
        if not states[root]:
            print(f"{selection} already empty")
            return
        # Read dependent states only. Never destroy the cluster underneath them.
        if root == INFRA:
            for dependency in (CICD, ADDONS):
                if dependent_state_exists(dependency):
                    raise RuntimeError(f"Stop {dependency.name} before main-infra")
        if root == ADDONS:
            connect(config["cluster"])
            if releases(config) or load_balancers(config["cluster"]):
                raise RuntimeError("Remove application releases and load balancers before main-addons")
            if dependent_state_exists(CICD):
                raise RuntimeError("Stop main-cicd before main-addons")
    if apps or (selection == "all" and states[ADDONS]):
        cluster = clusters[0]["name"] if clusters else config["cluster"]
        cicd = outputs(CICD) if apps else {}
        if cicd.get("eks_deployment", {}).get("cluster", cluster) != cluster:
            raise RuntimeError("Mismatched EKS state")
        if dry_run:
            connect(cluster)
            print(f"Application releases: {len(releases(config))}, load balancers: {len(load_balancers(cluster))}")
            print(f"Repositories to empty: {len(attributes(apps, 'aws_ecr_repository'))}, "
                  f"buckets to empty: {len(attributes(apps, 'aws_s3_bucket'))}")
            return
        pipelines = list(attributes(apps, "aws_codepipeline"))
        wait_until_clear("pipeline executions", lambda: active_executions(pipelines),
                         timeout=900, interval=20)
        connect(cluster)
        before = load_balancers(cluster)
        uninstall(config)
        if before:
            run("aws", "elbv2", "wait", "load-balancers-deleted", "--load-balancer-arns", *before)
    if dry_run:
        return
    # Also retry cleanup after a partial stop with empty Terraform state.
    if CICD in roots:
        frontend_tls.cleanup(config, aws)
    if apps:
        empty_stores(apps)
    for root in reversed(roots):
        if states[root]:
            if root == INFRA:
                cleanup_cni(config, states[root])
            args = ("destroy", "-auto-approve", f"-lock-timeout={LOCK_TIMEOUT}")
            try:
                tf(root, *args)
            except subprocess.CalledProcessError:
                # EKS may have disappeared during this destroy, leaving CNI ENIs behind.
                if root != INFRA or not clusters or not cleanup_cni(config, managed(INFRA)):
                    raise
                print("Retrying main-infra destroy after CNI cleanup", flush=True)
                tf(root, *args)
            verify_empty(root)
    for root in roots:
        verify_empty(root)
    for item in clusters:
        remaining = load_balancers(item["name"])
        print(f"Remaining cluster load balancers: {remaining}")
        if remaining:
            raise RuntimeError("Cluster load balancers remain")
    if selection == "all":
        audit(config["project"])


def selected_roots(selection):
    if selection == "all":
        return ROOTS
    for root in ROOTS:
        if selection == root.name:
            return (root,)
    raise ValueError("Invalid Terraform root selection")


def dependent_state_exists(root):
    key = f"{root.name}/terraform.tfstate"
    result = aws("s3api", "list-objects-v2", "--bucket", BUCKET, "--prefix", key)
    keys = {item["Key"] for item in result.get("Contents", [])}
    if key + ".tflock" in keys:
        raise RuntimeError(f"{root.name} state is locked")
    if key not in keys:
        return False
    raw = run("aws", "s3", "cp", f"s3://{BUCKET}/{key}", "-", capture=True)
    return any(r["mode"] == "managed" and r["instances"] for r in json.loads(raw)["resources"])


def main():
    operation = os.environ["OPERATION"]
    selection = os.environ["ROOT_MODULE"]
    if operation not in ("start", "stop"):
        raise ValueError("Unknown operation")
    mode = os.environ.get("STOP_DRY_RUN", "true")
    if operation == "stop" and mode not in ("true", "false"):
        raise ValueError("Invalid STOP_DRY_RUN")
    print(f"{operation} · {selection}", flush=True)
    for root in selected_roots(selection):
        init(root)
    config = json.loads((WORK / "config.json").read_text())
    if operation == "stop":
        stop(config, selection, dry_run=mode == "true")
    else:
        start(config, selection)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        frames = traceback.extract_tb(error.__traceback__)
        stages = [frame.name for frame in frames if frame.filename == __file__]
        print(f"::error::Lifecycle failed in {' / '.join(stages)} ({type(error).__name__})")
        raise
