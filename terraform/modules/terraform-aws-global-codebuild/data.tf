data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "permissions" {
  count = var.project.service_role == null ? 1 : 0
  dynamic "statement" {
    for_each = var.project.logs.cloudwatch ? [1] : []
    content {
      actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      resources = ["${aws_cloudwatch_log_group.this[0].arn}:*"]
    }
  }
  dynamic "statement" {
    for_each = local.bucket_access ? [1] : []
    content {
      actions   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject"]
      resources = ["${var.artifact_bucket_arn}/*"]
    }
  }
  dynamic "statement" {
    for_each = local.bucket_access ? [1] : []
    content {
      actions   = ["s3:GetBucketLocation", "s3:GetBucketVersioning"]
      resources = [var.artifact_bucket_arn]
    }
  }
  dynamic "statement" {
    for_each = local.managed_ecr != null || var.push_repository != null ? [1] : []
    content {
      actions   = ["ecr:GetAuthorizationToken"]
      resources = ["*"]
    }
  }
  dynamic "statement" {
    for_each = local.managed_ecr[*]
    content {
      actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
      resources = [statement.value.arn]
    }
  }
  dynamic "statement" {
    for_each = var.push_repository[*]
    content {
      actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage"]
      resources = [statement.value.arn]
    }
  }
  dynamic "statement" {
    for_each = length(local.connections) > 0 ? [1] : []
    content {
      actions   = ["codeconnections:GetConnection", "codeconnections:GetConnectionToken", "codeconnections:UseConnection"]
      resources = local.connections
    }
  }

  dynamic "statement" {
    for_each = var.pipeline_start_arn[*]
    content {
      actions   = ["codepipeline:StartPipelineExecution"]
      resources = [statement.value]
    }
  }
  dynamic "statement" {
    for_each = var.release_permissions[*]
    content {
      actions   = ["codebuild:StartBuild", "codebuild:BatchGetBuilds"]
      resources = statement.value.projects
    }
  }
  dynamic "statement" {
    for_each = var.release_permissions[*]
    content {
      actions   = ["ecr:BatchGetImage", "ecr:PutImage"]
      resources = statement.value.repositories
    }
  }
}
