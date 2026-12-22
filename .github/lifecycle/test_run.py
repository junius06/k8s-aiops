"""Exercise lifecycle ordering without credentials or network access."""
from contextlib import ExitStack
import os
import unittest
from unittest.mock import patch

os.environ.setdefault("WORK", "/tmp/unused")
import run


class LifecycleTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.tf = stack.enter_context(patch.object(run, "tf"))
        self.outputs = stack.enter_context(patch.object(run, "outputs", return_value={}))
        stack.enter_context(patch.object(run, "connect"))
        self.uninstall = stack.enter_context(patch.object(run, "uninstall"))
        self.managed = stack.enter_context(patch.object(run, "managed", side_effect=[
            [{"type": "aws_eks_cluster", "instances": [{"attributes": {"name": "test"}}]}],
            [{"type": "aws_codepipeline"}], [], [],
        ]))

    def test_start_gate(self):
        self.outputs.return_value = {"eks_cluster_endpoints": {"test": "endpoint"}}
        with patch.object(run, "ready", side_effect=TimeoutError), self.assertRaises(TimeoutError):
            run.start({"addons": []})
        self.tf.assert_called_once_with(run.INFRA, "apply", "-auto-approve", "-lock-timeout=5m")

    def test_order(self):
        run.stop({})
        self.assertEqual([call.args[:2] for call in self.tf.call_args_list], [
            (run.CICD, "destroy"), (run.INFRA, "plan"), (run.INFRA, "apply")])
        self.assertIn("-destroy", self.tf.call_args_list[1].args)
        self.assertIn("stop.tfplan", self.tf.call_args_list[2].args)

    def test_application_failure(self):
        self.uninstall.side_effect = RuntimeError
        with self.assertRaises(RuntimeError):
            run.stop({})
        self.tf.assert_not_called()

    def test_destroy_failure(self):
        self.tf.side_effect = RuntimeError
        with self.assertRaises(RuntimeError):
            run.stop({})
        self.assertEqual(self.tf.call_count, 1)

    def test_incomplete_cleanup(self):
        self.managed.side_effect = [[{"type": "aws_eks_cluster", "instances": [
            {"attributes": {"name": "test"}}]}], [{}], [{}]]
        with self.assertRaises(RuntimeError):
            run.stop({})
        self.assertEqual(self.tf.call_count, 1)

    def test_active_pipeline(self):
        self.outputs.return_value = {"pipeline_name": {"pipeline": "active"}}
        with patch.object(run, "aws", return_value={"pipelineExecutionSummaries": [
                {"status": "InProgress"}]}), self.assertRaises(RuntimeError):
            run.stop({})
        self.uninstall.assert_not_called()
        self.tf.assert_not_called()


class NamespaceTests(unittest.TestCase):
    config = {"prefix": "online-boutique", "services": ["redis-cart", "cartservice"]}

    @patch.object(run, "run")
    def test_scoped_uninstall(self, command):
        command.side_effect = [
            '[{"name":"online-boutique-cartservice","namespace":"cartservice","status":"deployed"},'
            '{"name":"online-boutique-redis-cart","namespace":"redis-cart","status":"deployed"}]',
            None, None, "[]", '{"items":[]}',
        ]
        run.uninstall(self.config)
        self.assertEqual([c.args[2:5] for c in command.call_args_list if c.args[1] == "uninstall"],
                         [("online-boutique-cartservice", "-n", "cartservice"),
                          ("online-boutique-redis-cart", "-n", "redis-cart")])

    @patch.object(run, "run")
    def test_foreign_namespace(self, command):
        command.return_value = '[{"name":"online-boutique-cartservice","namespace":"other","status":"deployed"}]'
        with self.assertRaises(RuntimeError):
            run.uninstall(self.config)
        self.assertEqual(command.call_count, 1)
