output "pipeline_name" {
  value = module.codepipeline.name
}
output "artifact_bucket_name" {
  value = module.artifact_store.name
}
output "codebuild_project_name" {
  value = module.codebuild.name
}
output "codedeploy_application_name" {
  value = module.codedeploy.app_name
}
output "repository_url" {
  value = coalesce(var.repository.url, "https://github.com/${var.repository.name}.git")
}
