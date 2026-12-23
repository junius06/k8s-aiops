################
# 공통 사항
################
locals {
  template_vars = {
    env         = var.env
    project     = var.project
    region_name = var.region_name
    region      = var.region
    account_id  = var.account_id
  }
}

################
# CodeBuild
################
locals {
  options      = { for k, p in local.codebuilds : k => p.additional_options if can(p.additional_options) }
  ec2_specs    = { for k, p in local.codebuilds : k => p.ec2 if p.computing == "ec2" && can(p.ec2.environment_image) }
  managed      = { for k, e in local.ec2_specs : k => e.managed if e.environment_image == "managed" }
  custom       = { for k, e in local.ec2_specs : k => e.custom if e.environment_image == "custom" }
  ecr          = { for k, c in local.custom : k => c.ecr if c.registry_ecr }
  external     = { for k, c in local.custom : k => c.external_registry if !c.registry_ecr }
  own_ecr      = { for k, e in local.ecr : k => aws_ecr_repository.build[e.repository_key] if try(e.repository_key, "") != "" }
  existing_ecr = { for k, e in local.ecr : k => e if try(e.repository_key, "") == "" }
  custom_types = { arm = "ARM_CONTAINER", linux = "LINUX_CONTAINER", linux_gpu = "LINUX_GPU_CONTAINER" }
  sizes        = { for size in ["micro", "small", "medium", "large", "xlarge", "2xlarge"] : size => "BUILD_GENERAL1_${upper(size)}" }
  images = merge(
    { for k, c in local.managed : k => {
      image            = c.execution_mode == "container" && try(c.image_version, "latest") != "latest" ? "${split(":", c.image)[0]}:${c.image_version}" : c.image
      execution_mode   = c.execution_mode
      environment_type = try(c.gpu_enhanced_system, false) ? "LINUX_GPU_CONTAINER" : format("%s_%s", can(regex("aarch64", c.image)) ? "ARM" : "LINUX", c.execution_mode == "instance" ? "EC2" : "CONTAINER")
    } },
    { for k, r in local.own_ecr : k => {
      image       = "${r.repository_url}:${coalesce(try(local.ecr[k].image, null), "latest")}"
      managed_ecr = { arn = r.arn }
    } },
    { for k, c in local.existing_ecr : k => {
      image = coalesce(try(c.ecr_repository_uri, ""), try("${data.aws_ecr_repository.existing[k].repository_url}:${coalesce(c.image, "latest")}", null))
    } },
    { for k, c in local.external : k => { image = c.url } }
  )
  environments = {
    for k, o in local.options : k => {
      service_role   = local.codebuilds[k].service_role.create ? null : local.codebuilds[k].service_role.role_arn
      role_name      = local.codebuilds[k].service_role.create ? try(local.codebuilds[k].service_role.role_name, null) : null
      auto_retry     = try(o.auto_retry, 0)
      build_timeout  = try(o.time_limit.hours * 60 + o.time_limit.minutes, 60)
      queued_timeout = try(o.time_limit_while_waiting.hours * 60 + o.time_limit_while_waiting.minutes, 480)
      architecture   = try(local.codebuilds[k].lambda.architecture, "x86_64")
      ec2 = local.codebuilds[k].computing != "ec2" ? null : merge(local.images[k], {
        environment_type = try(local.images[k].environment_type, local.custom_types[local.custom[k].environment_type])
        compute_type     = try(local.sizes[o.instance_size], o.instance_size)
        privileged_mode  = try(o.auth, false)
        host_kernel      = { latest = null, kernel-6 = "LINUX_KERNEL_6", kernel-4 = "LINUX_KERNEL_4" }[try(o.host_kernel, "latest")]
        certificate      = try(o.certificates.install, false) ? "arn:aws:s3:::${o.certificates.s3.bucket_name}/${o.certificates.s3.object_key}" : null
        docker_server = try(o.docker_server.enable, false) ? {
          compute_type       = local.sizes[o.docker_server.docker_computing_size]
          security_group_ids = try(o.docker_server.security_group_ids, [])
        } : null
      })
      image_pull_credentials_type = contains(keys(local.ecr), k) || try(local.external[k].credentials != "", false) ? "SERVICE_ROLE" : "CODEBUILD"
      registry_credential         = try(coalesce(local.external[k].credentials, ""), null)
      vpc = local.codebuilds[k].computing == "ec2" && try(o.vpc != "", false) ? {
        id                 = o.vpc
        subnets            = flatten([o.subnet])
        security_group_ids = flatten([o.security_group])
      } : null
      file_systems = { for id, f in try(o.file_system, {}) : id => {
        location      = "${f.id}.efs.${var.region}.amazonaws.com:/${trimprefix(try(f.directory_path, ""), "/")}"
        mount_point   = f.mount_point
        mount_options = try(coalesce(f.mount_option, ""), null)
      } if try(f.id != "", false) && local.codebuilds[k].computing == "ec2" }
      environment_variables = concat(
        [for v in try(o.environment_variables, []) : merge(v, { type = v.type == "PARAMETER" ? "PARAMETER_STORE" : v.type })],
        [for name, value in {
          CODEBUILD_CONFIG_AUTO_DISCOVER     = tostring(try(o.report_auto_search_info.enabled, false))
          CODEBUILD_CONFIG_AUTO_DISCOVER_DIR = try(o.report_auto_search_info.enabled, false) ? try(o.report_auto_search_info.auto_search_directory, "") : ""
        } : { name = name, value = value, type = "PLAINTEXT" } if value != ""]
      )
    }
  }
}

