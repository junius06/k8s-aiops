mock_provider "aws" {}

run "crew_host" {
  command = plan

  assert {
    condition = (
      one(keys(output.vpc_ids)) == "dev-aiops-kiro-seoul-vpc" &&
      length(output.instance_ids) == 1 &&
      var.project != "aiops"
    )
    error_message = "Kiro Crew는 EKS와 분리된 VPC와 프로젝트 태그를 사용해야 합니다."
  }

  assert {
    condition = alltrue([
      for name, host in module.ec2 :
      host.ec2[name].metadata_options[0].http_tokens == "required" &&
      host.ec2[name].root_block_device[0].encrypted &&
      host.ec2[name].iam_instance_profile == "dev-aiops-kiro-seoul-role-crew"
    ])
    error_message = "EC2의 IMDSv2, 루트 볼륨 암호화 및 전용 프로파일을 확인하세요."
  }
}
