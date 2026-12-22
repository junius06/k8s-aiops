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

# 서비스 프로젝트가 이미 존재하더라도 최초 전체 적용에서 한 번 실행한다.
# 설정 수정이나 파이프라인 재구성 시 과거 릴리스를 다시 배포하지 않는다.
resource "terraform_data" "initial_release" {
  for_each = { for k, p in local.codepipelines : k => p if try(p.initial_release.enabled, false) }

  depends_on = [kubernetes_cluster_role_binding_v1.namespace_creator, module.release_trigger, module.eks_release, module.artifact_store, module.codebuild]

  lifecycle {
    precondition {
      condition = can(regex(local.release_tag_pattern, "refs/tags/${each.value.initial_release.version}")) && can(
        regex("^[0-9a-f]{40}$", each.value.initial_release.commit)
      )
      error_message = "initial_release에는 정식 Git 태그와 해당 커밋의 전체 SHA가 필요합니다."
    }
  }

  provisioner "local-exec" {
    environment = {
      PIPELINE_NAME    = module.codepipeline[each.key].name
      PIPELINE_ACCOUNT = split(":", module.codepipeline[each.key].arn)[4]
      PIPELINE_REGION  = var.region
      RELEASE_VERSION  = each.value.initial_release.version
      RELEASE_COMMIT   = each.value.initial_release.commit
    }
    command = file("${path.module}/codepipeline/start-release.sh")
  }
}
