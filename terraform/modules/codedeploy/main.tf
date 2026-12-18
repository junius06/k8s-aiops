terraform {
  required_providers {
    aws = { source = "hashicorp/aws" }
  }
}
variable "name" { type = string }
variable "tag_key" { type = string }
variable "tag_value" { type = string }
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["codedeploy.amazonaws.com"]
    }
  }
}
resource "aws_iam_role" "this" {
  name               = "${var.name}-codedeploy"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}
resource "aws_iam_role_policy_attachment" "this" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSCodeDeployRole"
}
resource "aws_codedeploy_app" "this" {
  name             = var.name
  compute_platform = "Server"
}
resource "aws_codedeploy_deployment_group" "this" {
  app_name               = aws_codedeploy_app.this.name
  deployment_group_name  = var.name
  service_role_arn       = aws_iam_role.this.arn
  deployment_config_name = "CodeDeployDefault.OneAtATime"
  ec2_tag_filter {
    key   = var.tag_key
    value = var.tag_value
    type  = "KEY_AND_VALUE"
  }
  auto_rollback_configuration {
    enabled = true
    events  = ["DEPLOYMENT_FAILURE"]
  }
  depends_on = [aws_iam_role_policy_attachment.this]
}
output "app_name" { value = aws_codedeploy_app.this.name }
output "app_arn" { value = aws_codedeploy_app.this.arn }
output "group_name" { value = aws_codedeploy_deployment_group.this.deployment_group_name }
output "group_arn" { value = aws_codedeploy_deployment_group.this.arn }
