# TFE 사용 시, assume_role 블록 추가 필요
provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Environment = var.env
      Project     = var.project
      RegionName  = var.region_name
      ManagedBy   = "Terraform"
    }
  }
}
