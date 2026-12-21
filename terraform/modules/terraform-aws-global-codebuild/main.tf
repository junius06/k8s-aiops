locals {
  p                = var.project
  connections      = [for s in local.p.sources : s.credentials.resource if try(s.credentials.type == "CODECONNECTIONS", false)]
  primary          = local.p.sources.source1
  secondary        = { for k, s in local.p.sources : k => s if k != "source1" }
  hook             = local.p.webhook
  pipeline         = local.primary.source_provider == "CODEPIPELINE"
  s3               = local.p.artifacts.type == "S3"
  managed_ecr      = local.lambda ? null : local.p.ec2.managed_ecr
  bucket_access    = local.pipeline || (local.s3 && local.p.artifacts.location == null)
  arm              = local.p.architecture == "arm64"
  lambda           = local.p.computing == "lambda"
  environment_type = local.lambda ? (local.arm ? "ARM_LAMBDA_CONTAINER" : "LINUX_LAMBDA_CONTAINER") : format("%s_%s", local.arm ? "ARM" : "LINUX", local.p.ec2.execution_mode == "instance" ? "EC2" : "CONTAINER")
  tags             = { for t in local.p.tags : t.key => t.value }
}

resource "aws_iam_role" "this" {
  count              = local.p.service_role == null ? 1 : 0
  name               = coalesce(local.p.role_name, "${local.p.build_name}-codebuild")
  assume_role_policy = data.aws_iam_policy_document.assume.json
  tags               = local.tags
}
resource "aws_cloudwatch_log_group" "this" {
  count             = local.p.logs.cloudwatch ? 1 : 0
  name              = coalesce(local.p.logs.group_name, "/aws/codebuild/${local.p.build_name}")
  retention_in_days = local.p.logs.retention_in_days
  tags              = local.tags
}
resource "aws_iam_role_policy" "this" {
  count  = local.p.service_role == null && (local.p.logs.cloudwatch || local.bucket_access || local.managed_ecr != null || var.push_repository != null || length(local.connections) > 0) ? 1 : 0
  role   = aws_iam_role.this[0].id
  policy = data.aws_iam_policy_document.permissions[0].json
}