locals {
  artifact_sets = { for k, p in local.codebuilds : k => p.artifacts if can(p.artifacts.artifact1) }
  destinations = {
    for k, a in local.artifact_sets : k => {
      for id, d in a : id => {
        identifier             = try(d.identifier, id)
        type                   = { none = "NO_ARTIFACTS", s3 = "S3", "amazon s3" = "S3", codepipeline = "CODEPIPELINE" }[lower(d.type)]
        location               = try(coalesce(d.bucket_name, ""), null)
        path                   = try(coalesce(d.path, ""), null)
        name                   = try(coalesce(d.object_name, ""), null)
        namespace_type         = upper(try(d.namespace_type, "none"))
        override_artifact_name = try(d.semantic_versioning_enable, false)
        encryption_disabled    = try(d.artifact_encryption_disable, false)
        packaging              = try(d.packaging, "ZIP")
      } if startswith(id, "artifact") && try(d.enabled, true)
    }
  }
  caches = { for k, a in local.artifact_sets : k => a.additional_options.cache if can(a.additional_options.cache) }
  build_outputs = {
    for k, d in local.destinations : k => {
      artifacts           = d.artifact1
      secondary_artifacts = { for id, a in d : id => a if id != "artifact1" && a.type == "S3" }
      encryption_key      = try(coalesce(local.artifact_sets[k].additional_options.encryption_key, ""), null)
      cache = {
        type      = { none = "NO_CACHE", s3 = "S3", local = "LOCAL" }[try(local.caches[k].type, "none")]
        location  = try(join("/", compact([local.caches[k].s3.bucket_name, local.caches[k].s3.prefix])), null)
        namespace = try(coalesce(local.caches[k].s3.namespace, ""), null)
        modes = [for mode, on in {
          LOCAL_SOURCE_CACHE       = try(local.caches[k].local.source_cache, false)
          LOCAL_DOCKER_LAYER_CACHE = try(local.caches[k].local.docker_layer_cache, false)
          LOCAL_CUSTOM_CACHE       = try(local.caches[k].local.custom_cache, false)
        } : mode if on]
      }
      logs = {
        cloudwatch          = try(local.codebuilds[k].logs.cloudwatch.enabled, local.codebuilds[k].logs.cloudwatch.enable, true)
        group_name          = try(coalesce(local.codebuilds[k].logs.cloudwatch.group_name, ""), null)
        stream_name         = try(coalesce(local.codebuilds[k].logs.cloudwatch.stream_name_prefix, ""), null)
        s3_location         = try(local.codebuilds[k].logs.s3.enabled, local.codebuilds[k].logs.s3.enable, false) ? join("/", compact([local.codebuilds[k].logs.s3.bucket_name, local.codebuilds[k].logs.s3.prefix])) : null
        encryption_disabled = try(local.codebuilds[k].logs.s3.encryption_disable, false)
      }
    }
  }
}

