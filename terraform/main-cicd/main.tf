################
# Code Build
################
moved {
  from = module.codebuild
  to   = module.codebuild["buildspec"]
}
moved {
  from = module.codebuild["module01.complete"]
  to   = module.codebuild["values"]
}

moved {
  from = module.codebuild["buildspec"]
  to   = module.codebuild["ec2-package"]
}

module "codebuild" {
  source   = "../modules/terraform-aws-global-codebuild"
  for_each = local.projects
  project  = each.value
  push_repository = contains(keys(aws_ecr_repository.build), each.key) ? {
    arn = aws_ecr_repository.build[each.key].arn
    url = aws_ecr_repository.build[each.key].repository_url
  } : null
  artifact_bucket_arn  = try(module.artifact_store[0].arn, null)
  artifact_bucket_name = try(module.artifact_store[0].name, null)
}

################
# ECR
################
# 프로젝트를 잠시 비활성화해도 이미지 저장소는 유지한다.
resource "aws_ecr_repository" "build" {
  for_each = { for key, spec in local.build_files : key => spec if try(spec.ecr.create, false) }

  name                 = each.value.build_name
  image_tag_mutability = try(each.value.ecr.image_tag_mutability, "IMMUTABLE")
  force_delete         = false
  tags                 = { for tag in try(each.value.tags, []) : tag.key => tag.value }

  image_scanning_configuration {
    scan_on_push = try(each.value.ecr.scan_on_push, true)
  }
}

################
# Code Deploy
################
module "eks_release" {
  count          = 1
  pipeline_names = [for p in local.codepipelines : p.project_name]
  source         = "../modules/terraform-aws-global-codedeploy/eks"
  config         = local.release
  region         = var.region
  bucket_arn     = try(module.artifact_store[0].arn, null)
}

# 실행기의 일반 편집 권한은 EKS Access Policy에서 서비스 네임스페이스로 제한한다.
resource "kubernetes_cluster_role_v1" "namespace_creator" {
  count = local.release.enabled ? 1 : 0
  metadata {
    name = local.release.namespace_group
  }
  rule {
    api_groups = [""]
    resources  = ["namespaces"]
    verbs      = ["create"]
  }
  lifecycle {
    precondition {
      condition = length(local.service_namespaces) > 0 && alltrue([
        for name in local.service_namespaces :
        can(regex("^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$", name)) && name != "default" && !startswith(name, "kube-")
      ])
      error_message = "서비스 전용 네임스페이스 이름을 확인하세요. default와 kube- 접두사는 사용할 수 없습니다."
    }
  }
}

resource "kubernetes_cluster_role_binding_v1" "namespace_creator" {
  count = local.release.enabled ? 1 : 0
  metadata {
    name = local.release.namespace_group
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.namespace_creator[0].metadata[0].name
  }
  subject {
    kind      = "Group"
    name      = local.release.namespace_group
    api_group = "rbac.authorization.k8s.io"
  }
}

################
# Code Pipeline
################
moved {
  from = module.codepipeline
  to   = module.codepipeline["pipeline"]
}

module "artifact_store" {
  count       = length(local.codepipelines) > 0 || local.release.enabled || var.repository != null || anytrue([for p in local.projects : try(p.artifacts.type == "S3" && p.artifacts.location == null, false)]) ? 1 : 0
  source      = "../modules/artifact-store"
  bucket_name = var.artifact_bucket_name
}

module "codepipeline" {
  for_each             = local.codepipelines
  detect_changes       = false
  execution_mode       = each.value.execution_mode
  source               = "../modules/terraform-aws-global-codepipeline"
  name                 = each.value.project_name
  artifact_bucket_name = module.artifact_store[0].name
  artifact_bucket_arn  = module.artifact_store[0].arn
  connection_arn       = local.pipeline_sources[each.key].connection
  repository_id        = local.pipeline_sources[each.key].repository
  branch_name          = local.pipeline_sources[each.key].branch
  build_project_name   = module.package[each.key].name
  build_project_arn    = module.package[each.key].arn
  deploy_enabled       = local.release.enabled
  deploy_app_name      = module.eks_release[0].application
  deploy_group_name    = module.eks_release[0].group
  deploy_app_arn       = module.eks_release[0].app_arn
  deploy_group_arn     = module.eks_release[0].group_arn
}

