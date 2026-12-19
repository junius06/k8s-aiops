locals {
  eks_files = fileset("${path.module}/eks", "*.yaml")

  eks_clusters_list = [
    for file in local.eks_files : yamldecode(templatefile("${path.module}/eks/${file}", {
      env         = var.env
      project     = var.project
      region_code = var.region_code
      account_id  = var.account_id
    }))
  ]

  eks_clusters = { for c in local.eks_clusters_list : c.eks_cluster_name => c }
}

module "eks" {
  source = "../modules/terraform-aws-global-eks"

  for_each = local.eks_clusters

  eks_cluster_info = { (each.key) = each.value }

  eks_cluster_subnet_id = [
    for sbn in each.value.eks_cluster_subnets :
    merge(
      module.vpc[each.value.eks_cluster_vpc].pub_sbn,
      module.vpc[each.value.eks_cluster_vpc].pri_sbn
    )[sbn].id
  ]

  eks_cluster_sg_id = [
    for sg_name in each.value.eks_cluster_security_group :
    module.sg[each.value.eks_cluster_vpc].sg[sg_name].id
  ]

  eks_node_group_subnet_id = [
    for ng in each.value.eks_node_group : [
      for sbn in ng.eks_node_group_subnets :
      merge(
        module.vpc[each.value.eks_cluster_vpc].pub_sbn,
        module.vpc[each.value.eks_cluster_vpc].pri_sbn
      )[sbn].id
    ]
  ]

  eks_launch_template_sg_id = [
    for lt in each.value.eks_launch_template : [
      for sg_name in lt.eks_launch_template_security_group :
      module.sg[each.value.eks_cluster_vpc].sg[sg_name].id
    ]
  ]

  depends_on = [module.iam_role]
}
