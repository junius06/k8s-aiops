# Online Boutique CI/CD

이 디렉터리는 [Online Boutique의 12개 서비스](../../src/README.md)를 빌드하는 Terraform 루트 모듈입니다. GitHub의 `main` 브랜치에 소스를 푸시하면 변경된 서비스의 CodeBuild 프로젝트가 Docker 이미지를 만들고 전용 ECR 저장소에 올립니다.

**현재 자동화 범위는 ECR 이미지 등록까지입니다.** EKS 배포는 포함하지 않습니다. CodePipeline과 CodeDeploy를 사용하는 EC2 배포 예제는 기본적으로 비활성화되어 있습니다.

## 디렉터리별 역할

| 디렉터리 | 관리하는 설정 | Terraform 진입점 |
| --- | --- | --- |
| [aws-ecr/](./aws-ecr/) | 서비스별 프라이빗 이미지 저장소 이름, 생성 여부, 태그 변경 정책, 푸시 시 스캔 | [main-aws-ecr.tf](./main-aws-ecr.tf) |
| [codebuild/](./codebuild/) | GitHub 인증, 웹훅 필터, 빌드 환경, IAM 역할, 로그, 공통 Buildspec과 푸시 대상 | [main-codebuild.tf](./main-codebuild.tf) |
| [codedeploy/](./codedeploy/) | EC2 배포 대상 태그, 배포 순서, 실패 시 자동 롤백 | [main-codedeploy.tf](./main-codedeploy.tf) |
| [codepipeline/](./codepipeline/) | 소스 저장소와 브랜치, 빌드 프로젝트와 배포 그룹 연결, 파이프라인 실행 방식 | [main-codepipeline.tf](./main-codepipeline.tf) |

## 현재 빌드 흐름

```mermaid
flowchart LR
    push["GitHub main에 푸시"] --> hook{"서비스별 웹훅 필터"}
    hook -->|"경로 일치"| build["CodeBuild"]
    hook -->|"경로 불일치"| skip["해당 빌드 생략"]
    conn["기존 CodeConnections"] -->|"GitHub 인증"| build
    build --> docker["Docker 빌드 및 아키텍처 확인"]
    docker -->|"커밋 SHA와 빌드 번호로 태그"| ecr["서비스별 ECR"]
    build --> logs["CloudWatch Logs"]
```

예를 들어 `src/frontend/`와 `src/cartservice/`를 함께 수정하면 두 프로젝트가 독립적으로 실행됩니다. Terraform 파일만 수정한 커밋은 서비스 경로 필터에 걸리지 않습니다.

### YAML과 AWS 리소스의 연결

[frontend 프로젝트](./codebuild/frontend.yaml)를 예로 들면 각 설정의 역할은 다음과 같습니다.

| 설정 | 동작 |
| --- | --- |
| `credentials.codeconnections.key: k8s-aiops` | 해당 이름의 기존 GitHub 연결을 AWS에서 조회합니다. |
| `buildspec: docker-build` | [공통 Buildspec](./codebuild/buildspec/docker-build.yaml)의 내용을 프로젝트에 전달합니다. |
| `SOURCE_DIR=src/frontend` | Git 저장소 루트에서 Docker 빌드 컨텍스트를 찾습니다. |
| `push_repository_key: frontend` | [aws-ecr/frontend.yaml](./aws-ecr/frontend.yaml)의 저장소 ARN과 URL을 가져와 IAM 정책과 `ECR_REPOSITORY_URI`에 사용합니다. |

루트 모듈은 [빌드 환경](./codebuild-environment.tf)과 [아티팩트·캐시·로그](./codebuild-outputs.tf) 설정을 변환해 [CodeBuild 자식 모듈](../modules/terraform-aws-global-codebuild/)에 전달합니다. [values.yaml](./codebuild/values.yaml)은 참고용 템플릿이므로 프로젝트 생성 대상에서 제외합니다.

### frontend 리소스 예시

| 리소스 | 이름 |
|---|---|
| ECR | k8s-aiops-dev-frontend |
| CodeBuild | k8s-aiops-dev-frontend |
| IAM Role | k8s-aiops-dev-frontend-codebuild |
| IAM Policy | ECR Push 및 GitHub 연결 권한 |
| CloudWatch Logs | /aws/codebuild/k8s-aiops-dev-frontend |
| GitHub Webhook | src/frontend/ 변경 감지 |

## 서비스별 빌드 경로

