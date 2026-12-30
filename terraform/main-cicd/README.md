# AWS CI/CD

## EKS 배포 순서

GitHub Actions의 `start`는 각 단계가 성공하면 다음 단계로 진행합니다.

1. `main-infra`에서 `terraform apply` 후 EKS 노드와 CoreDNS 준비를 기다립니다.
2. `main-addons`에서 `terraform apply` 후 AWS Load Balancer Controller 준비를 기다립니다.
3. `main-cicd`에서 `terraform apply` 후 CodePipeline을 실행합니다.

## IAM 역할 준비

먼저 main-infra를 적용해 `{env}-{project}-{region_name}-role-{codebuild,codedeploy,codepipeline}` 역할과 정책을 준비합니다. main-cicd는 이름으로 세 역할을 조회합니다. CodeBuild는 서비스 빌드, 패키징, 태그 트리거에 같은 역할을 사용합니다. CodeDeploy 역할은 EC2 실행기와 공유하며 main-cicd에서 실행기용 인스턴스 프로파일과 인라인 정책을 관리합니다.

기존 main-cicd state가 관리하던 개별 역할은 전환 시 삭제 대상으로 표시될 수 있습니다. 적용 전에 plan에서 다른 사용처가 없는지 확인하세요. 선택적 Pod Identity를 켜면 해당 서비스의 기존 `{project}-{env}-{region_name}-{service}-pod` 역할과 Pod Identity 신뢰 정책이 필요합니다.

[Online Boutique](../../src/README.md)의 ARM64 이미지를 CodeBuild로 빌드하고 Git 태그로 릴리스합니다. **로컬 `terraform apply`는 기본적으로 앱 릴리스를 요청하지 않습니다.** [CodeDeploy 설정](codedeploy/values.yaml)의 기본값 `enabled: auto`는 적용 시 대상 EKS를 조회합니다. 클러스터가 있으면 배포 단계를 구성하고, 없으면 S3 패키징까지 구성합니다.

