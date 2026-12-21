# TFE 사용 시, assume_role 블록 추가 필요
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      ENV        = var.env
      PROJECT    = var.project
      RegionCode = var.region_code
      ManagedBy  = "Terraform"
    }
  }
}
