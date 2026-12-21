moved {
  from = module.codepipeline
  to   = module.codepipeline["pipeline"]
}

module "artifact_store" {
  count       = length(local.codepipelines) > 0 || local.release.enabled || var.repository != null || anytrue([for p in local.projects : try(p.artifacts.type == "S3" && p.artifacts.location == null, false)]) ? 1 : 0
  source      = "../modules/artifact-store"
  bucket_name = var.artifact_bucket_name
}

module "codepipeline" {
  for_each             = local.codepipelines
  detect_changes       = false
  execution_mode       = each.value.execution_mode
  source               = "../modules/terraform-aws-global-codepipeline"
  name                 = each.value.project_name
  artifact_bucket_name = module.artifact_store[0].name
  artifact_bucket_arn  = module.artifact_store[0].arn
  connection_arn       = local.pipeline_sources[each.key].connection
  repository_id        = local.pipeline_sources[each.key].repository
  branch_name          = local.pipeline_sources[each.key].branch
  build_project_name   = module.package[each.key].name
  build_project_arn    = module.package[each.key].arn
  deploy_enabled       = local.release.enabled
  deploy_app_name      = module.eks_release[0].application
  deploy_group_name    = module.eks_release[0].group
  deploy_app_arn       = module.eks_release[0].app_arn
  deploy_group_arn     = module.eks_release[0].group_arn
}