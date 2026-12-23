output "pipeline_name" {
  value = { for key, item in module.codepipeline : key => item.name }
}
output "artifact_bucket_name" {
  value = try(module.artifact_store[0].name, null)
}
output "codebuild_project_name" {
  value = { for key, item in module.codebuild : key => item.name }
}
output "codedeploy_application_name" {
  value = { eks = module.eks_release[0].application }
}
output "repository_url" {
  value = var.repository == null ? null : coalesce(var.repository.url, "https://github.com/${var.repository.name}.git")
}

output "eks_deployment" {
  value = {
    cluster = local.release.eks.cluster
    enabled = local.release.enabled
  }
}

output "ecr_repository_urls" {
  value = { for key, repo in aws_ecr_repository.build : key => repo.repository_url }
}