resource "aws_codebuild_project" "this" {
  name                   = local.p.build_name
  description            = local.p.description
  service_role           = local.p.service_role != null ? local.p.service_role : aws_iam_role.this[0].arn
  project_visibility     = local.p.public_build_access ? "PUBLIC_READ" : "PRIVATE"
  resource_access_role   = local.p.public_build_access ? local.p.resource_access_role : null
  badge_enabled          = local.p.build_badge
  concurrent_build_limit = local.p.concurrent_build_limit == 0 ? null : local.p.concurrent_build_limit
  auto_retry_limit       = local.p.auto_retry
  build_timeout          = local.lambda ? null : local.p.build_timeout
  queued_timeout         = local.lambda ? null : local.p.queued_timeout
  encryption_key         = local.p.encryption_key
  tags                   = local.tags
  source_version         = local.primary.source_version
  depends_on             = [aws_iam_role_policy.this]

  # 프로젝트 자체의 생성 시점에만 실행한다. 기존 프로젝트에 옵션을 추가해도 실행하지 않는다.
  provisioner "local-exec" {
    when = create
    environment = {
      START_ON_CREATE = tostring(local.p.auto_build.on_create)
      PROJECT_NAME    = self.name
      PROJECT_REGION  = split(":", self.arn)[3]
      PROJECT_ACCOUNT = split(":", self.arn)[4]
    }
    command = <<-SH
      set -eu
      if [ "$START_ON_CREATE" = true ]; then
        account=$(aws sts get-caller-identity --region "$PROJECT_REGION" --query Account --output text)
        if [ "$account" != "$PROJECT_ACCOUNT" ]; then
          echo "AWS CLI account does not match the CodeBuild project account" >&2
          exit 1
        fi
        aws codebuild start-build --region "$PROJECT_REGION" --project-name "$PROJECT_NAME" --query build.id --output text
      fi
    SH
  }

  lifecycle {
    precondition {
      condition     = !local.p.auto_build.on_create || (!local.pipeline && local.p.project_type == "default_project" && try(local.hook.build_type, "single") != "batch")
      error_message = "초기 자동 빌드는 CodePipeline 소스, 러너 및 배치 프로젝트에서 사용할 수 없습니다."
    }
    precondition {
      condition     = local.lambda ? true : try(length(trimspace(local.p.ec2.image)) > 0 && contains(["on_demand", "reserved"], local.p.ec2.capacity) && (local.p.ec2.capacity != "reserved" || local.p.ec2.fleet_arn != null), false)
      error_message = "EC2 이미지와 용량 유형을 확인하세요. reserved에는 fleet_arn이 필요합니다."
    }
    precondition {
      condition     = local.lambda ? true : (!local.p.ec2.private || local.p.registry_credential != null) && (local.p.service_role != null || (!local.p.ec2.existing_role && local.p.ec2.certificate == null && (local.managed_ecr != null || local.p.image_pull_credentials_type != "SERVICE_ROLE")))
      error_message = "private 레지스트리에는 credential이 필요합니다. 인증서 또는 외부 이미지 SERVICE_ROLE 사용 시 existing_role과 role_arn을 지정하세요."
    }
    precondition {
      condition     = !local.p.public_build_access || local.p.resource_access_role != null
      error_message = "공개 빌드에는 resource_access_role ARN이 필요합니다."
    }
    precondition {
      condition     = (local.pipeline == (local.p.artifacts.type == "CODEPIPELINE")) && (!local.pipeline || (!local.p.build_badge && !local.hook.enabled && local.primary.source_version == null))
      error_message = "CODEPIPELINE 소스와 아티팩트는 함께 사용하고 배지, 웹훅, source_version은 해제하세요."
    }
    precondition {
      condition     = local.p.project_type != "runner_project" || (local.hook.enabled && local.hook.build_type == "single" && length(local.hook.filter_groups) == 0)
      error_message = "Runner는 단일 웹훅을 켜고 filter_groups를 비워야 합니다."
    }
    precondition {
      condition     = !local.batch_enabled || local.create_batch_role || try(length(local.batch_role) > 0, false)
      error_message = "배치 빌드에는 batch_service_role이 필요합니다."
    }
    precondition {
      condition     = local.p.service_role != null || (length(local.p.secondary_artifacts) == 0 && local.p.vpc == null && local.p.cache.type != "S3" && local.p.logs.s3_location == null && (!local.s3 || local.p.artifacts.location == null) && alltrue([for s in local.p.sources : !contains(["S3", "CODECOMMIT"], s.source_provider) && (s.credentials == null || try(s.credentials.type == "CODECONNECTIONS", false))]) && alltrue([for v in local.p.environment_variables : v.type == "PLAINTEXT"]) && local.p.registry_credential == null)
      error_message = "외부 버킷, VPC, 별도 자격 증명, CodeCommit, 비밀 변수에는 필요한 권한이 있는 service_role ARN을 지정하세요."
    }
  }

  source {
    buildspec           = local.p.buildspec
    type                = local.primary.source_provider
    location            = local.primary.repository
    git_clone_depth     = local.primary.git_clone_depth
    report_build_status = local.primary.build_status
    dynamic "git_submodules_config" {
      for_each = local.primary.git_submodules[*]
      content {
        fetch_submodules = git_submodules_config.value
      }
    }
    dynamic "auth" {
      for_each = local.primary.credentials[*]
      content {
        type     = auth.value.type
        resource = auth.value.resource
      }
    }
    dynamic "build_status_config" {
      for_each = local.primary.build_status == true ? [1] : []
      content {
        context    = local.primary.status_context
        target_url = local.primary.target_url
      }
    }
  }
  dynamic "secondary_sources" {
    for_each = local.secondary
    content {
      source_identifier   = secondary_sources.key
      type                = secondary_sources.value.source_provider
      location            = secondary_sources.value.repository
      git_clone_depth     = secondary_sources.value.git_clone_depth
      report_build_status = secondary_sources.value.build_status
      dynamic "git_submodules_config" {
        for_each = secondary_sources.value.git_submodules[*]
        content {
          fetch_submodules = git_submodules_config.value
        }
      }
      dynamic "auth" {
        for_each = secondary_sources.value.credentials[*]
        content {
          type     = auth.value.type
          resource = auth.value.resource
        }
      }
      dynamic "build_status_config" {
        for_each = secondary_sources.value.build_status == true ? [1] : []
        content {
          context    = secondary_sources.value.status_context
          target_url = secondary_sources.value.target_url
        }
      }
    }
  }

  dynamic "secondary_source_version" {
    for_each = { for k, s in local.secondary : k => s if s.source_version != null }
    content {
      source_identifier = secondary_source_version.key
      source_version    = secondary_source_version.value.source_version
    }
  }
  environment {
    type        = coalesce(try(local.p.ec2.environment_type, null), local.environment_type)
    host_kernel = try(local.p.ec2.host_kernel, null)
    certificate = try(local.p.ec2.certificate, null)
    dynamic "fleet" {
      for_each = try(local.p.ec2.fleet_arn[*], [])
      content {
        fleet_arn = fleet.value
      }
    }
    dynamic "docker_server" {
      for_each = try(local.p.ec2.docker_server[*], [])
      content {
        compute_type       = docker_server.value.compute_type
        security_group_ids = docker_server.value.security_group_ids
      }
    }
    image                       = local.lambda ? local.p.lambda.image : local.p.ec2.image
    compute_type                = local.lambda ? local.p.lambda.compute_type : local.p.ec2.compute_type
    privileged_mode             = local.lambda ? false : local.p.ec2.privileged_mode
    image_pull_credentials_type = local.p.image_pull_credentials_type
    dynamic "registry_credential" {
      for_each = local.p.registry_credential[*]
      content {
        credential          = registry_credential.value
        credential_provider = "SECRETS_MANAGER"
      }
    }
    dynamic "environment_variable" {
      for_each = concat(local.p.environment_variables, [for repo in var.push_repository[*] : {
        name  = "ECR_REPOSITORY_URI"
        type  = "PLAINTEXT"
        value = repo.url
      }])
      content {
        name  = environment_variable.value.name
        type  = environment_variable.value.type
        value = environment_variable.value.value
      }
    }
  }
  dynamic "vpc_config" {
    for_each = local.p.vpc[*]
    content {
      vpc_id             = vpc_config.value.id
      subnets            = vpc_config.value.subnets
      security_group_ids = vpc_config.value.security_group_ids
    }
  }
  dynamic "build_batch_config" {
    for_each = local.batch_enabled ? [1] : []
    content {
      service_role = local.batch_role
    }
  }
  dynamic "file_system_locations" {
    for_each = local.p.file_systems
    content {
      type          = "EFS"
      identifier    = file_system_locations.key
      location      = file_system_locations.value.location
      mount_point   = file_system_locations.value.mount_point
      mount_options = file_system_locations.value.mount_options
    }
  }
  dynamic "secondary_artifacts" {
    for_each = local.p.secondary_artifacts
    content {
      type                   = "S3"
      artifact_identifier    = secondary_artifacts.value.identifier
      location               = secondary_artifacts.value.location
      name                   = coalesce(secondary_artifacts.value.name, secondary_artifacts.value.identifier)
      path                   = secondary_artifacts.value.path
      packaging              = secondary_artifacts.value.packaging
      namespace_type         = secondary_artifacts.value.namespace_type
      override_artifact_name = secondary_artifacts.value.override_artifact_name
      encryption_disabled    = secondary_artifacts.value.encryption_disabled
    }
  }
  artifacts {
    namespace_type         = local.s3 ? local.p.artifacts.namespace_type : null
    override_artifact_name = local.s3 ? local.p.artifacts.override_artifact_name : null
    encryption_disabled    = local.s3 ? local.p.artifacts.encryption_disabled : null
    type                   = local.p.artifacts.type
    location               = local.s3 ? coalesce(local.p.artifacts.location, var.artifact_bucket_name) : null
    path                   = local.s3 ? local.p.artifacts.path : null
    name                   = local.s3 ? coalesce(local.p.artifacts.name, local.p.build_name) : null
    packaging              = local.s3 ? local.p.artifacts.packaging : null
  }
  cache {
    cache_namespace = local.p.cache.type == "S3" ? local.p.cache.namespace : null
    type            = local.p.cache.type
    location        = local.p.cache.type == "S3" ? local.p.cache.location : null
    modes           = local.p.cache.type == "LOCAL" ? local.p.cache.modes : null
  }
  logs_config {
    cloudwatch_logs {
      status      = local.p.logs.cloudwatch ? "ENABLED" : "DISABLED"
      group_name  = local.p.logs.cloudwatch ? aws_cloudwatch_log_group.this[0].name : null
      stream_name = local.p.logs.stream_name
    }
    dynamic "s3_logs" {
      for_each = local.p.logs.s3_location[*]
      content {
        status              = "ENABLED"
        location            = s3_logs.value
        encryption_disabled = local.p.logs.encryption_disabled
      }
    }
  }
}