locals {
  build_files = {
    for f in fileset("${path.module}/codebuild", "*.yaml") :
    trimsuffix(f, ".yaml") => yamldecode(templatefile("${path.module}/codebuild/${f}", local.template_vars)) if f != "values.yaml"
  }
  codebuilds = {
    for k, p in local.build_files : k => p
    if try(p.enabled, true) && (upper(p.sources.source1.source_provider) != "CODEPIPELINE" || var.repository != null)
  }
  source_types = {
    NONE                       = "NO_SOURCE"
    "GITHUB ENTERPRISE SERVER" = "GITHUB_ENTERPRISE"
    "GITLAB SELFMANAGED"       = "GITLAB_SELF_MANAGED"
    "AMAZON S3"                = "S3"
    "AWS CODECOMMIT"           = "CODECOMMIT"
  }
  build_sources = {
    for k, p in local.codebuilds : k => {
      for id, s in p.sources : id => merge(s, {
        credentials = try(s.credentials.override, s.credentials != null, false) ? {
          type     = try(s.credentials.type, null)
          resource = try(s.credentials.resource, s.credentials.codeconnections.arn, data.aws_codestarconnections_connection.github[s.credentials.codeconnections.key].arn)
        } : null
        source_provider = lookup(local.source_types, upper(s.source_provider), upper(s.source_provider))
        repository = (try(s.repository_selection, "") == "github_scope_webhook" ? "CODEBUILD_DEFAULT_WEBHOOK_SOURCE_LOCATION" :
          contains(["my_repository", "my_account_repository"], try(s.repository_selection, "")) ? "https://github.com/${s.repository_name}.git" :
        try(coalesce(try(s.repository_url, ""), try(s.repository, "")), null))
        source_version = try(coalesce(s.source_version, ""), null)
        target_url     = try(coalesce(s.target_url, ""), null)
      })
    }
  }
  # 서비스별 경로 필터와 분리된 릴리스 전용 웹훅에서 사용한다.
  release_tag_pattern = "^refs/tags/(0\\.[1-9][0-9]*|[1-9][0-9]*\\.(0|[1-9][0-9]*))\\.(0|[1-9][0-9]*)$"
  hooks = {
    for k, p in local.codebuilds : k => merge(p.webhook, {
      approval_role = try([for role, on in p.webhook.approval_role : role if on], p.webhook.approval_role, [])
      filter_groups = try(p.project_type, "") == "runner_project" ? [] : try(p.webhook.filter_groups, [
        for id, g in p.webhook : {
          events  = [for event, on in g.event_type : event if on]
          filters = [for f in try(g.filter, []) : f if f.type != "" && f.pattern != ""]
        } if startswith(id, "filter_group_")
      ])
    }) if can(p.webhook)
  }
  projects = {
    for k, p in local.codebuilds : k => merge(p, {
      sources   = local.build_sources[k]
      webhook   = try(local.hooks[k], null)
      buildspec = file("${path.module}/codebuild/buildspec/${p.buildspec}.yaml")
    }, try(local.environments[k], {}), try(local.build_outputs[k], {}))
  }
}

################
# CodeDeploy
################
locals {
  release_config     = yamldecode(templatefile("${path.module}/codedeploy/values.yaml", local.template_vars))
  service_namespaces = ["application"]
  release_services   = sort(distinct(concat(keys(local.codebuilds), local.release_config.eks.external_services)))
  release = merge(local.release_config, {
    namespaces      = local.service_namespaces
    namespace_group = "codedeploy:${local.release_config.application.name}:namespace-creators"
    enabled = local.release_config.enabled == "auto" ? contains(
      data.aws_eks_clusters.available[0].names, local.release_config.eks.cluster
    ) : tobool(local.release_config.enabled)
  })
}

################
# CodePipeline
################
locals {
  pipeline_files = {
    for filename in fileset("${path.module}/codepipeline", "*.yaml") :
    trimsuffix(filename, ".yaml") => yamldecode(templatefile("${path.module}/codepipeline/${filename}", local.template_vars))
  }
  codepipelines = { for key, p in local.pipeline_files : key => p if try(p.enabled, true) }
  pipeline_sources = { for k, p in local.codepipelines : k => {
    connection = try(var.repository.connection_arn, local.build_sources[p.source.service].source1.credentials.resource)
    repository = try(var.repository.name, local.build_files[p.source.service].sources.source1.repository_name)
    branch     = try(var.repository.branch, local.build_sources[p.source.service].source1.source_version)
  } }
}

locals {
  release_target = join("\n", [
    var.region, local.release.eks.cluster, join(",", local.release_services), local.release.eks.release_prefix,
    local.release.eks.timeout, tostring(local.release.eks.history_max), tostring(local.release.eks.atomic), ""
  ])
  release_projects = {
    for k, repo in aws_ecr_repository.build : k => {
      project    = module.codebuild[k].name
      repository = repo.repository_url
    } if contains(keys(local.projects), k)
  }
}

################
# Workloads
################
locals {
  workload_permissions = {
    for service, permission in local.release.workloads :
    service => permission if local.release.enabled && permission.enabled
  }
}