| CodeBuild 설정 | Docker 빌드 경로 | 아키텍처 | ECR 설정 |
| --- | --- | --- | --- |
| [adservice](./codebuild/adservice.yaml) | `src/adservice` | arm64 | [저장소](./aws-ecr/adservice.yaml) |
| [cartservice](./codebuild/cartservice.yaml) | `src/cartservice/src` | arm64 | [저장소](./aws-ecr/cartservice.yaml) |
| [checkoutservice](./codebuild/checkoutservice.yaml) | `src/checkoutservice` | arm64 | [저장소](./aws-ecr/checkoutservice.yaml) |
| [currencyservice](./codebuild/currencyservice.yaml) | `src/currencyservice` | arm64 | [저장소](./aws-ecr/currencyservice.yaml) |
| [emailservice](./codebuild/emailservice.yaml) | `src/emailservice` | arm64 | [저장소](./aws-ecr/emailservice.yaml) |
| [frontend](./codebuild/frontend.yaml) | `src/frontend` | amd64 | [저장소](./aws-ecr/frontend.yaml) |
| [loadgenerator](./codebuild/loadgenerator.yaml) | `src/loadgenerator` | arm64 | [저장소](./aws-ecr/loadgenerator.yaml) |
| [paymentservice](./codebuild/paymentservice.yaml) | `src/paymentservice` | arm64 | [저장소](./aws-ecr/paymentservice.yaml) |
| [productcatalogservice](./codebuild/productcatalogservice.yaml) | `src/productcatalogservice` | arm64 | [저장소](./aws-ecr/productcatalogservice.yaml) |
| [recommendationservice](./codebuild/recommendationservice.yaml) | `src/recommendationservice` | arm64 | [저장소](./aws-ecr/recommendationservice.yaml) |
| [shippingservice](./codebuild/shippingservice.yaml) | `src/shippingservice` | arm64 | [저장소](./aws-ecr/shippingservice.yaml) |
| [shoppingassistantservice](./codebuild/shoppingassistantservice.yaml) | `src/shoppingassistantservice` | arm64 | [저장소](./aws-ecr/shoppingassistantservice.yaml) |

- **cartservice**는 `src/cartservice/` 전체의 변경을 감지하고 Dockerfile이 있는 `src/cartservice/src/`에서 빌드합니다.
- **frontend**는 AMD64, 나머지 11개는 ARM64입니다. ARM64 전용 EKS 노드에 배포하려면 frontend의 빌드 환경을 ARM64로 바꾸고 이미지를 다시 빌드해야 합니다.
- 이미지 태그는 `<커밋 SHA>-<CodeBuild 빌드 번호>`입니다. ECR의 `IMMUTABLE` 설정으로 기존 태그를 덮어쓸 수 없습니다. 프로젝트를 재생성하면 빌드 번호가 다시 시작되므로 같은 커밋을 재빌드할 때 태그 충돌에 유의하세요.

## Terraform 실행

[버전 설정](./versions.tf)에 맞는 Terraform 1.10 이상과 AWS 자격 증명이 필요합니다. 현재 서비스는 서울 리전의 `k8s-aiops` CodeConnections를 사용합니다. 다른 계정에서 실행할 때는 연결이 GitHub 저장소에 접근할 수 있는지 확인하세요.

저장소 루트에서 `terraform/main-cicd`로 이동한 후 [입력 변수](./variables.tf)에 맞춰 `terraform.tfvars`를 준비합니다.

```hcl
project_name = "k8s-aiops"
env          = "dev"
region       = "ap-northeast-2"
```

### Terraform 상태와 백업

기본 워크스페이스의 현재 상태는 [S3 백엔드](./versions.tf)의 `s3://k8s-aiops-terraform/main-cicd/terraform.tfstate`에 저장합니다. 상태가 갱신되면 이전 내용은 같은 키의 S3 객체 버전으로 남습니다. 별도의 `.backup` 객체를 생성하지 않습니다.

- 새 작업 환경은 아래의 `terraform init`으로 기존 원격 상태에 연결합니다. 이전 로컬 상태를 다시 업로드하지 마세요.
- S3 잠금 파일은 `main-cicd/terraform.tfstate.tflock`입니다. 실행 역할에 버킷 목록 조회, 상태 읽기·쓰기, 잠금 파일 읽기·쓰기·삭제 권한이 필요합니다.
- 버킷은 main-infra와 공유합니다. 상태 경로가 만료되지 않도록 캐시 삭제 규칙은 캐시 전용 접두사로 한정하세요.
- 복구가 필요하면 동시 작업을 중지하고 S3에서 해당 키의 버전 목록과 복구 시점을 확인하세요. 복구 전 현재 상태를 보존하고 복구 후에는 `terraform plan`으로 차이를 검토하세요.

