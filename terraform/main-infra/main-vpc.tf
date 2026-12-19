locals {
  vpc_files = fileset("${path.module}/vpc", "*.yaml")

  vpcs_by_file = {
    for file in local.vpc_files :
    trimsuffix(file, ".yaml") => yamldecode(templatefile("${path.module}/vpc/${file}", {
      env         = var.env
      project     = var.project
      region_code = var.region_code
    }))
  }

  vpcs = { for _, v in local.vpcs_by_file : v.vpc_name => v }
}

module "vpc" {
  source = "../modules/terraform-aws-global-vpc"

  for_each = local.vpcs

  region               = var.aws_region
  vpc_name             = each.key
  vpc_cidr             = each.value.vpc_cidr
  enable_dns_support   = try(each.value.enable_dns_support, null) != null ? each.value.enable_dns_support : true
  enable_dns_hostnames = try(each.value.enable_dns_hostnames, null) != null ? each.value.enable_dns_hostnames : true

  public_nat_gateway_subnets = try(each.value.public_nat_gateway_subnets, null) != null ? each.value.public_nat_gateway_subnets : []

  public_subnet  = try(each.value.public_subnet, null) != null ? each.value.public_subnet : []
  private_subnet = try(each.value.private_subnet, null) != null ? each.value.private_subnet : []

  vpc_flow_log_s3_name = try(each.value.vpc_flow_log_s3_name, null) != null ? each.value.vpc_flow_log_s3_name : ""
}
