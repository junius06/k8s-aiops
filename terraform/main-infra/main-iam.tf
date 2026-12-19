locals {
  iam_role_files = fileset("${path.module}/iam/role", "*.yaml")

  iam_roles_list = [
    for file in local.iam_role_files : yamldecode(templatefile("${path.module}/iam/role/${file}", {
      env         = var.env
      project     = var.project
      region_code = var.region_code
      aws_region  = var.aws_region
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
