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
# SG
################
locals {
  sg_files = fileset("${path.module}/sg", "*.csv")

  security_groups = {
    for file in local.sg_files :
    local.vpcs_by_file[trimsuffix(file, ".csv")].vpc_name => {
      sg_rules = csvdecode(templatefile("${path.module}/sg/${file}", {
        env         = var.env
        project     = var.project
        region_name = var.region_name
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
# EC2
################
locals {
  ec2_files = fileset("${path.module}/ec2", "*.yaml")

  ec2_list = [
    for file in local.ec2_files : yamldecode(templatefile("${path.module}/ec2/${file}", {
      env         = var.env
      project     = var.project
      region_name = var.region_name
      region      = var.region
      account_id  = var.account_id
    }))
  ]

  ec2_instances = { for e in local.ec2_list : e.ec2_name => e }
}

module "ec2" {
  source = "../modules/terraform-aws-global-ec2"

  for_each = local.ec2_instances

  ec2_list = { (each.key) = each.value }

  ec2_root_eni_info = {
    ec2_name                       = each.key
    ec2_root_eni_subnet            = try(module.vpc[each.value.ec2_vpc].pri_sbn[each.value.ec2_root_eni.ec2_root_eni_subnet].id, module.vpc[each.value.ec2_vpc].pub_sbn[each.value.ec2_root_eni.ec2_root_eni_subnet].id, null)
    ec2_root_eni_attach_eip        = each.value.ec2_root_eni.ec2_root_eni_attach_eip
    ec2_root_eni_ip                = each.value.ec2_root_eni.ec2_root_eni_ip
    ec2_root_eni_sg                = [for sg_name in each.value.ec2_root_eni.ec2_root_eni_sg : module.sg[each.value.ec2_vpc].sg[sg_name].id]
    ec2_root_eni_source_dest_check = each.value.ec2_root_eni.ec2_root_eni_source_dest_check
  }

  ec2_sub_eni_info = {
    for k, v in each.value.ec2_sub_eni : k => {
      ec2_name                      = each.key
      ec2_sub_eni_subnet            = try(module.vpc[each.value.ec2_vpc].pri_sbn[v.ec2_sub_eni_subnet].id, module.vpc[each.value.ec2_vpc].pub_sbn[v.ec2_sub_eni_subnet].id, null)
      ec2_sub_eni_ip                = v.ec2_sub_eni_ip
      ec2_sub_eni_sg                = [for sg_name in v.ec2_sub_eni_sg : module.sg[each.value.ec2_vpc].sg[sg_name].id]
      ec2_sub_eni_source_dest_check = v.ec2_sub_eni_source_dest_check
    } if length(each.value.ec2_sub_eni) > 0
  }

  ec2_user_data = try(each.value.ec2_user_data_file, "") != "" ? templatefile("${path.module}/ec2/user_data/${each.value.ec2_user_data_file}", {
    env         = var.env
    project     = var.project
    region_name = var.region_name
    region      = var.region
    account_id  = var.account_id
    ec2_name    = each.key
  }) : null

  depends_on = [module.iam_role, module.vpc, module.sg]
}
