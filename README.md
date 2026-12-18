# k8s-aiops: AWS CI/CD Terraform

AWS CodeConnections → CodePipeline → CodeBuild → CodeDeploy → 기존 EC2 인스턴스로 이어지는 기본 구성입니다. CodeDeploy는 EC2/On-Premises 플랫폼의 인플레이스 배포를 사용합니다. EKS 배포 구성은 포함하지 않습니다.

## 디렉터리 구조

```text
.
├── README.md
├── docs/
│   └── deployment-guide.md
├── examples/
│   └── ec2-deployment/
│       ├── appspec.yml
│       ├── buildspec.yml
│       ├── content/
│       │   └── index.html
│       └── scripts/
│           └── after_install.sh
└── terraform/                         # Root Module
    ├── main.tf
    ├── outputs.tf
    ├── terraform.tfvars.example
    ├── variables.tf
    ├── versions.tf
    └── modules/                       # Child Modules
        ├── artifact-store/main.tf     # S3 버킷과 보안 설정
        ├── codebuild/main.tf          # 빌드 프로젝트, 로그, IAM
        ├── codedeploy/main.tf         # 애플리케이션, 배포 그룹, IAM
        └── codepipeline/main.tf       # 파이프라인, IAM
```

시작 방법과 전제 조건은 [배포 가이드](docs/deployment-guide.md)를 참고하세요. AWS에 배포하기 전 `terraform plan` 결과를 검토하세요.
