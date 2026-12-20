mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}
variables {
  project_name = "demo"
  env          = "test"
  region       = "ap-northeast-2"
  repository   = null
}
run "github" {
  command = plan
  assert {
    condition     = length(output.codebuild_project_name) == 1 && output.codebuild_project_name["values"] == "demo-test-backend-build"
    error_message = "프로젝트 수 또는 프로젝트 이름 치환 실패"
  }
}
run "pipeline" {
  command = plan
  variables {
    repository = {
      name           = "owner/repo"
      connection_arn = "arn:aws:codeconnections:ap-northeast-2:123456789012:connection/00000000-0000-0000-0000-000000000000"
    }
  }
  assert {
    condition     = output.codebuild_project_name["buildspec"] == "demo" && length(output.pipeline_name) == 1
    error_message = "CodePipeline 연동 실패"
  }
}
