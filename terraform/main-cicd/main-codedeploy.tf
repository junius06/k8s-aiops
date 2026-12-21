locals {
  codedeploys = {
    for filename in fileset("${path.module}/codedeploy", "*.yaml") :
    trimsuffix(filename, ".yaml") => yamldecode(templatefile("${path.module}/codedeploy/${filename}", local.template_vars))
  }
}

moved {
  from = module.codedeploy
  to   = module.codedeploy["deployspec"]
}

module "codedeploy" {
  for_each          = var.repository == null ? {} : local.codedeploys
  deployment_config = each.value.deployment_config
  rollback          = each.value.rollback
  source            = "../modules/terraform-aws-global-codedeploy"
  name              = each.value.project_name
  tag_key           = try(each.value.tag_key, var.deployment_tag_key)
  tag_value         = coalesce(try(each.value.tag_value, null), var.deployment_tag_value, each.value.project_name)
}
