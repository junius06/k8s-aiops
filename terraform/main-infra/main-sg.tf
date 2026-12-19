locals {
  sg_files = fileset("${path.module}/sg", "*.csv")

  security_groups = {
    for file in local.sg_files :
    local.vpcs_by_file[trimsuffix(file, ".csv")].vpc_name => {
      sg_rules = csvdecode(templatefile("${path.module}/sg/${file}", {
        env         = var.env
        project     = var.project
        region_code = var.region_code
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
