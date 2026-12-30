################
# EC2
################
# locals {
#   ec2_files = fileset("${path.module}/ec2", "*.yaml")

#   ec2_list = [
#     for file in local.ec2_files : yamldecode(templatefile("${path.module}/ec2/${file}", {
#       env         = var.env
#       project     = var.project
#       region_name = var.region_name
#       region      = var.region
#       account_id  = var.account_id
#     }))
#   ]

#   ec2_instances = { for e in local.ec2_list : e.ec2_name => e }
# }

# module "ec2" {
#   source = "../modules/terraform-aws-global-ec2"

#   for_each = local.ec2_instances

#   ec2_list = { (each.key) = each.value }

#   ec2_root_eni_info = {
#     ec2_name                       = each.key
#     ec2_root_eni_subnet            = try(module.vpc[each.value.ec2_vpc].pri_sbn[each.value.ec2_root_eni.ec2_root_eni_subnet].id, module.vpc[each.value.ec2_vpc].pub_sbn[each.value.ec2_root_eni.ec2_root_eni_subnet].id, null)
#     ec2_root_eni_attach_eip        = each.value.ec2_root_eni.ec2_root_eni_attach_eip
#     ec2_root_eni_ip                = each.value.ec2_root_eni.ec2_root_eni_ip
#     ec2_root_eni_sg                = [for sg_name in each.value.ec2_root_eni.ec2_root_eni_sg : module.sg[each.value.ec2_vpc].sg[sg_name].id]
#     ec2_root_eni_source_dest_check = each.value.ec2_root_eni.ec2_root_eni_source_dest_check
#   }

#   ec2_sub_eni_info = {
#     for k, v in each.value.ec2_sub_eni : k => {
#       ec2_name                      = each.key
#       ec2_sub_eni_subnet            = try(module.vpc[each.value.ec2_vpc].pri_sbn[v.ec2_sub_eni_subnet].id, module.vpc[each.value.ec2_vpc].pub_sbn[v.ec2_sub_eni_subnet].id, null)
#       ec2_sub_eni_ip                = v.ec2_sub_eni_ip
#       ec2_sub_eni_sg                = [for sg_name in v.ec2_sub_eni_sg : module.sg[each.value.ec2_vpc].sg[sg_name].id]
#       ec2_sub_eni_source_dest_check = v.ec2_sub_eni_source_dest_check
#     } if length(each.value.ec2_sub_eni) > 0
#   }

#   ec2_user_data = try(each.value.ec2_user_data_file, "") != "" ? templatefile("${path.module}/ec2/user_data/${each.value.ec2_user_data_file}", {
#     env         = var.env
#     project     = var.project
#     region_name = var.region_name
#     region      = var.region
#     account_id  = var.account_id
#     ec2_name    = each.key
#   }) : null

#   depends_on = [module.iam_role]
# }

