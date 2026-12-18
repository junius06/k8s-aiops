# k8s-aiops: AWS CI/CD Terraform

AWS CodeConnections → CodePipeline → CodeBuild → CodeDeploy → 기존 EC2 인스턴스로 이어지는 기본 구성입니다. CodeDeploy는 EC2/On-Premises 플랫폼의 인플레이스 배포를 사용합니다. EKS 배포 구성은 포함하지 않습니다.

## 구성과 실행

[CI/CD 실행 가이드](terraform/main-cicd/README.md)를 참고하세요.
루트 모듈은 `terraform/main-cicd`이며 CodeBuild는 그 아래 `codebuild`에 있습니다.
S3, CodeDeploy, CodePipeline 모듈은 `terraform/modules`에 있습니다.

[buildspec.yml](buildspec.yml)은 [EC2 배포 예제](examples/ec2-deployment)를 패키징합니다.
예제는 Linux 인스턴스의 `/opt/example-app`에 HTML 파일을 설치합니다.
