data "aws_eks_clusters" "available" {
  count = local.release_config.enabled == "auto" ? 1 : 0
}

module "eks_release" {
  count          = 1
  pipeline_names = [for p in local.codepipelines : p.project_name]
  source         = "../modules/terraform-aws-global-codedeploy/eks"
  config         = local.release
  region         = var.region
  bucket_arn     = try(module.artifact_store[0].arn, null)
}
