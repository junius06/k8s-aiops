data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["codepipeline.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "permissions" {
  statement {
    actions   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject"]
    resources = ["${var.artifact_bucket_arn}/*"]
  }
  statement {
    actions   = ["s3:GetBucketVersioning", "s3:GetBucketLocation"]
    resources = [var.artifact_bucket_arn]
  }
  statement {
    actions   = ["codestar-connections:UseConnection", "codeconnections:UseConnection"]
    resources = [var.connection_arn]
  }
  statement {
    actions   = ["codebuild:StartBuild", "codebuild:BatchGetBuilds"]
    resources = [var.build_project_arn]
  }
  statement {
    actions   = ["codedeploy:GetApplication", "codedeploy:ListDeploymentGroups", "codedeploy:GetApplicationRevision", "codedeploy:RegisterApplicationRevision"]
    resources = [var.deploy_app_arn]
  }
  statement {
    actions   = ["codedeploy:CreateDeployment", "codedeploy:ListDeployments", "codedeploy:GetDeploymentGroup"]
    resources = [var.deploy_group_arn]
  }
  statement {
    actions   = ["codedeploy:GetDeployment", "codedeploy:GetDeploymentConfig", "codedeploy:ListDeploymentConfigs"]
    resources = ["*"]
  }
}
