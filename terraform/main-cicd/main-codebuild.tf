locals {
  # 프로젝트와 공통 Buildspec을 별도로 읽는다. 셸의 ${...} 표현은 그대로 둔다.
  buildspecs = {
    for f in fileset("${path.module}/codebuild/buildspec", "*.yaml") :
    trimsuffix(f, ".yaml") => file("${path.module}/codebuild/buildspec/${f}")
  }
  build_files = {
    for f in fileset("${path.module}/codebuild", "*.yaml") :
    trimsuffix(f, ".yaml") => yamldecode(templatefile("${path.module}/codebuild/${f}", {
      PROJECT      = var.project_name
      ENV          = var.env
      project_name = var.project_name
      env          = var.env
      region       = var.region
    })) if f != "values.yaml"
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

moved {
  from = module.codebuild["buildspec"]
  to   = module.codebuild["ec2-package"]
}

module "codebuild" {
  source   = "../modules/terraform-aws-global-codebuild"
  for_each = local.projects
  project  = each.value
  push_repository = try(each.value.push_repository_key, null) == null ? null : {
    arn = aws_ecr_repository.build[each.value.push_repository_key].arn
    url = aws_ecr_repository.build[each.value.push_repository_key].repository_url
  }
  artifact_bucket_arn  = try(module.artifact_store[0].arn, null)
  artifact_bucket_name = try(module.artifact_store[0].name, null)
}

data "aws_codestarconnections_connection" "github" {
  for_each = toset(flatten([
    for p in local.codebuilds : [
      for s in p.sources : s.credentials.codeconnections.key
      if try(s.credentials.override && s.credentials.type == "CODECONNECTIONS" && !can(s.credentials.codeconnections.arn) && !can(s.credentials.resource), false)
    ]
  ]))
  name = each.key
}