################
# EKS
################
locals {
  eks_files = fileset("${path.module}/eks", "*.yaml")

  eks_clusters_list = [
    for file in local.eks_files : yamldecode(templatefile("${path.module}/eks/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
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

################
# IAM
################
locals {
  iam_role_files = fileset("${path.module}/iam/role", "*.yaml")

  iam_roles_list = [
    for file in local.iam_role_files : yamldecode(templatefile("${path.module}/iam/role/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
      region      = var.region
      account_id  = var.account_id
    }))
  ]

  iam_roles = { for r in local.iam_roles_list : r.iam_role_name => r }
}

module "iam_role" {
  source = "../modules/terraform-aws-global-iam"

  for_each = local.iam_roles

  iam_info = { (each.key) = each.value }
}

################
# Route
################
locals {
  route_files = fileset("${path.module}/route", "*.csv")

  routes = {
    for file in local.route_files :
    local.vpcs_by_file[trimsuffix(file, ".csv")].vpc_name => {
      route_rules = csvdecode(templatefile("${path.module}/route/${file}", {
        env         = var.env
        project     = var.project
        region_name = var.region_name
      }))
    }
  }
}

module "route" {
  source = "../modules/terraform-aws-global-route"

  for_each = local.routes

  # 라우팅 테이블 룰 (CSV 추출)
  route_rules = each.value.route_rules

  # Private 라우팅 테이블 정보
  pri_route_table_info = module.vpc[each.key].pri_rtb

  # 생성된 NAT 정보
  target_nat_exist = try(module.vpc[each.key].target_nat_exist, [])
  target_nat_info  = try(module.vpc[each.key].target_nat_info, null)

  # 미사용 대상 기본값 (TGW Attachment / GWLB Endpoint)
  target_tgwa_exist    = []
  target_tgwa_info     = null
  target_gwlb_ep_exist = []
  target_gwlb_ep_info  = null
}

################
# SG
################
locals {
  sg_files = fileset("${path.module}/sg", "*.csv")

  security_groups = {
    for file in local.sg_files :
    local.vpcs_by_file[trimsuffix(file, ".csv")].vpc_name => {
      sg_rules = csvdecode(templatefile("${path.module}/sg/${file}", {
        frontend_rule_id = var.frontend_https ? 302 : 300
        frontend_port    = var.frontend_https ? 443 : 80
        env              = var.env
        project          = var.project
        region_name      = var.region_name
      }))
    }
  }
}

module "sg" {
  source = "../modules/terraform-aws-global-sg"

  for_each = local.security_groups

  sg_rules = each.value.sg_rules
  vpc_id   = module.vpc[each.key].vpc_id
}

################
# VPC
################
locals {
  vpc_files = fileset("${path.module}/vpc", "*.yaml")

  vpcs_by_file = {
    for file in local.vpc_files :
    trimsuffix(file, ".yaml") => yamldecode(templatefile("${path.module}/vpc/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
    }))
  }

  vpcs = { for _, v in local.vpcs_by_file : v.vpc_name => v }
}

module "vpc" {
  source = "../modules/terraform-aws-global-vpc"

  for_each = local.vpcs

  region               = var.region
  vpc_name             = each.key
  vpc_cidr             = each.value.vpc_cidr
  enable_dns_support   = try(each.value.enable_dns_support, null) != null ? each.value.enable_dns_support : true
  enable_dns_hostnames = try(each.value.enable_dns_hostnames, null) != null ? each.value.enable_dns_hostnames : true

  public_nat_gateway_subnets = try(each.value.public_nat_gateway_subnets, null) != null ? each.value.public_nat_gateway_subnets : []

  public_subnet  = try(each.value.public_subnet, null) != null ? each.value.public_subnet : []
  private_subnet = try(each.value.private_subnet, null) != null ? each.value.private_subnet : []

  vpc_flow_log_s3_name = try(each.value.vpc_flow_log_s3_name, null) != null ? each.value.vpc_flow_log_s3_name : ""
}

################
# CW Log Group
################
locals {
  cw_log_group_files = fileset("${path.module}/cw_log_group", "*.yaml")

  cw_log_groups_list = [
    for file in local.cw_log_group_files : yamldecode(templatefile("${path.module}/cw_log_group/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
      region      = var.region
      account_id  = var.account_id
    }))
  ]

  cw_log_groups = { for lg in local.cw_log_groups_list : lg.cw_log_group_name => lg }
}

module "cw_log_group" {
  source = "../modules/terraform-aws-global-cw-log-group"

  for_each = local.cw_log_groups

  cw_log_group_info = { (each.key) = each.value }

  depends_on = [module.iam_role]
}

################
# EventBridge
################
locals {
  eventbridge_files = fileset("${path.module}/eventbridge", "*.yaml")

  eventbridges_list = [
    for file in local.eventbridge_files : yamldecode(templatefile("${path.module}/eventbridge/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
      region      = var.region
      account_id  = var.account_id
    }))
  ]

  eventbridges = { for eb in local.eventbridges_list : eb.eventbridge_rule_name => eb }
}

module "eventbridge" {
  source = "../modules/terraform-aws-global-eventbridge"

  for_each = local.eventbridges

  eventbridge_info = { (each.key) = each.value }

  depends_on = [module.cw_log_group, module.iam_role]
}

################
# CW Alarm
################
locals {
  cw_alarm_files = fileset("${path.module}/cw_alarm", "*.yaml")

  cw_alarms_list = [
    for file in local.cw_alarm_files : yamldecode(templatefile("${path.module}/cw_alarm/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
      region      = var.region
      account_id  = var.account_id
    }))
  ]

  cw_alarms = { for a in local.cw_alarms_list : a.cw_alarm_name => a }
}

module "cw_alarm" {
  source = "../modules/terraform-aws-global-cw-alarm"

  for_each = local.cw_alarms

  cw_alarm_info = { (each.key) = each.value }

  depends_on = [module.cw_log_group, module.eventbridge, module.sns]
}

################
# SNS
################
locals {
  sns_files = fileset("${path.module}/sns", "*.yaml")

  snss_list = [
    for file in local.sns_files : yamldecode(templatefile("${path.module}/sns/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
      region      = var.region
      account_id  = var.account_id
    }))
  ]

  snss = { for s in local.snss_list : s.sns_name => s }
}

module "sns" {
  source = "../modules/terraform-aws-global-sns"

  for_each = local.snss

  sns_info = { (each.key) = each.value }
}

################
# Lambda
################
locals {
  lambda_files = fileset("${path.module}/lambda", "*.yaml")

  lambdas_list = [
    for file in local.lambda_files : yamldecode(templatefile("${path.module}/lambda/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
      region      = var.region
      account_id  = var.account_id
    }))
  ]

  lambdas = { for l in local.lambdas_list : l.lambda_function_name => l }
}

module "lambda" {
  source = "../modules/terraform-aws-global-lambda"

  for_each = local.lambdas

  lambda_info = { (each.key) = each.value }
  sensitive_env_vars = var.slack_webhook_url != "" && contains(keys(each.value.lambda_function_env_var), "SLACK_WEBHOOK_URL") ? {
    SLACK_WEBHOOK_URL = var.slack_webhook_url
  } : {}

  depends_on = [module.iam_role, module.cw_log_group, module.sns]
}
