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

# 실행기의 일반 편집 권한은 EKS Access Policy에서 서비스 네임스페이스로 제한한다.
resource "kubernetes_cluster_role_v1" "namespace_creator" {
  count = local.release.enabled ? 1 : 0
  metadata {
    name = local.release.namespace_group
  }
  rule {
    api_groups = [""]
    resources  = ["namespaces"]
    verbs      = ["create"]
  }
  lifecycle {
    precondition {
      condition = length(local.service_namespaces) > 0 && alltrue([
        for name in local.service_namespaces :
        can(regex("^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$", name)) && name != "default" && !startswith(name, "kube-")
      ])
      error_message = "서비스 전용 네임스페이스 이름을 확인하세요. default와 kube- 접두사는 사용할 수 없습니다."
    }
  }
}

resource "kubernetes_cluster_role_binding_v1" "namespace_creator" {
  count = local.release.enabled ? 1 : 0
  metadata {
    name = local.release.namespace_group
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.namespace_creator[0].metadata[0].name
  }
  subject {
    kind      = "Group"
    name      = local.release.namespace_group
    api_group = "rbac.authorization.k8s.io"
  }
}
