mock_provider "kubernetes" {}
mock_provider "aws" {
  mock_data "aws_iam_role" { defaults = { arn = "arn:aws:iam::123456789012:role/mock-cicd" } }
  mock_data "aws_eks_clusters" { defaults = { names = [] } }
  mock_data "aws_eks_cluster" {
    defaults = {
      arn           = "arn:aws:eks:ap-northeast-2:123456789012:cluster/test"
      vpc_config    = [{ endpoint_private_access = true, vpc_id = "vpc-12345678", cluster_security_group_id = "sg-12345678" }]
      access_config = [{ authentication_mode = "API_AND_CONFIG_MAP" }]
    }
  }
  mock_data "aws_ssm_parameter" { defaults = { value = "ami-12345678" } }
  mock_data "aws_codestarconnections_connection" { defaults = { arn = "arn:aws:codeconnections:ap-northeast-2:123456789012:connection/12345678-1111-2222-3333-444444444444" } }
  mock_data "aws_iam_policy_document" { defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" } }
}
run "cicd" {
  command = plan
  assert {
    condition     = length(module.eks_release) == 1 && length(module.codepipeline) == 1 && length(module.release_trigger) == 1 && length(module.package) == 1 && length(module.codebuild) == 12
    error_message = "기본 CI/CD 프로젝트 수가 예상과 다릅니다."
  }
  assert {
    condition = local.codepipelines.pipeline.execution_mode == "QUEUED" && alltrue([
      for key, p in local.projects : p.webhook.enabled &&
      join(",", p.webhook.filter_groups[0].events) == "PUSH" &&
      length(p.webhook.filter_groups) == 1 &&
      alltrue([for filter in p.webhook.filter_groups[0].filters :
        filter.condition == "START_BUILD" && filter.pattern == lookup({
          HEAD_REF  = "^refs/heads/main$"
          FILE_PATH = "^src/${key}/.*"
      }, filter.type, "")]) && length(p.webhook.filter_groups[0].filters) == 2
    ])
    error_message = "서비스별 초기 빌드 또는 main 브랜치 경로 필터를 확인하세요."
  }
  assert {
    condition     = alltrue([for v in ["0.2.0", "0.10.1", "1.0.0"] : can(regex(local.release_tag_pattern, "refs/tags/${v}"))]) && alltrue([for v in ["0.0.9", "0.1.0", "v0.1.0", "0.1.0-rc.1", "01.1.0"] : !can(regex(local.release_tag_pattern, "refs/tags/${v}"))])
    error_message = "릴리스 버전 필터 오류"
  }
  assert {
    condition     = length(terraform_data.initial_release) == 1 && !output.eks_deployment.enabled
    error_message = "클러스터가 없으면 최초 릴리스를 패키징까지만 진행해야 합니다."
  }
}

run "with_eks" {
  command = plan
  variables {
    project     = "aiops"
    env         = "dev"
    region_name = "seoul"
  }
  override_data {
    target = data.aws_eks_clusters.available[0]
    values = { names = ["dev-aiops-seoul-eks-svc-cluster-01"] }
  }
  assert {
    condition     = local.frontend_alb == "dev-aiops-seoul-alb-ext-frontend" && aws_lb_target_group.frontend[0].name == "dev-aiops-seoul-tg-frontend"
    error_message = "Frontend names must match the deployment prefix."
  }
  assert {
    condition     = output.eks_deployment.enabled && length(terraform_data.initial_release) == 1
    error_message = "설정한 EKS가 있으면 배포 단계를 활성화해야 합니다."
  }
  assert {
    condition     = one(local.service_namespaces) == "application" && contains(local.release_services, "redis-cart") && length(kubernetes_cluster_role_binding_v1.namespace_creator) == 1
    error_message = "application 네임스페이스와 생성 권한을 확인하세요."
  }
}