모든 서비스가 `application` 네임스페이스를 공유합니다. 기존 환경은 [네임스페이스 전환 절차](codedeploy/README.md#application-네임스페이스로-전환)에 따라 Terraform 권한 변경을 먼저 적용하고 새 Git 태그로 배포하세요.

## 전체 CI/CD 동작 구조

| 시작 조건 | 실행 범위 | 결과 |
| --- | --- | --- |
| `terraform apply -var=start_initial_release=true` | 인프라 구성 후 `initial_release`로 파이프라인 실행 | 0.2.2 빌드 → ECR → Helm 패키징 → EKS 연결 시 배포 |
| GitHub `main` 푸시 | 웹훅의 서비스 경로 필터와 일치하는 프로젝트만 빌드 | 변경된 서비스의 이미지를 ECR에 저장 |
| 정식 Git 태그 푸시 | [배포 목록](../../helm-charts/releases.yaml)에 지정한 서비스로 CodePipeline 실행 | S3 패키지 생성 후 배포 활성화 시 EKS 갱신 |

```mermaid
flowchart TD
    subgraph CI["최초 빌드와 일반 푸시"]
        create["Terraform 서비스 프로젝트 생성·교체"] -->|on_create 활성화| build["서비스별 CodeBuild"]
        push["main 푸시"] -->|서비스 경로 일치| build
        build --> uuid["ECR · 빌드 UUID 태그"]
    end

    subgraph Release["Git 태그 릴리스"]
        tag["정식 Git 태그 푸시"] --> trigger["태그 전용 CodeBuild"]
        first["선택적 초기 배포 · 0.2.2"] --> source
        trigger --> source["CodePipeline Source"]
        source --> package["패키징 CodeBuild · releases.yaml 확인"]
        package -->|동일 커밋 SHA| services["대상 서비스별 CodeBuild"]
        services --> ecr["ECR · 버전-SHA 이미지"]
        ecr --> verify["전체 성공 확인 및 버전 태그 등록"]
        verify --> chart["서비스별 Helm 차트에 버전과 digest 반영"]
        chart --> s3["S3 배포 패키지 · 기본 종료 지점"]
    end

    subgraph Deploy["EKS 배포 활성화 시"]
        deploy["CodeDeploy"] --> runner["전용 EC2 · AppSpec 훅 실행"]
        runner --> helm["전체 차트 검증 후 서비스별 Helm 배포"]
        helm --> eks["EKS 워크로드 갱신"]
    end
    s3 -->|배포 활성화| deploy
    ecr -.->|digest로 이미지 Pull| eks
```

### 최초 빌드와 일반 푸시

- [initial_release](codepipeline/pipeline.yaml)는 최초 실행을 Terraform 상태에 기록합니다. 기존 프로젝트도 배포 목록에 있으면 빌드하며, 재적용만으로 과거 버전을 다시 실행하지 않습니다. 대상 12개 프로젝트의 개별 `on_create`는 중복 빌드를 막기 위해 꺼 두었습니다. `-target=module.codebuild`로는 첫 릴리스가 시작되지 않습니다.
- `apply`는 실행 ID를 출력하고 빌드·배포 완료를 기다리지 않습니다. 요청 이후의 실패는 CodePipeline에서 확인하고 해당 실행을 재시도하세요. `initial_release`를 끈 뒤 다시 켜거나 Terraform 상태를 제거하면 첫 실행이 다시 요청될 수 있습니다.
- `terraform output -json eks_deployment`로 대상 클러스터와 배포 활성화 여부를 확인합니다. 나중에 클러스터를 만들었다면 이 디렉터리에서 다시 적용한 뒤 새 태그를 푸시하세요. 적용 전에는 클러스터가 생겨도 배포 단계가 추가되지 않습니다.

예를 들어 `main`에 `src/frontend/`만 변경해 푸시하면 [frontend 웹훅](codebuild/frontend.yaml)만 동작합니다. [공통 Buildspec](codebuild/buildspec/docker-build.yaml)이 Docker 이미지를 빌드하고 ARM64 여부를 확인한 뒤 ECR에 올립니다. **일반 이미지 푸시로는 배포가 시작되지 않습니다.**

### Git 태그부터 EKS 배포까지

1. **릴리스 시작** — [태그 전용 CodeBuild](codebuild/buildspec/release-trigger.yaml)가 `0.2.0` 이상의 정식 버전과 커밋 SHA를 전달합니다. [CodePipeline](codepipeline/pipeline.yaml)은 `QUEUED` 모드로 실행하며 해당 커밋에서 소스와 차트를 가져옵니다.
2. **이미지 빌드** — [패키징 스크립트](codepipeline/package.py)가 배포 목록의 ECR 서비스만 같은 SHA로 빌드합니다. 기본 대상은 앱 12개와 외부 Redis입니다. Redis는 빌드를 생략하고, 재시도 시 이미 존재하는 `버전-SHA` 이미지는 재사용합니다.
3. **버전 확정과 패키징** — 모든 대상 이미지가 준비되면 ECR에 `0.2.1` 같은 버전 태그를 추가합니다. 배포용 `charts/<서비스명>/values.yaml`에 이미지 주소, 태그, digest를 기록하고 차트, AppSpec, 배포 스크립트, 대상 정보와 배포 순서를 S3에 저장합니다. Git 원본에는 자동 커밋하지 않습니다.
4. **배포** — 실행기가 활성화되면 CodeDeploy가 전용 EC2에서 [AppSpec](codedeploy/appspec.yml)을 통해 [deploy.sh](codedeploy/deploy.sh)를 실행합니다. 전체 차트를 먼저 검증한 뒤 배포 목록 순서대로 각 서비스에 `helm upgrade --install`을 실행합니다.

빌드 실패나 이미지 버전 충돌이 발생하면 패키징이 중단됩니다. 배포 중 Helm의 `--atomic`은 개별 릴리스에 적용되므로 앞서 성공한 서비스의 상태도 확인하세요. 목록에서 제외한 기존 릴리스는 자동 삭제되지 않습니다.

## 디렉터리별 역할

| 설정 | 역할 |
| --- | --- |
| [codebuild/](codebuild/) | 서비스별 프로젝트 12개와 웹훅, Docker 및 태그 트리거 빌드 명세 |
| [codepipeline/](codepipeline/) | 태그 트리거와 패키징 전용 CodeBuild 2개, 파이프라인, S3 아티팩트 |
| [codedeploy/](codedeploy/) | 앱, 배포 그룹, AppSpec, 선택적 EC2 실행기와 EKS 접근 권한 |
| [helm-charts/](../../helm-charts/README.md) | 서비스별 독립 차트 13개, 공통 라이브러리와 배포 순서 |

## 사전 준비 및 변수 설정
- Terraform 1.11 이상, POSIX 셸, AWS CLI를 준비합니다. Terraform과 CLI는 같은 AWS 계정을 사용해야 하며, 실행 주체에 `eks:ListClusters`, `codepipeline:StartPipelineExecution`, 개별 프로젝트 최초 빌드용 `codebuild:StartBuild` 권한이 필요합니다. Linux 환경에서 `sha256sum`을 사용합니다.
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

Windows PowerShell과 macOS 터미널에서 Terraform 1.11 이상과 AWS CLI v2를 사용합니다. GitHub Actions의 `dev` 환경과 같은 AWS 계정, 리전, 기본 workspace 및 S3 상태 키 `k8s-aiops-terraform/main-cicd/terraform.tfstate`를 사용합니다. 두 곳에서 동시에 적용하지 마세요. EKS가 있으면 클러스터 API 접근과 RBAC 권한이 필요합니다.

저장소 루트에서 다음 명령을 실행합니다.

```text
cd terraform/main-cicd
aws sts get-caller-identity
terraform init
terraform workspace show
terraform validate
terraform plan -lock-timeout=15m
terraform apply -lock-timeout=15m
```

- 계정과 workspace가 맞는지 확인합니다. 기존 backend에서 전환한다면 상태가 어느 쪽에 있는지 먼저 확인합니다. 기존 S3 상태를 로컬 상태로 덮어쓰지 마세요.
- Actions에서 외부 아티팩트 버킷을 재사용했다면 로컬에서도 `-var=reuse_artifact_bucket=true`를 plan과 apply에 모두 지정합니다. Terraform 관리 버킷에는 지정하지 마세요. 사용자 지정 인증서가 있다면 동일한 `frontend_certificate_arn` 값을 전달합니다. Actions 전용 ECR 및 S3 삭제 옵션 차이도 계획에서 확인합니다.
- 이전 실패로 `tainted` 상태가 된 프로젝트는 교체가 계획될 수 있습니다. 프로젝트와 웹훅의 변경 범위를 검토한 다음 승인합니다.
- 고정된 초기 릴리스까지 요청하려면 위 plan과 apply 양쪽에 `-var=start_initial_release=true`를 추가합니다. 초기 배포 또는 개별 `auto_build.on_create` 실행에는 Windows의 `python`, macOS와 Linux의 `python3` 명령으로 실행되는 Python 3.9 이상이 필요합니다. 추가 Python 패키지는 필요하지 않습니다.
- 이 옵션을 다시 끄면 Terraform의 초기 실행 기록(`terraform_data`)이 제거됩니다. 나중에 다시 켜면 같은 릴리스가 다시 요청될 수 있습니다. 일반 배포에는 Actions의 `start → main-cicd`를 사용하세요. Actions는 도달 가능한 최신 릴리스 태그를 별도로 시작하고 배포 결과를 확인합니다.

CodeBuild만 선택적으로 변경할 때는 아래 두 범위 중 하나를 사용합니다. 관련 IAM 역할과 ECR 등 의존 리소스도 계획에 포함될 수 있습니다.

```bash
# 전체 서비스
terraform plan -target=module.codebuild
terraform apply -target=module.codebuild

# frontend 빌드 프로젝트만 변경
terraform plan -target='module.codebuild["frontend"]'
terraform apply -target='module.codebuild["frontend"]'
```

## 서비스 추가와 릴리스

1. [frontend.yaml](codebuild/frontend.yaml)을 `codebuild/<서비스명>.yaml`로 복사하고 프로젝트명, 역할명, 태그, 상태 보고 이름, 웹훅 경로, `SERVICE_NAME`, `SOURCE_DIR`을 수정합니다. [values.yaml](codebuild/values.yaml)은 참고용입니다.
2. [서비스별 Helm 차트](../../helm-charts/README.md)를 추가하고 [releases.yaml](../../helm-charts/releases.yaml)에 배포 순서를 지정합니다. Terraform 변경을 적용하고 소스, 차트와 배포 훅을 같은 저장소에 커밋합니다.
3. [EKS 사전 준비와 실행 방법](codedeploy/README.md)을 확인합니다. 새 릴리스는 검토한 커밋에 아직 사용하지 않은 태그를 붙여 시작합니다.

```bash
git tag -a 0.2.1 -m "Release 0.2.1"
git push origin refs/tags/0.2.1
```

## 삭제 전 확인

`terraform plan -destroy`로 범위를 확인합니다. ECR 이미지나 S3 아티팩트 버킷의 객체 버전·삭제 마커가 남아 있으면 `terraform destroy`가 실패할 수 있습니다. 롤백에 필요한 이미지와 패키지의 보존 여부를 먼저 확인하세요.

### dev 프런트엔드 HTTPS

Terraform 1.11 이상에서 `terraform init`으로 TLS 공급자를 설치합니다. 서울 dev EKS의 `application/frontend` Ingress에 ALB DNS가 있으면 `terraform apply`가 HTTPS 443만 사용하도록 annotation을 관리합니다. 실제 리스너 변경은 AWS Load Balancer Controller가 비동기로 수행합니다. 클러스터의 Ingress 목록 조회 및 패치 권한과 ACM 가져오기·조회·태그 관리 권한이 필요합니다.

- `frontend_certificate_arn`을 지정하면 해당 ACM 인증서를 사용합니다. 기존 Ingress에 외부 인증서가 있으면 기본적으로 유지합니다.
- 인증서가 없으면 ALB DNS를 SAN으로 넣은 자체 서명 인증서를 발급합니다. 브라우저에서 신뢰 경고가 나타날 수 있습니다. 개인 키는 임시 리소스와 쓰기 전용 인자로 전달합니다. 유효기간은 365일이며 만료 전 30일 이내에 다시 적용하면 갱신합니다. ACM에서 인증서를 수동 삭제한 경우 `-replace='tls_self_signed_cert.frontend[0]'`로 인증서와 키를 함께 재생성합니다.
- 최초 배포에서 DNS가 아직 없으면 HTTPS 리소스는 생성되지 않습니다. `-var=start_initial_release=true`로 최초 릴리스를 요청했다면 배포 완료 후 동일한 변수로 plan과 apply를 다시 실행합니다. 이미 Ingress와 DNS가 있으면 한 번이면 됩니다.
- GitHub Actions의 기존 배포 후 TLS 단계는 유지됩니다. 로컬 HTTPS 구성에는 Python이 필요하지 않습니다. 초기 릴리스 실행과 개별 빌드 트리거는 기존 도구를 사용합니다.
