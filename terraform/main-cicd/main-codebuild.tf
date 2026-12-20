locals {
  # 프로젝트와 공통 Buildspec을 별도로 읽는다. 셸의 ${...} 표현은 그대로 둔다.
  buildspecs = {
    for f in fileset("${path.module}/codebuild/buildspec", "*.yaml") :
    trimsuffix(f, ".yaml") => file("${path.module}/codebuild/buildspec/${f}")
  }
  build_files = {
    for f in fileset("${path.module}/codebuild", "*.yaml") :
    trimsuffix(f, ".yaml") => yamldecode(templatefile("${path.module}/codebuild/${f}", {
      project_name = var.project_name
      env          = var.env
      region       = var.region
    }))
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
        source_provider = lookup(local.source_types, upper(s.source_provider), upper(s.source_provider))
        repository = (try(s.repository_selection, "") == "github_scope_webhook" ? "CODEBUILD_DEFAULT_WEBHOOK_SOURCE_LOCATION" :
          try(s.repository_selection, "") == "my_account_repository" ? "https://github.com/${s.repository_name}.git" :
        try(coalesce(try(s.repository_url, ""), try(s.repository, "")), null))
        source_version = try(coalesce(s.source_version, ""), null)
        target_url     = try(coalesce(s.target_url, ""), null)
      })
    }
  }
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
      buildspec = local.buildspecs[p.buildspec]
      }, merge([for id, config in local.environments : config if id == k]...),
    [for id, config in local.build_outputs : config if id == k]...)
  }
}

moved {
  from = module.codebuild
  to   = module.codebuild["buildspec"]
}
moved {
  from = module.codebuild["module01.complete"]
  to   = module.codebuild["values"]
}

module "codebuild" {
  source               = "../modules/codebuild"
  for_each             = local.projects
  project              = each.value
  artifact_bucket_arn  = module.artifact_store.arn
  artifact_bucket_name = module.artifact_store.name
}
