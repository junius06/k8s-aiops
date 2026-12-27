locals {
  cluster_name = (
    var.cluster_name != null && var.cluster_name != ""
    ? var.cluster_name
    : "${var.env}-${var.project}-${var.region_name}-eks-svc-cluster-01"
  )

  template_vars = {
    env          = var.env
    project      = var.project
    region       = var.region
    region_name  = var.region_name
    account_id   = var.account_id
    cluster_name = local.cluster_name
  }

  helm_files = fileset("${path.module}/helm", "*.yaml")

  helm_releases = {
    for file in local.helm_files :
    trimsuffix(file, ".yaml") => yamldecode(templatefile("${path.module}/helm/${file}", local.template_vars))
  }

  # Tier별 필터링 (tier 미지정 시 기본값 4-apps)
  tier1_core        = { for k, v in local.helm_releases : k => v if try(v.tier, "4-apps") == "1-core" }
  tier2_nodes       = { for k, v in local.helm_releases : k => v if try(v.tier, "4-apps") == "2-nodes" }
  tier3_controllers = { for k, v in local.helm_releases : k => v if try(v.tier, "4-apps") == "3-controllers" }
  tier4_apps        = { for k, v in local.helm_releases : k => v if try(v.tier, "4-apps") == "4-apps" }
}

# ==============================================================================
# Tier 1: Core (Karpenter)
# ==============================================================================
module "helm_tier1_core" {
  source   = "../modules/terraform-aws-global-helm"
  for_each = local.tier1_core

  release_name     = each.key
  namespace        = each.value.helm_namespace
  create_namespace = try(each.value.helm_create_namespace, true)

  repository    = try(each.value.helm_local_chart_path, "") != "" ? null : try(each.value.helm_repository, null)
  chart         = try(each.value.helm_local_chart_path, "") != "" ? abspath("${path.module}/helm/chart/${each.value.helm_local_chart_path}") : each.value.helm_chart
  chart_version = try(each.value.helm_local_chart_path, "") != "" ? null : try(each.value.helm_chart_version, null)

  values = concat(
    try(each.value.helm_values_file, "") != "" ? [templatefile("${path.module}/helm/values/${each.value.helm_values_file}", local.template_vars)] : [],
    try(each.value.helm_values, null) != null ? [yamlencode(each.value.helm_values)] : []
  )

  atomic          = try(each.value.helm_atomic, true)
  wait            = try(each.value.helm_wait, true)
  cleanup_on_fail = try(each.value.helm_cleanup_on_fail, true)
  timeout         = try(each.value.helm_timeout, 300)
}

# 생성 시 CRD 등록 안정화(15초), 삭제 시 Karpenter의 EC2 종료 완료 유예(60초)
resource "time_sleep" "wait_tier1_core" {
  depends_on = [module.helm_tier1_core]

  create_duration  = "15s"
  destroy_duration = "60s"
}

# ==============================================================================
# Tier 2: Node Provisioning (Karpenter NodePool & EC2NodeClass)
# ==============================================================================
module "helm_tier2_nodes" {
  source     = "../modules/terraform-aws-global-helm"
  for_each   = local.tier2_nodes
  depends_on = [time_sleep.wait_tier1_core]

  release_name     = each.key
  namespace        = each.value.helm_namespace
  create_namespace = try(each.value.helm_create_namespace, true)

  repository    = try(each.value.helm_local_chart_path, "") != "" ? null : try(each.value.helm_repository, null)
  chart         = try(each.value.helm_local_chart_path, "") != "" ? abspath("${path.module}/helm/chart/${each.value.helm_local_chart_path}") : each.value.helm_chart
  chart_version = try(each.value.helm_local_chart_path, "") != "" ? null : try(each.value.helm_chart_version, null)

  values = concat(
    try(each.value.helm_values_file, "") != "" ? [templatefile("${path.module}/helm/values/${each.value.helm_values_file}", local.template_vars)] : [],
    try(each.value.helm_values, null) != null ? [yamlencode(each.value.helm_values)] : []
  )

  atomic          = try(each.value.helm_atomic, true)
  wait            = try(each.value.helm_wait, true)
  cleanup_on_fail = try(each.value.helm_cleanup_on_fail, true)
  timeout         = try(each.value.helm_timeout, 300)
}

# ==============================================================================
# Tier 3: Cluster Controllers (AWS Load Balancer Controller 등)
# ==============================================================================
module "helm_tier3_controllers" {
  source     = "../modules/terraform-aws-global-helm"
  for_each   = local.tier3_controllers
  depends_on = [module.helm_tier2_nodes]

  release_name     = each.key
  namespace        = each.value.helm_namespace
  create_namespace = try(each.value.helm_create_namespace, true)

  repository    = try(each.value.helm_local_chart_path, "") != "" ? null : try(each.value.helm_repository, null)
  chart         = try(each.value.helm_local_chart_path, "") != "" ? abspath("${path.module}/helm/chart/${each.value.helm_local_chart_path}") : each.value.helm_chart
  chart_version = try(each.value.helm_local_chart_path, "") != "" ? null : try(each.value.helm_chart_version, null)

  values = concat(
    try(each.value.helm_values_file, "") != "" ? [templatefile("${path.module}/helm/values/${each.value.helm_values_file}", local.template_vars)] : [],
    try(each.value.helm_values, null) != null ? [yamlencode(each.value.helm_values)] : []
  )

  atomic          = try(each.value.helm_atomic, true)
  wait            = try(each.value.helm_wait, true)
  cleanup_on_fail = try(each.value.helm_cleanup_on_fail, true)
  timeout         = try(each.value.helm_timeout, 600) # Karpenter 첫 노드 기동 시간 고려
}

# ==============================================================================
# Tier 4: Workloads & Apps (Argo CD, Simple Nginx 등)
# ==============================================================================
module "helm_tier4_apps" {
  source     = "../modules/terraform-aws-global-helm"
  for_each   = local.tier4_apps
  depends_on = [module.helm_tier3_controllers, kubernetes_namespace_v1.application]

  release_name     = each.key
  namespace        = each.value.helm_namespace
  create_namespace = try(each.value.helm_create_namespace, true)

  repository    = try(each.value.helm_local_chart_path, "") != "" ? null : try(each.value.helm_repository, null)
  chart         = try(each.value.helm_local_chart_path, "") != "" ? abspath("${path.module}/helm/chart/${each.value.helm_local_chart_path}") : each.value.helm_chart
  chart_version = try(each.value.helm_local_chart_path, "") != "" ? null : try(each.value.helm_chart_version, null)

  values = concat(
    try(each.value.helm_values_file, "") != "" ? [templatefile("${path.module}/helm/values/${each.value.helm_values_file}", local.template_vars)] : [],
    try(each.value.helm_values, null) != null ? [yamlencode(each.value.helm_values)] : []
  )

  atomic          = try(each.value.helm_atomic, true)
  wait            = try(each.value.helm_wait, true)
  cleanup_on_fail = try(each.value.helm_cleanup_on_fail, true)
  timeout         = try(each.value.helm_timeout, 600) # ALB 생성/삭제 시간 고려
}
