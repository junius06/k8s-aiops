"""Own only self-signed certificates issued for the dev frontend."""
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
import subprocess
import tempfile
import time

from prepare import REGION


def tags(config):
    return {"Project": config["project"], "Environment": "dev",
            "Name": f"dev-{config['project']}-frontend-self-signed", "ManagedBy": "eks-lifecycle"}


def acm(action, *args):
    result = subprocess.run(["aws", "acm", action, *args, "--region", REGION, "--output", "json"],
                            capture_output=True, text=True)
    if result.returncode:
        if action in ("describe-certificate", "delete-certificate") and "(ResourceNotFoundException)" in result.stderr:
            return {}
        if action == "delete-certificate" and "(ResourceInUseException)" in result.stderr:
            return {"busy": True}
        # CLI validation errors can echo request parameters, including key data.
        if action == "import-certificate":
            code = re.search(r"\(([A-Za-z0-9]+)\)", result.stderr)
            raise RuntimeError(f"ACM import failed: {code[1] if code else result.returncode}")
        raise RuntimeError(f"ACM {action}: {result.stderr}")
    return json.loads(result.stdout or "{}")


def inventory():
    types = "RSA_1024,RSA_2048,RSA_3072,RSA_4096,EC_prime256v1,EC_secp384r1,EC_secp521r1"
    result = acm("list-certificates", "--includes", f"keyTypes={types}")
    return {item["CertificateArn"] for item in result["CertificateSummaryList"]}


def managed_certificates(config, aws):
    required = tags(config)
    mapped = aws("resourcegroupstaggingapi", "get-resources", "--resource-type-filters", "acm:certificate",
                 "--tag-filters", *(f"Key={key},Values={value}" for key, value in required.items()))
    live = inventory()
    prefix = f"arn:aws:acm:{REGION}:{config['account']}:certificate/"
    for item in mapped["ResourceTagMappingList"]:
        arn = item["ResourceARN"]
        actual = {t["Key"]: t["Value"] for t in item["Tags"]}
        if arn not in live or not arn.startswith(prefix) or not required.items() <= actual.items():
            continue
        cert = acm("describe-certificate", "--certificate-arn", arn).get("Certificate")
        if not cert:
            continue
        if (cert["Type"] != "IMPORTED" or cert["Subject"] != "CN=" + config["frontend_alb"]
                or cert["Issuer"].removeprefix("CN=") != config["frontend_alb"]
                or len(cert["SubjectAlternativeNames"]) != 1
                or not valid_dns(config, cert["SubjectAlternativeNames"][0])):
            raise RuntimeError(f"Refusing unexpected certificate: {arn}")
        yield cert


def valid_dns(config, host):
    return re.fullmatch(re.escape(config["frontend_alb"]) + r"-[0-9]+\." +
                        re.escape(REGION) + r"\.elb\.amazonaws\.com", host)


def issue(config, host):
    if not valid_dns(config, host):
        raise ValueError("Unexpected frontend DNS name")
    with tempfile.TemporaryDirectory() as tmp:
        key, pem = Path(tmp) / "key.pem", Path(tmp) / "cert.pem"
        subprocess.run(["openssl", "req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-sha256", "-days", "365", "-subj", f"/CN={config['frontend_alb']}",
                        "-addext", f"subjectAltName=DNS:{host}", "-addext", "basicConstraints=critical,CA:FALSE",
                        "-addext", "keyUsage=critical,digitalSignature,keyEncipherment",
                        "-addext", "extendedKeyUsage=serverAuth", "-keyout", str(key), "-out", str(pem)],
                       check=True, stderr=subprocess.PIPE)
        return acm("import-certificate", "--certificate", f"fileb://{pem}", "--private-key", f"fileb://{key}",
                   "--tags", *(f"Key={k},Value={v}" for k, v in tags(config).items()))["CertificateArn"]


def cleanup(config, aws, keep=None):
    for cert in managed_certificates(config, aws):
        arn = cert["CertificateArn"]
        if arn == keep:
            continue
        for attempt in range(25):
            if not cert.get("InUseBy") and not acm("delete-certificate", "--certificate-arn", arn).get("busy"):
                print(f"Removed frontend certificate: {arn}", flush=True)
                break
            if attempt == 24:
                raise RuntimeError(f"Certificate still in use: {arn}")
            time.sleep(5)
            cert = acm("describe-certificate", "--certificate-arn", arn).get("Certificate", {})


def enable(config, host, aws, run):
    if not valid_dns(config, host):
        raise ValueError("Unexpected frontend DNS name")
    lb, = aws("elbv2", "describe-load-balancers", "--names", config["frontend_alb"])["LoadBalancers"]
    if lb["DNSName"] != host:
        raise RuntimeError("Ingress does not point to the expected ALB")
    lb_arn = lb["LoadBalancerArn"]
    renew_at = datetime.now(timezone.utc) + timedelta(days=30)
    reusable = [c for c in managed_certificates(config, aws)
                if c["SubjectAlternativeNames"] == [host] and c["Status"] == "ISSUED"
                and datetime.fromisoformat(c["NotAfter"]) > renew_at
                and set(c.get("InUseBy", [])) <= {lb_arn}]
    arn = (max(reusable, key=lambda c: c["NotAfter"])["CertificateArn"]
           if reusable else issue(config, host))
    annotations = {"alb.ingress.kubernetes.io/listen-ports": '[{"HTTPS":443}]',
                   "alb.ingress.kubernetes.io/certificate-arn": arn}
    run("kubectl", "-n", "application", "patch", "ingress/frontend", "--type=merge", "-p",
        json.dumps({"metadata": {"annotations": annotations}}))
    for _ in range(60):
        listeners = aws("elbv2", "describe-listeners", "--load-balancer-arn", lb_arn)["Listeners"]
        if (len(listeners) == 1 and listeners[0]["Port"] == 443 and listeners[0]["Protocol"] == "HTTPS"
                and any(c["CertificateArn"] == arn for c in listeners[0].get("Certificates", []))):
            break
        time.sleep(5)
    else:
        raise TimeoutError("ALB did not converge to a single HTTPS 443 listener")
    pem = acm("get-certificate", "--certificate-arn", arn)["Certificate"]
    return arn, pem
