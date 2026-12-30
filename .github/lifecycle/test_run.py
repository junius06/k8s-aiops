"""Exercise lifecycle ordering without credentials or network access."""
from contextlib import ExitStack
import json
import os
import subprocess
from pathlib import Path
import tempfile
import unittest
from unittest.mock import call, patch

os.environ.setdefault("WORK", "/tmp/unused")
import run
import prepare


class PreparationTests(unittest.TestCase):
    def test_existing_https_rule_is_imported_only_for_managed_group(self):
        groups = [{"type": "aws_security_group", "instances": [{"attributes": {
            "name": "dev-aiops-seoul-sg-alb", "id": "sg-example"}}]}]
        rule = dict(IsEgress=False, IpProtocol="tcp", FromPort=443, ToPort=443, CidrIpv4="0.0.0.0/0")
        config = {"frontend_alb": "dev-aiops-seoul-alb-ext-frontend"}
        with tempfile.TemporaryDirectory() as tmp, patch.object(run, "INFRA", Path(tmp)), patch.object(
                run, "managed", side_effect=[[], groups]), patch.object(
                run, "aws", return_value={"SecurityGroupRules": [rule]}) as aws:
            run.adopt_https_rule(config)
            aws.assert_not_called()
            run.adopt_https_rule(config)
            block = (Path(tmp) / "adopt_https.tf").read_text()
            self.assertIn('module.sg["dev-aiops-seoul-vpc"].aws_security_group_rule.cidr_block_rules["302"]', block)
            self.assertIn("sg-example_ingress_tcp_443_443_0.0.0.0/0", block)

    @patch.object(run, "run", return_value="0.1.0")
    def test_legacy_release_cannot_deploy(self, command):
        with self.assertRaisesRegex(RuntimeError, "0.2.0"):
            run.release("pipeline")
        command.assert_called_once()

    @patch.object(run.time, "sleep")
    @patch.object(run, "pipeline_status")
    @patch.object(run, "aws")
    @patch.object(run, "run", side_effect=["0.2.0\n0.1.0", "a" * 40])
    def test_aws_release_uses_one_revision(self, command, aws, status, sleep):
        aws.return_value = {"pipelineExecutionId": "id"}
        missing = subprocess.CalledProcessError(254, "aws", stderr="(PipelineExecutionNotFoundException)")
        status.side_effect = [missing, missing, "InProgress", "Succeeded"]
        run.release("pipeline")
        aws.assert_called_once()
        self.assertEqual(status.call_args_list, [call("pipeline", "id")] * 4)
        self.assertEqual(sleep.call_args_list, [call(5), call(2), call(4), call(20)])
        args = aws.call_args_list[0].args
        self.assertIn("actionName=Source,revisionType=COMMIT_ID,revisionValue=" + "a" * 40, args)
        self.assertIn("name=ReleaseCommit,value=" + "a" * 40, args)
        self.assertIn("name=ReleaseVersion,value=0.2.0", args)

    def test_release_lookup_errors_are_bounded(self):
        missing = "(PipelineExecutionNotFoundException)"
        for code, delays in [(missing, [5, 2, 4, 8, 16, 30, 30]), ("(AccessDeniedException)", [5])]:
            error = subprocess.CalledProcessError(254, "aws", stderr=code)
            with self.subTest(code=code), patch.object(run, "run", side_effect=["0.2.1", "a"*40]), \
                    patch.object(run, "aws", return_value={"pipelineExecutionId": "id"}) as start, \
                    patch.object(run.time, "sleep") as sleep, \
                    patch.object(subprocess, "run", side_effect=error) as lookup:
                with self.assertRaises(subprocess.CalledProcessError):
                    run.release("pipeline")
                start.assert_called_once()
                self.assertTrue(lookup.call_args.kwargs["capture_output"])
                self.assertEqual(lookup.call_count, len(delays))
                self.assertEqual(sleep.call_args_list, [call(d) for d in delays])

    @patch.object(run.time, "sleep")
    @patch.object(run, "run", side_effect=["0.2.1", "a" * 40])
    @patch.object(run, "aws", return_value={"pipelineExecutionId": "id"})
    @patch.object(run, "pipeline_status", side_effect=["InProgress", subprocess.CalledProcessError(
        254, "aws", stderr="(PipelineExecutionNotFoundException)")])
    def test_missing_after_first_lookup_is_fatal(self, status, start, command, sleep):
        with self.assertRaises(subprocess.CalledProcessError):
            run.release("pipeline")
        self.assertEqual(sleep.call_args_list, [call(5), call(20)])

    def test_release_dockerfile_mirror(self):
        spec = prepare.read(Path("terraform/main-cicd/codebuild/buildspec/docker-build.yaml"))
        script, = spec["phases"]["build"]["commands"]
        stub = """
        docker() {
          case "$1" in
            build) test "$2" = --file && cat "$3" ;;
            image) echo arm64 ;;
            run) echo "$*" >&2 ;;
            *) exit 1 ;;
          esac
        }
        CODEBUILD_SRC_DIR=$PWD
        """
        for service in ("loadgenerator", "shoppingassistantservice", "emailservice", "recommendationservice"):
            source = Path("src") / service
            original = (source / "Dockerfile").read_text()
            expected = original.replace("FROM python:", "FROM public.ecr.aws/docker/library/python:")
            self.assertNotEqual(original, expected)
            env = dict(os.environ, SOURCE_DIR=source.as_posix(), SERVICE_NAME=service,
                       TARGET_ARCH="arm64", CODEBUILD_BUILD_NUMBER="1",
                       RELEASE_VERSION="", ECR_REPOSITORY_URI="")
            result = subprocess.run(["bash", "-c", stub + script], env=env,
                                    text=True, capture_output=True, check=True)
            self.assertIn(f"{service}:1 -m pip check", result.stderr)
            self.assertIn(f"{service}:1 - {service}", result.stderr)
            self.assertEqual(result.stdout, expected)
            self.assertEqual((source / "Dockerfile").read_text(), original)

        # A failed smoke test must stop the build before registry authentication.
        failing = stub.replace('echo "$*" >&2', 'if [ "$3" = -i ]; then return 42; fi')
        env["ECR_REPOSITORY_URI"] = "test.invalid/repo"
        result = subprocess.run(["bash", "-c", failing + script], env=env, capture_output=True)
        self.assertEqual(result.returncode, 42)

    @patch("builtins.print")
    @patch.object(run, "aws")
    def test_failed_service_diagnostics(self, aws, output):
        job = "dev-aiops-loadgenerator:00000000-1111-2222-3333-444444444444"
        aws.side_effect = [
            {"actionExecutionDetails": [{"status": "Succeeded"}, {
                "stageName": "Build", "actionName": "Build", "status": "Failed",
                "output": {"executionResult": {"externalExecutionId": "package:123"}}}]},
            {"builds": [{"logs": {"groupName": "group", "streamName": "stream"}}]},
            {"events": [{"message": f"private log: Failed or unexpected revision: {job}"}]},
            {"builds": [{"id": job, "buildStatus": "FAILED", "logs": {"deepLink": "service-url"},
                         "phases": [{"phaseType": "BUILD", "phaseStatus": "FAILED"}]}]},
        ]
        run.report_pipeline_failure("pipeline", "execution")
        self.assertIn("pipelineExecutionId=execution", aws.call_args_list[0].args)
        self.assertEqual(aws.call_args.args, ("codebuild", "batch-get-builds", "--ids", job))
        output.assert_called_with(f"Service build: {job} FAILED ['BUILD'] service-url", flush=True)
        self.assertNotIn("private log", str(output.call_args_list))

    def test_dispatch_choices_match_allowed_roots(self):
        for operation in ("start", "stop"):
            workflow = prepare.yaml.load(Path(f".github/workflows/{operation}.yml").read_text(),
                                         Loader=prepare.yaml.BaseLoader)
            options = workflow["on"]["workflow_dispatch"]["inputs"]["root_module"]
            self.assertEqual(options["default"], "all")
            self.assertEqual(options["options"], ["all", *(r.name for r in run.ROOTS)])
            self.assertEqual(workflow["jobs"][operation]["env"]["ROOT_MODULE"], "${{ inputs.root_module }}")
        for root in run.ROOTS:
            self.assertEqual(run.selected_roots(root.name), (root,))
        for invalid in ("", "../main-infra", "ALL"):
            with self.assertRaises(ValueError):
                run.selected_roots(invalid)

    @patch.object(run, "run")
    @patch.object(run, "aws")
    def test_dependent_state_guard(self, aws, command):
        key = "main-addons/terraform.tfstate"
        aws.return_value = {"Contents": [{"Key": key + ".tflock"}]}
        with self.assertRaisesRegex(RuntimeError, "locked"):
            run.dependent_state_exists(run.ADDONS)
        aws.return_value = {"Contents": [{"Key": key}]}
        command.return_value = '{"resources":[{"mode":"managed","instances":[{}]}]}'
        self.assertTrue(run.dependent_state_exists(run.ADDONS))
        command.return_value = '{"resources":[]}'
        self.assertFalse(run.dependent_state_exists(run.ADDONS))

    @patch.object(run, "apply_addons")
    @patch.object(run, "run", side_effect=["", '{"items":[{"endpoints":[{"conditions":{"ready":true}}]}]}'])
    def test_alb_webhook_bootstrap(self, command, apply):
        run.prepare_alb_webhook()
        apply.assert_called_once_with('-target=module.helm_tier3_controllers["aws-load-balancer-controller"]')

    def test_existing_root_names_and_state_keys(self):
        settings = Path("terraform/main-infra/dev.auto.tfvars").read_text()
        account = next(line.split('"')[1] for line in settings.splitlines() if line.startswith("account_id"))
        for operation in ("start", "stop"):
            with self.subTest(operation=operation), tempfile.TemporaryDirectory() as tmp, patch.dict(
                    os.environ, AWS_REGION=prepare.REGION, ROOT_MODULE="all"), patch.object(
                    prepare, "aws", side_effect=[account, "Enabled", "ami-123"]):
                work = Path(tmp) / "roots"
                certificate = f"arn:aws:acm:{prepare.REGION}:{account}:certificate/00000000-0000-0000-0000-000000000000"
                with patch.dict(os.environ, FRONTEND_HOST="shop.example.com", FRONTEND_CERTIFICATE_ARN=certificate):
                    prepare.prepare(work, operation)
                if operation == "start":
                    self.assertTrue(json.loads((work / "main-infra/frontend.auto.tfvars.json").read_text())["frontend_https"])
                    self.assertEqual(json.loads((work / "main-cicd/terraform.tfvars.json").read_text())["frontend_certificate_arn"], certificate)
                for root in run.ROOTS:
                    backend = json.loads((work / root.name / "backend_override.tf.json").read_text())
                    self.assertEqual(backend["terraform"]["backend"]["s3"]["key"],
                                     f"{root.name}/terraform.tfstate")
                config = json.loads((work / "config.json").read_text())
                expected_project = next(
                    line.split('"')[1] for line in settings.splitlines() if line.startswith("project")
                )
                self.assertEqual(config["project"], expected_project)
                self.assertIn("frontend", config["services"])
                self.assertTrue((work / "main-addons/helm/aws-load-balancer-controller.yaml").is_file())
                cicd_vars = json.loads((work / "main-cicd/terraform.tfvars.json").read_text())
                self.assertEqual(cicd_vars["artifact_bucket_name"], "k8s-aiops-artifacts")

    def test_preview_is_default_and_invalid_mode_is_rejected(self):
        workflow = prepare.read(Path(".github/workflows/stop.yml"))
        self.assertIs(workflow[True]["workflow_dispatch"]["inputs"]["dry_run"]["default"], True)
        with patch.dict(os.environ, OPERATION="stop", ROOT_MODULE="all"), patch.object(
                run, "init"), patch.object(run, "stop") as stop, patch.object(Path, "read_text", return_value="{}"):
            os.environ.pop("STOP_DRY_RUN", None)
            run.main()
            stop.assert_called_once_with({}, "all", dry_run=True)
            os.environ["STOP_DRY_RUN"] = "yes"
            with self.assertRaises(ValueError):
                run.main()
            stop.assert_called_once()

    @patch.object(run, "connect")
    @patch.object(run, "run")
    def test_chart_ownership_uses_namespace_and_release(self, command, connect):
        command.return_value = json.dumps([{"namespace": "keda", "name": "keda"},
                                           {"namespace": "other", "name": "external"}])
        state = [{"type": "helm_release", "instances": [
            {"attributes": {"namespace": "keda", "name": "keda"}}]}]
        with patch.object(run, "ADDONS", Path("terraform/main-addons")):
            self.assertEqual(run.unmanaged_addons("test", state), [])
            self.assertEqual(run.unmanaged_addons("test", []), ["keda/keda"])

    @patch.object(run, "aws")
    def test_stale_subnet_tag_does_not_block_stop(self, aws):
        arn = f"arn:aws:ec2:{run.REGION}:123456789012:subnet/subnet-123"
        aws.side_effect = [{"ResourceTagMappingList": [{"ResourceARN": arn}]}, {"Subnets": []}]
        run.audit("test")
        aws.assert_called_with("ec2", "describe-subnets", "--filters", "Name=subnet-id,Values=subnet-123")

    @patch.object(run.time, "sleep")
    @patch.object(run, "aws")
    def test_live_subnet_blocks_stop_and_lookup_failure_propagates(self, aws, sleep):
        arn = f"arn:aws:ec2:{run.REGION}:123456789012:subnet/subnet-123"
        tags = {"ResourceTagMappingList": [{"ResourceARN": arn}]}
        aws.side_effect = [tags, {"Subnets": [{"SubnetId": "subnet-123"}]}] * 13
        with self.assertRaisesRegex(RuntimeError, "Tagged AWS resources remain"):
            run.audit("test")
        aws.side_effect = [tags, subprocess.CalledProcessError(254, "aws")]
        with self.assertRaises(subprocess.CalledProcessError):
            run.audit("test")

    @patch.object(run, "aws")
    def test_security_group_rule_audit(self, aws):
        arn = "arn:aws:ec2:ap-northeast-2:123456789012:security-group-rule/sgr-123"
        aws.side_effect = [
            {"ResourceTagMappingList": [{"ResourceARN": arn}]},
            {"SecurityGroupRules": []},
            {"SecurityGroupRules": [{"SecurityGroupRuleId": "sgr-123"}]},
            subprocess.CalledProcessError(254, "aws"),
        ]
        run.audit("test")
        aws.assert_called_with("ec2", "describe-security-group-rules", "--filters",
                               "Name=security-group-rule-id,Values=sgr-123")
        self.assertTrue(run.still_present(arn))
        with self.assertRaises(subprocess.CalledProcessError):
            run.still_present(arn)

    @patch.object(run.time, "sleep")
    @patch.object(run, "aws", return_value={"ResourceTagMappingList": [{"ResourceARN": "arn:test"}]})
    def test_tagged_leftovers_fail_stop(self, aws, sleep):
        with self.assertRaises(RuntimeError):
            run.audit("test")


class LifecycleTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.tf = stack.enter_context(patch.object(run, "tf"))
        self.outputs = stack.enter_context(patch.object(run, "outputs", return_value={}))
        stack.enter_context(patch.object(run, "connect"))
        stack.enter_context(patch.object(run, "prepare_alb_webhook"))
        self.missing = stack.enter_context(patch.object(run, "unmanaged_addons", return_value=[]))
        self.uninstall = stack.enter_context(patch.object(run, "uninstall"))
        stack.enter_context(patch.object(run, "load_balancers", return_value=[]))
        self.audit = stack.enter_context(patch.object(run, "audit"))
        self.cleanup = stack.enter_context(patch.object(run.frontend_tls, "cleanup"))
        stack.enter_context(patch.object(run, "adopt_https_rule"))
        self.tls = stack.enter_context(patch.object(run.frontend_tls, "enable", return_value=("arn:test", "pem")))
        self.addons = [{"type": "helm_release", "instances": [{"attributes": {"name": "keda", "namespace": "keda"}}]}]
        self.infra = [{"type": "aws_eks_cluster", "instances": [{"attributes": {"name": "test"}}]}]
        self.apps = [{"type": "aws_codepipeline", "instances": [{"attributes": {"name": "active"}}]}]
        self.aws = stack.enter_context(patch.object(run, "aws", return_value={"pipelineExecutionSummaries": [], "clusters": ["test"]}))
        self.managed = stack.enter_context(patch.object(run, "managed", side_effect=[
            self.infra, self.addons, self.apps, [], [], [], [], [], [],
        ]))

    @patch.object(run.subprocess, "run")
    def test_artifact_bucket_ownership(self, command):
        self.managed.side_effect = [[{"type": "aws_s3_bucket", "instances": [
            {"attributes": {"bucket": prepare.ARTIFACT_BUCKET}}]}], [], [], [], []]
        self.assertFalse(run.reuse_artifacts("123"))
        command.assert_not_called()
        result = command.return_value
        result.returncode = 0
        result.stdout = json.dumps({"LocationConstraint": prepare.REGION})
        self.assertTrue(run.reuse_artifacts("123"))
        self.assertIn("--expected-bucket-owner", command.call_args.args[0])
        result.stdout = '{"LocationConstraint":"us-west-2"}'
        with self.assertRaises(RuntimeError):
            run.reuse_artifacts("123")
        result.returncode = 254
        result.stderr = "An error occurred (NoSuchBucket)"
        self.assertFalse(run.reuse_artifacts("123"))
        result.stderr = "An error occurred (AccessDenied)"
        with self.assertRaises(RuntimeError):
            run.reuse_artifacts("123")

    @patch.object(run, "reuse_artifacts", return_value=True)
    def test_start(self, reuse):
        self.outputs.side_effect = [{"eks_cluster_endpoints": {"test": "endpoint"}},
                                    {"eks_deployment": {"cluster": "test", "enabled": True},
                                     "pipeline_name": {"pipeline": "active"}}]
        with patch.object(run, "ready"), patch.object(run, "release") as release, patch.object(
                run, "releases", return_value={("application", "app-frontend"): "deployed"}), patch.object(
                run, "run", return_value="example.ap-northeast-2.elb.amazonaws.com") as command:
            run.start({"account": "123", "addons": [], "prefix": "app", "services": ["frontend"]})
            reuse.assert_called_once_with("123")
            self.assertIn("-var=reuse_artifact_bucket=true", self.tf.call_args_list[2].args)
            release.assert_called_once_with("active")
            self.assertEqual(command.call_args.args[-1], "https://example.ap-northeast-2.elb.amazonaws.com/")
            self.assertIn("--cacert", command.call_args.args)
            self.assertNotIn("--insecure", command.call_args.args)
            self.cleanup.assert_called_once_with(self.tls.call_args.args[0], self.aws, keep="arn:test")
        self.assertEqual([c.args[:3] for c in self.tf.call_args_list],
                         [(root, "apply", "-auto-approve") for root in (*run.ROOTS, run.ADDONS)])
        bootstrap = self.tf.call_args_list[1].args
        self.assertIn("-target=module.helm_tier3_controllers", bootstrap)
        self.assertIn("-target=kubernetes_namespace_v1.application", bootstrap)
        self.assertFalse(any(arg.startswith("-target") for arg in self.tf.call_args.args[1:]))
        self.assertTrue(all(c.args[-1] == "-lock-timeout=15m" for c in self.tf.call_args_list))

    def test_failed_rollout_skips_scalers(self):
        self.outputs.side_effect = [{"eks_cluster_endpoints": {"test": "endpoint"}},
                                    {"eks_deployment": {"cluster": "test", "enabled": True},
                                     "pipeline_name": {"pipeline": "active"}}]
        with patch.object(run, "ready"), patch.object(run, "reuse_artifacts", return_value=False), \
                patch.object(run, "release"), patch.object(run, "releases", return_value={
                    ("application", "app-frontend"): "deployed"}), patch.object(
                    run, "run", side_effect=["", subprocess.CalledProcessError(1, "rollout")]):
            with self.assertRaises(subprocess.CalledProcessError):
                run.start({"account": "123", "addons": [], "prefix": "app", "services": ["frontend"]})
        self.assertEqual([c.args[0] for c in self.tf.call_args_list], list(run.ROOTS))

    def test_stores(self):
        self.apps.extend([{"type": "aws_ecr_repository", "instances": [{"attributes": {"name": "app"}}]},
                          {"type": "aws_s3_bucket", "instances": [{"attributes": {"bucket": "artifacts"}}]}])
        self.aws.side_effect = [{"pipelineExecutionSummaries": []}, {"imageIds": [{"imageDigest": "abc"}]},
                                {"failures": []}, {"DeleteMarkers": [{"Key": "k", "VersionId": "1"}],
                                                   "Versions": [{"Key": "k", "VersionId": "2"}]}]
        with patch.object(run, "run", return_value="") as command, patch.object(
                run, "load_balancers", side_effect=[["arn"], []]):
            run.stop({"project": "test", "cluster": "test"})
        self.assertEqual([c.args[2] for c in command.call_args_list], ["wait", "delete-objects"])
        self.assertIn('"VersionId": "2"', command.call_args.args[-3])
        self.assertIn('"VersionId": "1"', command.call_args.args[-3])

    def test_start_gate(self):
        self.outputs.return_value = {"eks_cluster_endpoints": {"test": "endpoint"}}
        with patch.object(run, "ready", side_effect=TimeoutError), self.assertRaises(TimeoutError):
            run.start({"addons": []})
        self.tf.assert_called_once_with(run.INFRA, "apply", "-auto-approve", "-lock-timeout=15m")

    def test_single_starts_only_apply_selected_root(self):
        config = dict(cluster="test", account="123", addons=[], scaler_targets=["frontend"],
                      services=["frontend"], prefix="app")
        self.outputs.side_effect = [{"eks_cluster_endpoints": {"test": "endpoint"}},
                                    {"eks_deployment": {"cluster": "test", "enabled": True},
                                     "pipeline_name": {"pipeline": "active"}}]
        with patch.object(run, "ready"), patch.object(run, "reuse_artifacts", return_value=False), \
                patch.object(run, "release") as release, patch.object(run, "releases", return_value={
                    ("application", "app-frontend"): "deployed"}), patch.object(run, "run") as command:
            run.start(config, "main-infra")
            self.assertEqual([c.args[0] for c in self.tf.call_args_list], [run.INFRA])
            self.tf.reset_mock()
            command.return_value = '{"items":[]}'
            run.start(config, "main-addons")
            self.assertEqual(self.tf.call_count, 1)
            self.assertIn("-target=module.helm_tier3_controllers", self.tf.call_args.args)
            self.tf.reset_mock()
            command.return_value = '{"items":[{"metadata":{"name":"frontend"}}]}'
            run.start(config, "main-addons")
            self.assertEqual([c.args[0] for c in self.tf.call_args_list], [run.ADDONS, run.ADDONS])
            release.assert_not_called()
            self.tf.reset_mock()
            command.return_value = "example.ap-northeast-2.elb.amazonaws.com"
            run.start(config, "main-cicd")
            release.assert_called_once_with("active")
            self.assertEqual([c.args[0] for c in self.tf.call_args_list], [run.CICD])

    @patch.object(run, "dependent_state_exists", return_value=False)
    @patch.object(run, "releases", return_value={})
    def test_single_stops_are_scoped(self, releases, dependent):
        for root, state in zip(run.ROOTS, (self.infra, self.addons, self.apps)):
            self.managed.side_effect = [state, [], []]
            self.tf.reset_mock()
            run.stop({"cluster": "test"}, root.name)
            self.tf.assert_called_once_with(root, "destroy", "-auto-approve", "-lock-timeout=15m")
            if root != run.CICD:
                self.uninstall.assert_not_called()
                self.cleanup.assert_not_called()
        self.audit.assert_not_called()

    def test_infra_stop_preserves_dependents(self):
        with patch.object(run, "dependent_state_exists", return_value=True), self.assertRaisesRegex(
                RuntimeError, "main-cicd"):
            run.stop({"cluster": "test"}, "main-infra")
        self.tf.assert_not_called()

    def test_addons_stop_preserves_application(self):
        with patch.object(run, "releases", return_value={"app": "deployed"}), self.assertRaisesRegex(
                RuntimeError, "application"):
            run.stop({"cluster": "test"}, "main-addons")
        self.tf.assert_not_called()
        self.uninstall.assert_not_called()

    def test_order(self):
        run.stop({"project": "test", "cluster": "test"})
        self.cleanup.assert_called_once_with({"project": "test", "cluster": "test"}, self.aws)
        self.audit.assert_called_once_with("test")
        self.assertEqual([c.args[:3] for c in self.tf.call_args_list],
                         [(root, "destroy", "-auto-approve") for root in reversed(run.ROOTS)])

    def test_application_failure(self):
        self.uninstall.side_effect = RuntimeError
        with self.assertRaises(RuntimeError):
            run.stop({"project": "test", "cluster": "test"})
        self.tf.assert_not_called()

    def test_destroy_failure(self):
        self.tf.side_effect = RuntimeError
        with self.assertRaises(RuntimeError):
            run.stop({"project": "test", "cluster": "test"})
        self.assertEqual(self.tf.call_count, 1)

    def test_incomplete_cleanup(self):
        self.managed.side_effect = [self.infra, self.addons, self.apps, [{"type": "repo", "name": "app"}]]
        with self.assertRaises(RuntimeError):
            run.stop({"project": "test", "cluster": "test"})
        self.assertEqual(self.tf.call_count, 1)

    @patch.object(run.time, "sleep")
    def test_wait_for_pipeline_before_uninstall(self, sleep):
        self.aws.side_effect = [{"pipelineExecutionSummaries": [
            {"pipelineExecutionId": "id", "status": status}]}
            for status in ("Queued", "InProgress", "Stopping", "Failed")]
        run.stop({"project": "test", "cluster": "test"})
        self.assertEqual(sleep.call_args_list, [call(20)] * 3)
        self.uninstall.assert_called_once()

    @patch.object(run.time, "monotonic", side_effect=[0, 900])
    def test_active_pipeline(self, clock):
        self.aws.return_value = {"pipelineExecutionSummaries": [
            {"pipelineExecutionId": "id", "status": "InProgress"}]}
        with self.assertRaisesRegex(TimeoutError, "active/id"):
            run.stop({"project": "test", "cluster": "test"})
        self.uninstall.assert_not_called()
        self.cleanup.assert_not_called()
        self.tf.assert_not_called()

    def test_missing_state_blocks_before_mutation(self):
        self.managed.side_effect = [[], [], self.apps]
        self.missing.return_value = ["keda/keda"]
        with self.assertRaisesRegex(RuntimeError, "main-infra.*main-addons"):
            run.stop({"cluster": "test"})
        self.uninstall.assert_not_called()
        self.cleanup.assert_not_called()
        self.tf.assert_not_called()

    def test_missing_addons_blocks_empty_root(self):
        self.managed.side_effect = [[]]
        self.missing.return_value = ["keda/keda"]
        with self.assertRaisesRegex(RuntimeError, "main-addons"):
            run.stop({"cluster": "test"}, "main-addons")
        self.tf.assert_not_called()

    @patch.object(run, "releases", return_value={})
    def test_preview_only_plans(self, releases):
        self.tf.return_value = '{"type":"change_summary","changes":{"remove":1}}'
        run.stop({"cluster": "test"}, dry_run=True)
        self.assertEqual([c.args[0] for c in self.tf.call_args_list], list(reversed(run.ROOTS)))
        for invocation in self.tf.call_args_list:
            self.assertEqual(invocation.args[1:4], ("plan", "-destroy", "-lock=false"))
        self.cleanup.assert_not_called()
        self.uninstall.assert_not_called()
        self.audit.assert_not_called()
        self.assertEqual(self.aws.call_count, 1)

    def test_failed_preview_never_falls_through_to_destroy(self):
        self.tf.side_effect = subprocess.CalledProcessError(1, "terraform")
        with self.assertRaisesRegex(RuntimeError, "Destroy plan failed"):
            run.stop({"cluster": "test"}, dry_run=True)
        self.assertTrue(all(c.args[1] == "plan" for c in self.tf.call_args_list))
        self.uninstall.assert_not_called()
        self.cleanup.assert_not_called()

    def test_retry_stop_without_state(self):
        self.aws.return_value = {"clusters": []}
        self.managed.side_effect = [[], [], [], [], [], []]
        run.stop({"project": "test", "cluster": "test"})
        self.cleanup.assert_called_once()
        self.tf.assert_not_called()


