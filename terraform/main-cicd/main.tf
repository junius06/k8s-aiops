data "aws_iam_role" "cicd" {
  for_each = toset(["codebuild", "codedeploy", "codepipeline"])
  name     = "${var.env}-${var.project}-${var.region_name}-role-${each.key}"
}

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
  artifact_bucket_arn  = local.artifact_store.arn
  artifact_bucket_name = local.artifact_store.name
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
  role           = data.aws_iam_role.cicd["codedeploy"]
  region         = var.region
  bucket_arn     = local.artifact_store.arn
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

locals {
  artifact_store = {
    name = var.reuse_artifact_bucket ? var.artifact_bucket_name : try(module.artifact_store[0].name, null)
    arn  = var.reuse_artifact_bucket ? "arn:aws:s3:::${var.artifact_bucket_name}" : try(module.artifact_store[0].arn, null)
  }
}

module "artifact_store" {
  count       = var.reuse_artifact_bucket ? 0 : length(local.codepipelines) > 0 || local.release.enabled || var.repository != null || anytrue([for p in local.projects : try(p.artifacts.type == "S3" && p.artifacts.location == null, false)]) ? 1 : 0
  source      = "../modules/artifact-store"
  bucket_name = var.artifact_bucket_name
}

module "codepipeline" {
  for_each             = local.codepipelines
  detect_changes       = false
  role_arn             = data.aws_iam_role.cicd["codepipeline"].arn
  execution_mode       = each.value.execution_mode
  source               = "../modules/terraform-aws-global-codepipeline"
  name                 = each.value.project_name
  artifact_bucket_name = local.artifact_store.name
  connection_arn       = local.pipeline_sources[each.key].connection
  repository_id        = local.pipeline_sources[each.key].repository
  branch_name          = local.pipeline_sources[each.key].branch
  build_project_name   = module.package[each.key].name
  deploy_enabled       = local.release.enabled
  deploy_app_name      = module.eks_release[0].application
  deploy_group_name    = module.eks_release[0].group
}

# 로컬에서 명시적으로 요청할 때만 고정된 릴리스를 시작한다. Actions는 별도로 실행한다.
resource "terraform_data" "initial_release" {
  for_each = { for k, p in local.codepipelines : k => p if var.start_initial_release && try(p.initial_release.enabled, false) }

  depends_on = [kubernetes_cluster_role_binding_v1.namespace_creator, kubernetes_role_binding_v1.frontend_binding, module.release_trigger, module.eks_release, module.artifact_store, module.codebuild]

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
    interpreter = [startswith(abspath(path.root), "/") ? "python3" : "python", "-I"]
    command     = "${path.module}/codepipeline/start_release.py"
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
    service_role = data.aws_iam_role.cicd["codebuild"].arn
    build_name   = "${each.value.project_name}-trigger"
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
  artifact_bucket_name = local.artifact_store.name
  artifact_bucket_arn  = local.artifact_store.arn
  release_permissions = {
    projects     = [for k, spec in local.release_projects : module.codebuild[k].arn]
    repositories = [for k, spec in local.release_projects : aws_ecr_repository.build[k].arn]
  }
  project = {
    service_role  = data.aws_iam_role.cicd["codebuild"].arn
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
            "echo '${filebase64(local.frontend_template)}' | base64 -d > /tmp/frontend-ingress.yaml",
            "echo '${base64encode(jsonencode(local.frontend_settings))}' | base64 -d > /tmp/frontend.json",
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
data "aws_iam_role" "workload" {
  for_each = local.workload_permissions
  name     = "${var.project}-${var.env}-${var.region_name}-${each.key}-pod"
}

resource "aws_iam_role_policy" "workload" {
  for_each = local.workload_permissions
  role     = data.aws_iam_role.workload[each.key].id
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
  role_arn        = data.aws_iam_role.workload[each.key].arn
  depends_on      = [aws_iam_role_policy.workload]
}
