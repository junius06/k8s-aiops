resource "aws_codebuild_webhook" "this" {
  count           = local.hook.enabled ? 1 : 0
  project_name    = aws_codebuild_project.this.name
  build_type      = local.hook.build_type == "batch" ? "BUILD_BATCH" : "BUILD"
  manual_creation = local.hook.manual_creation
  lifecycle {
    precondition {
      condition     = contains(["GITHUB", "GITHUB_ENTERPRISE", "BITBUCKET", "GITLAB", "GITLAB_SELF_MANAGED"], local.primary.source_provider) && (local.p.project_type == "runner_project" || length(local.hook.filter_groups) > 0)
      error_message = "웹훅에는 지원되는 Git 소스와 이벤트 그룹이 필요합니다."
    }
    precondition {
      condition     = local.hook.approval_required == "DISABLED" || length(local.hook.approval_role) > 0
      error_message = "승인자 역할을 지정하세요."
    }
  }
  dynamic "pull_request_build_policy" {
    for_each = local.hook.approval_required == "DISABLED" ? [] : [1]
    content {
      requires_comment_approval = local.hook.approval_required
      approver_roles            = local.hook.approval_role
    }
  }
  dynamic "filter_group" {
    for_each = local.p.project_type == "runner_project" ? [{ events = ["WORKFLOW_JOB_QUEUED"], filters = [] }] : local.hook.filter_groups
    content {
      filter {
        type    = "EVENT"
        pattern = join(",", filter_group.value.events)
      }
      dynamic "filter" {
        for_each = filter_group.value.filters
        content {
          type                    = filter.value.type
          pattern                 = filter.value.pattern
          exclude_matched_pattern = filter.value.condition == "DO_NOT_START_BUILD"
        }
      }
    }
  }
}
