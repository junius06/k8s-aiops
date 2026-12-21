variable "config" { type = any }
variable "region" { type = string }
variable "bucket_arn" { type = string }
locals {
  app         = var.config.application
  group       = var.config.group
  runner      = var.config.runner
  eks         = var.config.eks
  create_role = local.group.service_role_arn == null
}
resource "aws_iam_role" "deploy" {
  count = local.create_role ? 1 : 0
  name  = "${local.app.name}-codedeploy"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "codedeploy.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}
resource "aws_iam_role_policy_attachment" "deploy" {
  count      = local.create_role ? 1 : 0
  role       = aws_iam_role.deploy[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSCodeDeployRole"
}
resource "aws_codedeploy_app" "this" {
  name             = local.app.name
  compute_platform = local.app.platform
  tags             = local.app.tags
  lifecycle {
    precondition {
      condition     = local.app.platform == "Server" && (!var.config.enabled || length(var.pipeline_names) > 0)
      error_message = "실행기는 Server 플랫폼과 활성 파이프라인이 필요합니다."
    }
  }
}
resource "aws_codedeploy_deployment_group" "this" {
  app_name                    = aws_codedeploy_app.this.name
  deployment_group_name       = local.group.name
  service_role_arn            = local.create_role ? aws_iam_role.deploy[0].arn : local.group.service_role_arn
  deployment_config_name      = local.group.deployment_config
  outdated_instances_strategy = local.group.outdated_instances_strategy
  tags                        = local.app.tags
  deployment_style {
    deployment_type   = "IN_PLACE"
    deployment_option = "WITHOUT_TRAFFIC_CONTROL"
  }
  ec2_tag_filter {
    key   = local.group.tag_key
    value = local.group.tag_value
    type  = "KEY_AND_VALUE"
  }
  auto_rollback_configuration {
    enabled = length(local.group.rollback_events) > 0
    events  = length(local.group.rollback_events) > 0 ? local.group.rollback_events : null
  }
  dynamic "alarm_configuration" {
    for_each = length(local.group.alarms) > 0 ? [1] : []
    content {
      enabled                   = true
      alarms                    = local.group.alarms
      ignore_poll_alarm_failure = local.group.ignore_poll_alarm_failure
    }
  }
  dynamic "trigger_configuration" {
    for_each = local.group.triggers
    content {
      trigger_name       = trigger_configuration.value.name
      trigger_target_arn = trigger_configuration.value.topic_arn
      trigger_events     = trigger_configuration.value.events
    }
  }
  depends_on = [aws_iam_role_policy_attachment.deploy]
}
output "application" { value = aws_codedeploy_app.this.name }
output "group" { value = aws_codedeploy_deployment_group.this.deployment_group_name }

variable "pipeline_names" { type = list(string) }
output "app_arn" { value = aws_codedeploy_app.this.arn }
output "group_arn" { value = aws_codedeploy_deployment_group.this.arn }
