# AWS CI/CD

[Online Boutique](../../src/README.md)의 ARM64 이미지를 CodeBuild로 빌드합니다. **일반 main 푸시는 변경된 서비스만 빌드하고, 정식 Git 태그 푸시는 릴리스를 시작합니다.** 기본 설정은 S3 패키징까지이며, EKS 실행기를 활성화하면 승인 단계 없이 배포합니다.

## 전체 CI/CD 동작 구조

```mermaid
flowchart TD
    tf["terraform apply"] --> infra["CodeBuild, ECR, CodePipeline, CodeDeploy 구성"]
    infra -->|신규 서비스 프로젝트| ci["서비스별 CodeBuild"]
    main["main의 서비스 경로 변경"] --> ci
    ci -->|빌드 UUID| ecr["서비스별 ECR"]
    tag["Git 태그 0.1.0 이상"] --> trigger["태그 전용 CodeBuild"]
    trigger --> pipeline["CodePipeline · 태그 커밋 소스"]
    pipeline --> package["릴리스용 CodeBuild"]
    package -->|같은 SHA로 빌드 요청| service["배포 대상 서비스별 CodeBuild"]
    service -->|버전과 커밋 SHA| ecr
    ecr -->|태그와 digest 확인| chart["배포용 Helm values.yaml 갱신"]
    chart --> s3["S3 배포 패키지"]
    s3 -->|실행기 활성화 시| deploy["CodeDeploy"]
    deploy --> ec2["전용 EC2의 AppSpec과 Helm"]
    ec2 --> eks["EKS"]
```

## 디렉터리별 역할

| 설정 | 역할 |
| --- | --- |
| [codebuild/](codebuild/) | 서비스별 프로젝트 12개와 웹훅, Docker 및 태그 트리거 빌드 명세 |
| [codepipeline/](codepipeline/) | 태그 트리거와 패키징 전용 CodeBuild 2개, 파이프라인, S3 아티팩트 |
| [codedeploy/](codedeploy/) | 앱, 배포 그룹, AppSpec, 선택적 EC2 실행기와 EKS 접근 권한 |
| [helm-charts/](../../helm-charts/README.md) | 서비스별 독립 차트 13개, 공통 라이브러리와 배포 순서 |

## 사전 준비 및 변수 설정
- Terraform 1.10 이상, POSIX 셸, AWS CLI를 준비합니다. Terraform과 CLI는 같은 AWS 계정을 사용해야 하며, 최초 빌드 요청에는 `codebuild:StartBuild` 권한이 필요합니다.
- 서울 리전의 기존 CodeConnections 연결 `k8s-aiops`가 GitHub 저장소에 접근할 수 있는지 확인합니다.
- [Terraform 상태 저장소](versions.tf)는 `s3://k8s-aiops-terraform/main-cicd/terraform.tfstate`입니다. 배포 아티팩트 버킷과 별도로 관리합니다.

[입력 변수](variables.tf)에 맞춰 `terraform/main-cicd/terraform.tfvars`를 작성합니다. 예시의 계정 ID는 실제 값으로 교체하세요.

```hcl
project     = "k8s-aiops"
region      = "ap-northeast-2"
region_name = "ap2"
env         = "dev" # dev, stg, prd
account_id  = "123456789012"
```

## Terraform 실행
```bash
terraform init
terraform validate
terraform test
terraform plan
terraform apply
```

CodeBuild만 선택적으로 변경할 때는 아래 두 범위 중 하나를 사용합니다. 관련 IAM 역할과 ECR 등 의존 리소스도 계획에 포함될 수 있습니다.

```bash
# 전체 서비스
terraform plan -target=module.codebuild
terraform apply -target=module.codebuild

# frontend 빌드 프로젝트만 변경
terraform plan -target='module.codebuild["frontend"]'
terraform apply -target='module.codebuild["frontend"]'
```

## 자동 빌드와 서비스 추가
- **최초 빌드** — `auto_build.on_create: true`이면 프로젝트 생성·교체 시 빌드를 요청합니다. 기존 프로젝트의 설정 변경이나 단순 재적용으로는 시작하지 않습니다. `apply`는 빌드 완료를 기다리지 않습니다.
- **후속 빌드** — `main`에 `src/frontend/`만 변경해 푸시하면 frontend만 빌드합니다. [공통 Buildspec](codebuild/buildspec/docker-build.yaml)은 빌드 UUID를 태그로 사용해 ECR에 푸시합니다.
- **Git 태그** — 태그 전용 웹훅이 정식 버전과 커밋 SHA를 전달합니다. [배포 절차와 기존 0.1.0 실행법](codedeploy/README.md)을 확인하세요.
- **서비스 추가** — [frontend.yaml](codebuild/frontend.yaml)을 `codebuild/<서비스명>.yaml`로 복사합니다. 프로젝트명, 역할명, 태그, 상태 보고 이름, 웹훅 경로, `SERVICE_NAME`, `SOURCE_DIR`을 수정한 후 계획을 검토하고 적용합니다. [values.yaml](codebuild/values.yaml)은 참고용입니다.

## 배포 및 삭제 시 주의사항
- [CodePipeline](codepipeline/pipeline.yaml)은 기본적으로 frontend와 같은 GitHub 연결을 사용합니다. 모든 릴리스 대상이 같은 저장소의 커밋을 조회할 수 있어야 합니다.
- [배포 목록](../../helm-charts/releases.yaml)에 포함한 서비스만 배포합니다. 기본값은 ECR 서비스 10개와 외부 Redis입니다. Git 태그를 생성하기 전에 차트와 배포 훅을 커밋하세요.
- **삭제 전** `terraform plan -destroy`로 범위를 확인합니다. ECR 이미지나 S3 아티팩트 버킷의 객체 버전·삭제 마커가 남아 있으면 `terraform destroy`가 실패할 수 있습니다. 필요한 데이터의 보존 여부를 먼저 확인하세요.
