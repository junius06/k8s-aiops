provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]

  default_tags {
    tags = {
      Environment = var.env
      Project     = var.project
      RegionName  = var.region_name
      ManagedBy   = "Terraform"
    }
  }
}
