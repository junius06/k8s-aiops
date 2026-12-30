terraform {
  required_version = ">= 1.11.0"

  required_providers {
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.4.2"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.38"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  backend "s3" {
    bucket       = "k8s-aiops-terraform"
    key          = "main-cicd/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true
  }
}

# TFE 사용 시, assume_role 블록 추가 필요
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

# Helm --create-namespace에 필요한 클러스터 범위 RBAC만 관리한다.
data "aws_eks_cluster" "deployment" {
  count = local.release.enabled ? 1 : 0
  name  = local.release.eks.cluster
}

provider "kubernetes" {
  host                   = try(data.aws_eks_cluster.deployment[0].endpoint, null)
  cluster_ca_certificate = try(base64decode(data.aws_eks_cluster.deployment[0].certificate_authority[0].data), null)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--region", var.region, "--cluster-name", local.release.eks.cluster]
  }
}