class NamespaceTests(unittest.TestCase):
    def test_adopt_only_existing_legacy_namespace(self):
        old = {"type": "kubernetes_namespace_v1", "name": "application", "instances": [
            {"attributes": {"id": "application", "metadata": [{"uid": "original"}]}}]}
        with tempfile.TemporaryDirectory() as tmp, patch.object(run, "ADDONS", Path(tmp)), \
                patch.object(run, "managed", side_effect=[[], [old], [old], [old]]), \
                patch.object(run, "run", side_effect=["", "other", "original"]) as command:
            path = Path(tmp) / "adopt_namespace.tf"
            run.adopt_application_namespace()
            command.assert_not_called()
            run.adopt_application_namespace()
            with self.assertRaisesRegex(RuntimeError, "different application"):
                run.adopt_application_namespace()
            self.assertFalse(path.exists())
            run.adopt_application_namespace()
            self.assertIn("to = kubernetes_namespace_v1.application", path.read_text())
            self.assertIn('id = "application"', path.read_text())

    config = {"prefix": "online-boutique", "services": ["redis-cart", "cartservice"]}

    @patch.object(run, "run")
    def test_scoped_uninstall(self, command):
        command.side_effect = [
            '[{"name":"online-boutique-cartservice","namespace":"application","status":"deployed"},'
            '{"name":"online-boutique-redis-cart","namespace":"redis-cart","status":"deployed"}]',
            None, None, "[]", '{"items":[]}',
        ]
        run.uninstall(self.config)
        self.assertFalse(any(c.args[:3] == ("kubectl", "delete", "namespace") for c in command.call_args_list))
        self.assertEqual([c.args[2:5] for c in command.call_args_list if c.args[1] == "uninstall"],
                         [("online-boutique-cartservice", "-n", "application"),
                          ("online-boutique-redis-cart", "-n", "redis-cart")])

    pod = json.dumps({"items": [{"kind": "Pod", "metadata": {
        "namespace": "application", "name": "redis-cart-123", "labels": {"app": "redis-cart"}}}]})

    @patch.object(run.time, "sleep")
    @patch.object(run, "run")
    def test_cleanup_waits_without_repeating_uninstall(self, command, sleep):
        release = '[{"name":"online-boutique-redis-cart","namespace":"application","status":"uninstalling"}]'
        command.side_effect = [release, None, release, self.pod, "[]", self.pod, "[]", '{"items":[]}']
        run.uninstall(self.config)
        self.assertEqual(sleep.call_args_list, [call(5), call(5)])
        self.assertEqual(sum(c.args[1] == "uninstall" for c in command.call_args_list), 1)

    @patch.object(run.time, "monotonic", side_effect=[0, 300])
    def test_cleanup_timeout_identifies_pod(self, clock):
        with patch.object(run, "run", side_effect=["[]", "[]", self.pod]), self.assertRaisesRegex(
                TimeoutError, "Pod application/redis-cart-123"):
            run.uninstall(self.config)

    def test_cleanup_api_failure_stops_immediately(self):
        error = subprocess.CalledProcessError(1, "kubectl")
        with patch.object(run, "run", side_effect=["[]", "[]", error]), self.assertRaises(
                subprocess.CalledProcessError):
            run.uninstall(self.config)

    @patch.object(run, "run")
    def test_foreign_namespace(self, command):
        command.return_value = '[{"name":"online-boutique-cartservice","namespace":"other","status":"deployed"}]'
        with self.assertRaises(RuntimeError):
            run.uninstall(self.config)
        self.assertFalse(any(c.args[:3] == ("kubectl", "delete", "namespace") for c in command.call_args_list))
        self.assertEqual(command.call_count, 1)
