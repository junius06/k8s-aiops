variable "artifact_bucket_arn" { type = string }
variable "artifact_bucket_name" { type = string }

variable "project" {
  type = object({
    auto_build = optional(object({
      on_create = optional(bool, false)
    }), {})
    build_name             = string
    project_type           = optional(string, "default_project")
    description            = optional(string)
    public_build_access    = optional(bool, false)
    resource_access_role   = optional(string)
    build_badge            = optional(bool, false)
    concurrent_build_limit = optional(number, 0)
    build_timeout          = optional(number, 60)
    queued_timeout         = optional(number, 480)
    service_role           = optional(string)
    encryption_key         = optional(string)
    tags                   = optional(list(object({ key = string, value = string })), [])
    sources = map(object({
      source_provider = string
      repository      = optional(string)
      source_version  = optional(string)
      git_clone_depth = optional(number)
      git_submodules  = optional(bool)
      build_status    = optional(bool)
      status_context  = optional(string)
      target_url      = optional(string)
      credentials     = optional(object({ type = string, resource = string }))
    }))
    webhook = optional(object({
      enabled            = optional(bool, false)
      build_type         = optional(string, "single")
      batch_service_role = optional(string)
      manual_creation    = optional(bool, false)
      approval_required  = optional(string, "DISABLED")
      approval_role      = optional(list(string), [])
      filter_groups = optional(list(object({
        events = list(string)
        filters = optional(list(object({
          condition = optional(string, "START_BUILD")
          type      = string
          pattern   = string
        })), [])
      })), [])
    }), {})
    auto_retry   = optional(number, 0)
    role_name    = optional(string)
    computing    = optional(string, "ec2")
    architecture = optional(string, "x86_64")
    ec2 = optional(object({
      execution_mode   = optional(string, "container")
      environment_type = optional(string)
      host_kernel      = optional(string)
      certificate      = optional(string)
      capacity         = optional(string, "on_demand")
      fleet_arn        = optional(string)
      existing_role    = optional(bool, false)
      managed_ecr      = optional(object({ arn = string }))
      private          = optional(bool, false)
      docker_server    = optional(object({ compute_type = string, security_group_ids = optional(list(string), []) }))
      image            = string
      compute_type     = string
      privileged_mode  = optional(bool, false)
    }))
    lambda                      = optional(object({ image = string, compute_type = string }))
    image_pull_credentials_type = optional(string, "CODEBUILD")
    registry_credential         = optional(string)
    environment_variables = optional(list(object({
      name  = string
      value = string
      type  = optional(string, "PLAINTEXT")
    })), [])
    vpc          = optional(object({ id = string, subnets = list(string), security_group_ids = list(string) }))
    file_systems = optional(map(object({ location = string, mount_point = string, mount_options = optional(string) })), {})
    buildspec    = optional(string)
    batch = optional(object({
      enable = optional(bool, false)
      service_role = optional(object({
        create    = optional(bool, false)
        role_name = optional(string)
        role_arn  = optional(string)
      }), {})
    }), {})
    secondary_artifacts = optional(map(object({
      identifier             = string
      location               = string
      path                   = optional(string)
      name                   = optional(string)
      namespace_type         = string
      override_artifact_name = bool
      encryption_disabled    = bool
      packaging              = string
    })), {})
    artifacts = optional(object({
      namespace_type         = optional(string)
      override_artifact_name = optional(bool)
      encryption_disabled    = optional(bool)
      type                   = optional(string, "NO_ARTIFACTS")
      location               = optional(string)
      path                   = optional(string)
      name                   = optional(string)
      packaging              = optional(string, "ZIP")
    }), {})
    cache = optional(object({
      type      = optional(string, "NO_CACHE")
      location  = optional(string)
      namespace = optional(string)
      modes     = optional(list(string), [])
    }), {})
    logs = optional(object({
      group_name          = optional(string)
      encryption_disabled = optional(bool, false)
      cloudwatch          = optional(bool, true)
      retention_in_days   = optional(number, 30)
      stream_name         = optional(string)
      s3_location         = optional(string)
    }), {})
  })
  validation {
    condition = contains(keys(var.project.sources), "source1") && alltrue([
      for key, s in var.project.sources :
      contains(["NO_SOURCE", "CODEPIPELINE"], s.source_provider) ? key == "source1" : try(length(s.repository) > 0, false)
    ])
    error_message = "source1이 필요합니다. CODEPIPELINE, NO_SOURCE 외에는 repository가 필요합니다."
  }
  validation {
    condition = contains(["x86_64", "arm64"], var.project.architecture) && (
      var.project.computing == "lambda" ? var.project.lambda != null :
      var.project.computing == "ec2" && try(contains(["container", "instance"], var.project.ec2.execution_mode), false)
    )
    error_message = "computing에 맞는 ec2 또는 lambda 이미지와 사양을 지정하세요."
  }
  validation {
    condition = contains(["default_project", "runner_project"], var.project.project_type) && contains(["single", "batch"], var.project.webhook.build_type) && alltrue(flatten([
      for g in var.project.webhook.filter_groups : concat([length(g.events) > 0], [for f in g.filters : contains(["START_BUILD", "DO_NOT_START_BUILD"], f.condition)])
    ]))
    error_message = "프로젝트 유형, 웹훅 빌드 유형, 이벤트와 필터 조건을 확인하세요."
  }
}

variable "push_repository" {
  type    = object({ arn = string, url = string })
  default = null
}

variable "pipeline_start_arn" {
  type    = string
  default = null
}
variable "release_permissions" {
  type    = object({ projects = list(string), repositories = list(string) })
  default = null
}
