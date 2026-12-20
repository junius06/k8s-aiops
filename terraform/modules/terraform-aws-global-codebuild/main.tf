terraform {
  required_providers {
    aws = { source = "hashicorp/aws" }
  }
}
variable "name" { type = string }
variable "image" { type = string }
variable "compute_type" { type = string }
variable "buildspec" { type = string }
variable "artifact_bucket_arn" { type = string }
resource "aws_iam_role" "this" {
  name               = "${var.name}-codebuild"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}
resource "aws_cloudwatch_log_group" "this" {
  name              = "/aws/codebuild/${var.name}"
  retention_in_days = 30
}
resource "aws_iam_role_policy" "this" {
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.permissions.json
}
resource "aws_codebuild_project" "this" {
  name         = var.name
  service_role = aws_iam_role.this.arn
  artifacts { type = "CODEPIPELINE" }
  environment {
    compute_type = var.compute_type
    image        = var.image
    type         = "LINUX_CONTAINER"
  }
  source {
    type      = "CODEPIPELINE"
    buildspec = var.buildspec
  }
  depends_on = [aws_iam_role_policy.this]
  logs_config {
    cloudwatch_logs {
      group_name = aws_cloudwatch_log_group.this.name
    }
  }
}
output "name" { value = aws_codebuild_project.this.name }
output "arn" { value = aws_codebuild_project.this.arn }
