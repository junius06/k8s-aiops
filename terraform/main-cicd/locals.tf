locals {
  template_vars = {
    env         = var.env
    project     = var.project
    region_name = var.region_name
    region      = var.region
    account_id  = var.account_id
  }
}
