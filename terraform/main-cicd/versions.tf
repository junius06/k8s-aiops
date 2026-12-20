terraform {
  required_version = ">= 1.10.0"

  backend "s3" {
    bucket       = "k8s-aiops-terraform"
    key          = "main-cicd/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = var.tags
  }
}
