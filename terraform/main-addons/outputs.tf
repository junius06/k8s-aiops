output "cluster_name" {
  description = "애드온이 배포된 대상 EKS 클러스터 이름"
  value       = local.cluster_name
}

output "helm_releases" {
  description = "Tier별 배포된 Helm 릴리즈 상태 맵"
  value = {
    tier1_core        = { for k, v in module.helm_tier1_core : k => v.release }
    tier2_nodes       = { for k, v in module.helm_tier2_nodes : k => v.release }
    tier3_controllers = { for k, v in module.helm_tier3_controllers : k => v.release }
    tier4_apps        = { for k, v in module.helm_tier4_apps : k => v.release }
  }
}
