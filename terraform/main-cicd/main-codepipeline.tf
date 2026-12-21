locals {
  codepipelines = {
    for filename in fileset("${path.module}/codepipeline", "*.yaml") :
    trimsuffix(filename, ".yaml") => yamldecode(templatefile("${path.module}/codepipeline/${filename}", local.template_vars))
  }
}

moved {
  from = module.codepipeline
  to   = module.codepipeline["pipeline"]
}

module "artifact_store" {
  count       = var.repository != null || anytrue([for p in local.projects : try(p.artifacts.type == "S3" && p.artifacts.location == null, false)]) ? 1 : 0
  source      = "../modules/artifact-store"
  bucket_name = var.artifact_bucket_name
}

module "codepipeline" {
  for_each             = var.repository == null ? {} : local.codepipelines
  detect_changes       = each.value.source.detect_changes
  execution_mode       = each.value.execution_mode
  source               = "../modules/terraform-aws-global-codepipeline"
  name                 = each.value.project_name
  artifact_bucket_name = module.artifact_store[0].name
  artifact_bucket_arn  = module.artifact_store[0].arn
  connection_arn       = try(each.value.source.connection_arn, var.repository.connection_arn)
  repository_id        = try(each.value.source.name, var.repository.name)
  branch_name          = try(each.value.source.branch, var.repository.branch)
  build_project_name   = module.codebuild[each.value.build].name
  build_project_arn    = module.codebuild[each.value.build].arn
  deploy_app_name      = module.codedeploy[each.value.deploy].app_name
  deploy_group_name    = module.codedeploy[each.value.deploy].group_name
  deploy_app_arn       = module.codedeploy[each.value.deploy].app_arn
  deploy_group_arn     = module.codedeploy[each.value.deploy].group_arn
}
