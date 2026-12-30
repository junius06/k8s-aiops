locals {
  slack_notifier_code = <<-PYTHON
import json
import os
import urllib.request

def lambda_handler(event, context):
    webhook_url = os.environ["SLACK_WEBHOOK_URL"]
    for record in event.get("Records", []):
        sns = record.get("Sns", {})
        subject = sns.get("Subject") or "AWS SNS Notification"
        message = sns.get("Message") or ""

        try:
            alarm = json.loads(message)
        except (TypeError, ValueError):
            alarm = None

        if isinstance(alarm, dict) and "AlarmName" in alarm:
            state = alarm.get("NewStateValue", "UNKNOWN")
            icon = {"ALARM": "🚨", "OK": "✅"}.get(state, "⚠️")
            text = (
                f"{icon} *[{state}] {alarm.get('AlarmName')}*\n"
                f"• 설명: {alarm.get('AlarmDescription', '-')}\n"
                f"• 원인: {alarm.get('NewStateReason', '-')}\n"
                f"• 시각: {alarm.get('StateChangeTime', '-')}"
            )
        else:
            text = f"🔔 *{subject}*\n{message}"

        req = urllib.request.Request(
            webhook_url,
            data=json.dumps({"text": text}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=10) as resp:
            resp.read()

    return {"statusCode": 200}
PYTHON
}

data "archive_file" "this" {
  for_each    = var.lambda_info
  type        = "zip"
  output_path = "${path.root}/.terraform/lambda-${each.key}.zip"

  source {
    content  = local.slack_notifier_code
    filename = "lambda_function.py"
  }
}

resource "aws_lambda_function" "this" {
  for_each = var.lambda_info

  function_name    = each.value.lambda_function_name
  role             = each.value.lambda_function_role_arn
  runtime          = each.value.lambda_function_runtime
  architectures    = [each.value.lambda_function_architectures]
  handler          = each.value.lambda_function_handler
  timeout          = each.value.lambda_function_timeout
  filename         = data.archive_file.this[each.key].output_path
  source_code_hash = data.archive_file.this[each.key].output_base64sha256

  environment {
    variables = merge(each.value.lambda_function_env_var, var.sensitive_env_vars)
  }

  logging_config {
    log_format = each.value.lambda_function_log_format
    log_group  = each.value.lambda_function_log_group
  }

  tags = each.value.lambda_function_tags
}

resource "aws_lambda_permission" "sns" {
  for_each = { for k, v in var.lambda_info : k => v if v.sns_topic_arn != "" }

  statement_id  = "AllowSNSInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this[each.key].function_name
  principal     = "sns.amazonaws.com"
  source_arn    = each.value.sns_topic_arn
}

resource "aws_sns_topic_subscription" "this" {
  for_each = { for k, v in var.lambda_info : k => v if v.sns_topic_arn != "" }

  topic_arn = each.value.sns_topic_arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.this[each.key].arn

  depends_on = [aws_lambda_permission.sns]
}
