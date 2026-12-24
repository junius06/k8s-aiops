"""Offline ACM and ALB lifecycle checks. Never call AWS from these tests."""
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import Mock, patch

import frontend_tls as tls


class FrontendTests(unittest.TestCase):
    def setUp(self):
        name = "dev-aiops-seoul-alb-ext-frontend"
        self.config = dict(account="123456789012", project="aiops", frontend_alb=name)
        self.host = name + "-1234.ap-northeast-2.elb.amazonaws.com"
        self.arn = "arn:aws:acm:ap-northeast-2:123456789012:certificate/test"
        self.cert = dict(CertificateArn=self.arn, Subject="CN=" + name, Issuer=name,
                         Type="IMPORTED", SubjectAlternativeNames=[self.host], Status="ISSUED",
                         NotAfter="2099-01-01T00:00:00+00:00", InUseBy=[])
        self.mapping = dict(ResourceARN=self.arn, Tags=[
            dict(Key=k, Value=v) for k, v in tls.tags(self.config).items()])
        self.aws = Mock(return_value={"ResourceTagMappingList": [self.mapping]})
        self.run = Mock()
        self.acm = self.enterContext(patch.object(tls, "acm"))
        self.sleep = self.enterContext(patch.object(tls.time, "sleep"))
        self.enterContext(patch.object(tls, "inventory", return_value={self.arn}))

    def test_reuse_and_wait_for_http_removal(self):
        listener = dict(Port=443, Protocol="HTTPS", Certificates=[dict(CertificateArn=self.arn)])
        self.aws.side_effect = [
            {"LoadBalancers": [dict(DNSName=self.host, LoadBalancerArn="alb")]},
            {"ResourceTagMappingList": [self.mapping]},
            {"Listeners": [listener, {"Port": 80}]}, {"Listeners": [listener]}]
        self.acm.side_effect = [{"Certificate": self.cert}, {"Certificate": "pem"}]
        self.assertEqual(tls.enable(self.config, self.host, self.aws, self.run), (self.arn, "pem"))
        self.sleep.assert_called_once()
        annotations = json.loads(self.run.call_args.args[-1])["metadata"]["annotations"]
        self.assertEqual(json.loads(annotations["alb.ingress.kubernetes.io/listen-ports"]), [{"HTTPS": 443}])

    def test_new_dns_issues_new_certificate(self):
        host = self.host.replace("-1234.", "-9876.")
        self.aws.side_effect = [
            {"LoadBalancers": [dict(DNSName=host, LoadBalancerArn="alb")]},
            {"ResourceTagMappingList": [self.mapping]},
            {"Listeners": [dict(Port=443, Protocol="HTTPS", Certificates=[dict(CertificateArn="new")])]}]
        self.acm.side_effect = [{"Certificate": self.cert}, {"Certificate": "pem"}]
        with patch.object(tls, "issue", return_value="new") as issue:
            self.assertEqual(tls.enable(self.config, host, self.aws, self.run), ("new", "pem"))
            issue.assert_called_once_with(self.config, host)

    def test_openssl_and_private_key_cleanup(self):
        def check(action, *args):
            self.assertEqual(action, "import-certificate")
            key = Path(args[args.index("--private-key") + 1].removeprefix("fileb://"))
            self.assertTrue(key.is_file())
            self.key = key
            pem = args[args.index("--certificate") + 1].removeprefix("fileb://")
            subprocess.run(["openssl", "verify", "-CAfile", pem, "-verify_hostname", self.host, pem],
                           check=True)
            return {"CertificateArn": self.arn}
        self.acm.side_effect = check
        self.assertEqual(tls.issue(self.config, self.host), self.arn)
        self.assertFalse(self.key.exists())

    def test_never_delete_foreign_or_retained_cert(self):
        self.mapping["Tags"].pop()
        tls.cleanup(self.config, self.aws)
        self.acm.assert_not_called()
        self.mapping["Tags"].append(dict(Key="ManagedBy", Value="eks-lifecycle"))
        self.acm.return_value = {"Certificate": self.cert}
        tls.cleanup(self.config, self.aws, keep=self.arn)
        self.assertEqual(self.acm.call_count, 1)

    def test_wait_for_detach_then_retry_delete(self):
        self.acm.side_effect = [{"Certificate": dict(self.cert, InUseBy=["alb"])},
                                {"Certificate": self.cert}, {"busy": True}, {"Certificate": self.cert}, {}]
        tls.cleanup(self.config, self.aws)
        self.assertEqual(self.sleep.call_count, 2)
        self.acm.assert_called_with("delete-certificate", "--certificate-arn", self.arn)

    def test_in_use_is_never_deleted(self):
        self.acm.return_value = {"Certificate": dict(self.cert, InUseBy=["other"])}
        with self.assertRaises(RuntimeError):
            tls.cleanup(self.config, self.aws)
        self.assertTrue(all(c.args[0] == "describe-certificate" for c in self.acm.call_args_list))