```bash
cd terraform/main-cicd
terraform init
terraform validate
terraform plan
```

생성·교체·삭제 대상을 검토한 후 적용합니다.

```bash
terraform apply
terraform output codebuild_project_name
terraform output ecr_repository_urls
```

### 언제 다시 적용해야 하나요?

| 변경 사항 | 필요한 작업 |
| --- | --- |
| `src/<서비스>/` 소스 또는 Dockerfile | `main`에 푸시하면 해당 웹훅이 빌드를 시작합니다. |
| 프로젝트 YAML, 공통 Buildspec, ECR 설정 | `terraform plan` 검토 후 `terraform apply`로 반영합니다. |
| 신규 서비스 | 아래 절차로 두 YAML을 추가하고 적용한 뒤 첫 빌드를 시작합니다. |

### 서비스 추가 및 첫 빌드

1. [adservice ECR 설정](./aws-ecr/adservice.yaml)을 `aws-ecr/<서비스명>.yaml`로 복사합니다. `create: true`, 저장소 이름, 태그를 확인합니다.
2. [adservice 빌드 설정](./codebuild/adservice.yaml)을 `codebuild/<서비스명>.yaml`로 복사합니다. 프로젝트명, IAM 역할명, 상태 보고 이름, 태그, 웹훅 경로, `SERVICE_NAME`, `SOURCE_DIR`, `push_repository_key`를 새 서비스에 맞춥니다.
3. 위 절차로 Terraform을 적용합니다. 프로젝트 생성만으로는 빌드가 시작되지 않습니다.
4. 소스를 푸시하거나 AWS CLI로 빌드를 시작합니다. 아래 예시는 frontend를 수동으로 빌드하고 상태를 조회합니다.

```bash
export AWS_DEFAULT_REGION=ap-northeast-2
project=k8s-aiops-dev-frontend
build_id=$(aws codebuild start-build --project-name "$project" --query build.id --output text)
aws codebuild batch-get-builds --ids "$build_id" --query 'builds[0].[buildStatus,logs.deepLink]'
```

빌드 성공 후에는 `aws ecr describe-images --repository-name "$project"`로 태그와 다이제스트를 확인합니다.

> **삭제 주의** — YAML 파일명은 Terraform 리소스 식별에 사용됩니다. 파일을 삭제하거나 이름을 바꾸면 리소스가 삭제 또는 교체될 수 있습니다. 기존 프로젝트의 `enabled`나 저장소의 `create`를 `false`로 바꾸는 경우에도 삭제 계획을 확인하세요.

## 선택 구성 · CodePipeline과 CodeDeploy를 통한 EC2 배포

```mermaid
flowchart LR
    git["GitHub"] -->|"CodeConnections"| source
    subgraph pipeline["CodePipeline"]
        source["Source"] --> package["CodeBuild 패키징"] --> deploy["CodeDeploy"]
    end
    package -->|"배포 파일 저장"| s3["S3 아티팩트 버킷"]
    s3 -->|"배포 파일 조회"| deploy
    deploy -->|"태그로 대상 선택"| ec2["기존 EC2 인스턴스"]
```

기본값인 `repository = null`에서는 CodePipeline과 CodeDeploy를 생성하지 않습니다. 이 경로를 활성화하려면 먼저 다음 항목을 준비하세요.

1. [pipeline.yaml](./codepipeline/pipeline.yaml)의 `build: ec2-package`가 참조하는 **`codebuild/ec2-package.yaml`은 현재 없습니다.** 소스와 아티팩트 유형이 모두 `CODEPIPELINE`인 프로젝트와 별도 패키징 Buildspec을 추가하거나 유효한 프로젝트 키를 지정해야 합니다. 현재 Docker 이미지 푸시용 Buildspec은 배포 패키지를 만들지 않습니다.
2. 배포 패키지 최상위에 `appspec.yml`을 포함합니다. [deployspec.yaml](./codedeploy/deployspec.yaml)은 배포 그룹 설정입니다. 기본 태그는 `CodeDeploy=k8s-aiops`이며 한 번에 한 대씩 배포합니다. 대상 EC2에는 CodeDeploy 에이전트와 S3 읽기 권한이 필요합니다.
3. `terraform.tfvars`의 `repository` 객체에 `name`, `branch`, `connection_arn`을 설정하고 계획을 검토합니다. 연결과 패키징 설정이 준비되면 파이프라인이 소스, 빌드, 배포 단계를 실행합니다.