# 서비스 프로젝트가 이미 존재하더라도 최초 전체 적용에서 한 번 실행한다.
# 설정 수정이나 파이프라인 재구성 시 과거 릴리스를 다시 배포하지 않는다.
resource "terraform_data" "initial_release" {
  for_each = { for k, p in local.codepipelines : k => p if try(p.initial_release.enabled, false) }

  depends_on = [kubernetes_cluster_role_binding_v1.namespace_creator, module.release_trigger, module.eks_release, module.artifact_store, module.codebuild]

  lifecycle {
    precondition {
      condition = can(regex(local.release_tag_pattern, "refs/tags/${each.value.initial_release.version}")) && can(
        regex("^[0-9a-f]{40}$", each.value.initial_release.commit)
      )
      error_message = "initial_release에는 정식 Git 태그와 해당 커밋의 전체 SHA가 필요합니다."
    }
  }

  provisioner "local-exec" {
    environment = {
      PIPELINE_NAME    = module.codepipeline[each.key].name
      PIPELINE_ACCOUNT = split(":", module.codepipeline[each.key].arn)[4]
      PIPELINE_REGION  = var.region
      RELEASE_VERSION  = each.value.initial_release.version
      RELEASE_COMMIT   = each.value.initial_release.commit
    }
    command = file("${path.module}/codepipeline/start-release.sh")
  }
}

################
# Packages
################
# 일반 브랜치 빌드와 별개로 정식 Git 태그마다 파이프라인을 한 번 시작한다.
module "release_trigger" {
  for_each             = local.codepipelines
  source               = "../modules/terraform-aws-global-codebuild"
  artifact_bucket_name = null
  artifact_bucket_arn  = null
  pipeline_start_arn   = module.codepipeline[each.key].arn
  project = {
    build_name = "${each.value.project_name}-trigger"
    sources = { source1 = {
      source_provider = "GITHUB"
      repository      = "https://github.com/${local.pipeline_sources[each.key].repository}.git"
      credentials     = { type = "CODECONNECTIONS", resource = local.pipeline_sources[each.key].connection }
      git_clone_depth = 1
    } }
    webhook = {
      enabled       = true
      filter_groups = [{ events = ["PUSH"], filters = [{ type = "HEAD_REF", pattern = local.release_tag_pattern }] }]
    }
    ec2                   = { image = each.value.package.image, compute_type = each.value.package.compute_type }
    environment_variables = [{ name = "PIPELINE_NAME", value = module.codepipeline[each.key].name }]
    buildspec             = file("${path.module}/codebuild/buildspec/release-trigger.yaml")
  }
}

module "package" {
  for_each             = local.codepipelines
  source               = "../modules/terraform-aws-global-codebuild"
  artifact_bucket_name = module.artifact_store[0].name
  artifact_bucket_arn  = module.artifact_store[0].arn
  release_permissions = {
    projects     = [for k, spec in local.release_projects : module.codebuild[k].arn]
    repositories = [for k, spec in local.release_projects : aws_ecr_repository.build[k].arn]
  }
  project = {
    build_name    = each.value.package.name
    build_timeout = 120
    sources       = { source1 = { source_provider = "CODEPIPELINE" } }
    artifacts     = { type = "CODEPIPELINE" }
    ec2           = { image = each.value.package.image, compute_type = each.value.package.compute_type }
    buildspec = yamlencode({
      version = "0.2"
      phases = {
        build = {
          commands = [
            "set -eu",
            "mkdir bundle",
            "echo '${base64encode(local.release_target)}' | base64 -d > bundle/target.txt",
            "echo '${base64encode(jsonencode(local.release_projects))}' | base64 -d > /tmp/projects.json",
            "echo '${filebase64("${path.module}/codepipeline/package.py")}' | base64 -d > /tmp/package.py",
            "python3 -m pip install --quiet PyYAML==6.0.2",
            "python3 -I /tmp/package.py"
          ]
        }
      }
      artifacts = { base-directory = "bundle", files = ["**/*"] }
    })
  }
}

################
# Workloads
################
resource "aws_iam_role" "workload" {
  for_each = local.workload_permissions
  name     = "${var.project}-${var.env}-${var.region_name}-${each.key}-pod"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = {
          "aws:RequestTag/eks-cluster-name"           = local.release.eks.cluster
          "aws:RequestTag/kubernetes-namespace"       = one(local.service_namespaces)
          "aws:RequestTag/kubernetes-service-account" = each.key
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "workload" {
  for_each = local.workload_permissions
  role     = aws_iam_role.workload[each.key].id
  name     = each.key
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = each.value.action, Resource = each.value.resources }]
  })
  lifecycle {
    precondition {
      condition     = length(each.value.resources) > 0
      error_message = "workloads.${each.key}.resources에 접근할 AWS 리소스 ARN을 지정하세요."
    }
  }
}

resource "aws_eks_pod_identity_association" "workload" {
  for_each        = local.workload_permissions
  cluster_name    = local.release.eks.cluster
  namespace       = one(local.service_namespaces)
  service_account = each.key
  role_arn        = aws_iam_role.workload[each.key].arn
  depends_on      = [aws_iam_role_policy.workload]
}