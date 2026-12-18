module "artifact_store" {
  source      = "./modules/artifact-store"
  bucket_name = var.artifact_bucket_name
}

module "codebuild" {
  source              = "./modules/codebuild"
  name                = var.project_name
  artifact_bucket_arn = module.artifact_store.arn
}

module "codedeploy" {
  source    = "./modules/codedeploy"
  name      = var.project_name
  tag_key   = var.deployment_tag_key
  tag_value = var.deployment_tag_value
}

module "codepipeline" {
  source               = "./modules/codepipeline"
  name                 = var.project_name
  artifact_bucket_name = module.artifact_store.name
  artifact_bucket_arn  = module.artifact_store.arn
  connection_arn       = var.connection_arn
  repository_id        = var.repository_id
  branch_name          = var.branch_name
  build_project_name   = module.codebuild.name
  build_project_arn    = module.codebuild.arn
  deploy_app_name      = module.codedeploy.app_name
  deploy_group_name    = module.codedeploy.group_name
  deploy_app_arn       = module.codedeploy.app_arn
  deploy_group_arn     = module.codedeploy.group_arn
}
