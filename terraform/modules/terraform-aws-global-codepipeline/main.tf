terraform {
  required_providers {
    aws = { source = "hashicorp/aws" }
  }
}
variable "name" { type = string }
variable "detect_changes" { type = bool }
variable "execution_mode" { type = string }
variable "artifact_bucket_name" { type = string }

variable "connection_arn" { type = string }
variable "repository_id" { type = string }
variable "branch_name" { type = string }
variable "build_project_name" { type = string }

variable "deploy_enabled" { type = bool }
variable "deploy_app_name" { type = string }
variable "deploy_group_name" { type = string }


variable "role_arn" { type = string }
resource "aws_codepipeline" "this" {
  name           = var.name
  role_arn       = var.role_arn
  pipeline_type  = "V2"
  execution_mode = var.execution_mode
  variable { name = "ReleaseVersion" }
  variable { name = "ReleaseCommit" }
  artifact_store {
    location = var.artifact_bucket_name
    type     = "S3"
  }
  stage {
    name = "Source"
    action {
      name             = "Source"
      category         = "Source"
      owner            = "AWS"
      provider         = "CodeStarSourceConnection"
      version          = "1"
      namespace        = "SourceVars"
      output_artifacts = ["source"]
      configuration = {
        ConnectionArn    = var.connection_arn
        DetectChanges    = tostring(var.detect_changes)
        FullRepositoryId = var.repository_id
        BranchName       = var.branch_name
      }
    }
  }
  stage {
    name = "Build"
    action {
      name             = "Build"
      category         = "Build"
      owner            = "AWS"
      provider         = "CodeBuild"
      version          = "1"
      input_artifacts  = ["source"]
      output_artifacts = ["build"]
      configuration = {
        ProjectName = var.build_project_name
        EnvironmentVariables = jsonencode([
          { name = "CHART_COMMIT", value = "#{SourceVars.CommitId}", type = "PLAINTEXT" },
          { name = "RELEASE_VERSION", value = "#{variables.ReleaseVersion}", type = "PLAINTEXT" },
          { name = "RELEASE_COMMIT", value = "#{variables.ReleaseCommit}", type = "PLAINTEXT" }
        ])
      }
    }
  }
  dynamic "stage" {
    for_each = var.deploy_enabled ? [1] : []
    content {
      name = "Deploy"
      action {
        name            = "Deploy"
        category        = "Deploy"
        owner           = "AWS"
        provider        = "CodeDeploy"
        version         = "1"
        input_artifacts = ["build"]
        configuration = {
          ApplicationName     = var.deploy_app_name
          DeploymentGroupName = var.deploy_group_name
        }
      }
    }
  }

}
output "name" { value = aws_codepipeline.this.name }

output "arn" { value = aws_codepipeline.this.arn }
