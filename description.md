# main-cicd `terraform apply` 실행 플로우

`terraform/main-cicd`에서 `terraform apply`를 실행할 때의 동작 순서와 수정 방법, 주의사항을 정리한 문서입니다.
(코드 분석 기준이며, 실제 `plan` 결과와 함께 확인하는 것을 권장합니다.)

---

## 1. 한눈에 보기

`terraform apply`는 다음 두 부분으로 나뉩니다.

1. **Terraform이 직접 하는 일**: AWS CI/CD 리소스(ECR, S3, IAM, CodeBuild, CodeDeploy, CodePipeline 등)를 의존 순서대로 생성
2. **apply 마지막에 시작되는 비동기 작업**: 최초 릴리스(0.1.0) 파이프라인 실행 → 이미지 빌드 → Helm 패키징 → (EKS가 있으면) 배포

> [!IMPORTANT]
> `terraform apply`는 파이프라인을 **시작만** 하고 바로 종료합니다. 이미지 빌드, 패키징, 배포는 apply가 끝난 뒤 AWS에서 따로 진행되므로 CodePipeline 콘솔에서 결과를 확인해야 합니다.

```mermaid
flowchart TD
    A["0. init / plan<br/>YAML 로드, 데이터 소스 조회"] --> B["1. ECR x12, S3 아티팩트 버킷"]
    B --> C["2. 서비스 CodeBuild x12 + main 웹훅"]
    A --> D["2. CodeDeploy 앱/배포 그룹<br/>EKS 있으면 실행기 EC2"]
    B --> E["3. 패키징 CodeBuild (module.package)"]
    C --> E
    E --> F["4. CodePipeline<br/>Source - Build - Deploy"]
    D --> F
    F --> G["5. 태그 트리거 CodeBuild + 태그 웹훅"]
    G --> H["6. terraform_data.initial_release<br/>start-release.sh 실행"]
    C --> H
    D --> H
    H -.->|비동기| I["7. 파이프라인 실행<br/>빌드 - 패키징 - helm 배포"]
```

---

## 2. 관련 파일 구성

| 경로 | 역할 |
|---|---|
| `terraform/main-cicd/versions.tf` | Terraform 1.10 이상, AWS provider `~> 6.75`, S3 backend (`s3://k8s-aiops-terraform/main-cicd/terraform.tfstate`, `use_lockfile`) |
| `terraform/main-cicd/providers.tf` | 리전, default_tags (Environment / Project / RegionName / ManagedBy) |
| `terraform/main-cicd/terraform.tfvars` | `project=k8s-aiops`, `env=dev`, `region=ap-northeast-2`, `region_name=seoul`, `account_id` |
| `terraform/main-cicd/locals.tf` | YAML 설정을 읽어 모듈 입력값으로 변환하는 핵심 로직 |
| `terraform/main-cicd/main-aws-ecr.tf` | 서비스별 ECR 리포지토리 |
| `terraform/main-cicd/main-codebuild.tf` | 서비스별 CodeBuild (`module.codebuild`) |
| `terraform/main-cicd/main-package.tf` | 태그 트리거 CodeBuild (`module.release_trigger`), 패키징 CodeBuild (`module.package`) |
| `terraform/main-cicd/main-codepipeline.tf` | 아티팩트 S3, CodePipeline, 최초 릴리스 실행 (`terraform_data.initial_release`) |
| `terraform/main-cicd/main-codedeploy.tf` | CodeDeploy 앱/배포 그룹, EKS 배포 실행기 (`module.eks_release`) |
| `terraform/main-cicd/codebuild/*.yaml` | 서비스별 빌드 설정 12개 (`values.yaml`은 참고용 템플릿이라 제외됨) |
| `terraform/main-cicd/codebuild/buildspec/` | `docker-build.yaml`(서비스 이미지 빌드), `release-trigger.yaml`(태그 → 파이프라인 시작) |
| `terraform/main-cicd/codepipeline/` | `pipeline.yaml`(파이프라인 설정), `package.py`(빌드·패키징 스크립트), `start-release.sh`(최초 릴리스 시작) |
| `terraform/main-cicd/codedeploy/` | `values.yaml`(EKS 배포 설정), `appspec.yml`, `deploy.sh`(helm 배포) |
| `terraform/modules/*` | codebuild / codepipeline / codedeploy-eks / artifact-store 공용 모듈 |
| `helm-charts/releases.yaml` | 배포 대상 서비스와 배포 순서 |

---

## 3. 단계별 상세 플로우

### 0단계: init / plan (설정 로드와 데이터 소스 조회)

1. **YAML 템플릿 로드**: `locals.tf`가 `templatefile()`로 다음 파일을 읽고 `${project}`, `${env}`, `${region_name}`, `${region}`, `${account_id}`를 tfvars 값으로 치환합니다.
   - `codebuild/*.yaml` (`values.yaml` 제외, 12개)
   - `codepipeline/pipeline.yaml`
   - `codedeploy/values.yaml`
2. **데이터 소스 조회**
   - `data.aws_eks_clusters.available`: `codedeploy/values.yaml`이 `enabled: auto`이므로 `eks.cluster`에 적힌 클러스터가 있는지 확인합니다. 결과가 `local.release.enabled`가 되어 **실행기 EC2와 Deploy 단계를 만들지** 결정합니다.
   - `data.aws_codestarconnections_connection.github["k8s-aiops"]`: 서비스 YAML의 `codeconnections.key`로 GitHub 연결 ARN을 조회합니다.
   - `release.enabled = true`일 때만 `aws_eks_cluster`, `aws_ssm_parameter`(AL2023 최신 AMI), `aws_subnet`(실행기 서브넷)을 조회합니다.
3. **`moved` 블록 처리**: 예전 state 주소(`module.codebuild`, `module.codepipeline`)를 새 주소로 옮깁니다.
4. **파이프라인 소스 결정**: `var.repository`가 `null`이므로 `pipeline.yaml`의 `source.service: frontend`가 가리키는 frontend 빌드 설정에서 연결 ARN, 저장소(`junius06/k8s-aiops`), 브랜치(`main`)를 가져옵니다.

### 1단계: 기반 리소스 (병렬 생성)

| 리소스 | 내용 |
|---|---|
| `aws_ecr_repository.build` (12개) | 이름은 각 YAML의 `build_name`. `IMMUTABLE`, push 시 스캔, `force_delete = false` |
| `module.artifact_store[0]` | 파이프라인이 있으므로 생성. 버킷 이름은 `cicd-artifacts-` 접두사로 자동 생성, 버전 관리, AES256 암호화, 퍼블릭 차단 |
| 각 모듈의 IAM Role, CloudWatch Log Group | 다른 리소스에 의존하지 않는 리소스부터 먼저 생성 |

### 2단계: 서비스 CodeBuild와 CodeDeploy (병렬)

**`module.codebuild` (서비스 12개)**

1. IAM Role 생성, 정책 연결(로그, ECR push, CodeConnections)
2. `aws_codebuild_project` 생성
   - 생성 시점에만 `local-exec` provisioner 실행
   - `auto_build.on_create: true`인 **loadgenerator, shoppingassistantservice**는 생성 직후 `aws codebuild start-build`로 즉시 빌드됩니다.
   - 나머지 10개는 `on_create: false`라서 빌드하지 않습니다(최초 빌드는 6단계 initial_release가 요청).
3. `aws_codebuild_webhook` 생성: `main` 브랜치 push이면서 `^src/<서비스>/.*` 경로가 바뀐 경우에만 빌드

**`module.eks_release` (CodeDeploy)**

- 항상 생성: CodeDeploy 앱(`Server` 플랫폼), 배포 그룹(EC2 태그 필터, IN_PLACE, 실패 시 자동 롤백), CodeDeploy IAM Role
- `release.enabled = true`일 때만 실행기를 생성합니다.
  1. 실행기 IAM Role, Instance Profile (S3 아티팩트 읽기, `eks:DescribeCluster`)
  2. EKS Access Entry + `AmazonEKSEditPolicy` (namespace 범위: `default`)
     - precondition: EKS private endpoint와 `API` 또는 `API_AND_CONFIG_MAP` 인증 모드 필수
  3. 실행기 보안 그룹(443 아웃바운드)과, EKS 클러스터 보안 그룹의 443 인바운드 규칙
  4. EC2(t3.micro) 생성. user_data로 Helm과 CodeDeploy 에이전트 설치

### 3단계: 패키징 CodeBuild (`module.package`)

- 서비스 CodeBuild ARN과 ECR ARN이 있어야 권한을 만들 수 있어 2단계 뒤에 생성됩니다.
- 소스·아티팩트 타입: `CODEPIPELINE`, 이미지: `aws/codebuild/standard:7.0`, timeout 120분
- buildspec 안에 다음이 base64로 들어갑니다.
  - `bundle/target.txt`: 리전, 클러스터, 네임스페이스, 릴리스 prefix, timeout, history_max, atomic
  - `/tmp/projects.json`: 서비스명 → CodeBuild 프로젝트명 / ECR URL
  - `/tmp/package.py`
- 권한: 서비스 프로젝트 `StartBuild`/`BatchGetBuilds`, ECR `BatchGetImage`/`PutImage`

### 4단계: CodePipeline (`module.codepipeline`)

- V2 파이프라인, `execution_mode: QUEUED`, `DetectChanges = false`(브랜치 push로는 시작하지 않음)
- 파이프라인 변수: `ReleaseVersion`, `ReleaseCommit`
- 단계
  1. **Source**: CodeConnections로 `main` 브랜치를 가져옴 (`SourceVars.CommitId`)
  2. **Build**: 패키징 프로젝트 실행. 환경 변수 `CHART_COMMIT`, `RELEASE_VERSION`, `RELEASE_COMMIT` 전달
  3. **Deploy**: `release.enabled = true`일 때만 생성. CodeDeploy 앱/배포 그룹으로 배포

### 5단계: 태그 트리거 CodeBuild (`module.release_trigger`)

- 파이프라인 ARN이 있어야 권한을 만들 수 있어 4단계 뒤에 생성됩니다.
- 웹훅: `PUSH` + `HEAD_REF`가 `^refs/tags/X.Y.Z$`(0.1.0 이상의 정식 버전)일 때만 실행
- 실행 내용(`release-trigger.yaml`): 태그 버전과 커밋 SHA를 검증하고 `aws codepipeline start-pipeline-execution`으로 그 커밋을 고정해 파이프라인을 시작

### 6단계: 최초 릴리스 실행 (`terraform_data.initial_release`)

- `depends_on`: `module.release_trigger`, `module.eks_release`, `module.artifact_store`, `module.codebuild`가 모두 끝난 뒤 실행
- precondition: `pipeline.yaml`의 `initial_release.version`이 정식 태그 형식이고 `commit`이 40자리 SHA인지 확인
- `local-exec`로 `codepipeline/start-release.sh` 실행
  1. `aws sts get-caller-identity` 결과 계정이 파이프라인 ARN의 계정과 같은지 확인
  2. `sha256(파이프라인명:버전:커밋)`을 `client-request-token`으로 사용해 같은 요청의 중복 실행 방지
  3. `ReleaseVersion=0.1.0`, `ReleaseCommit=b6a1c4e…`로 파이프라인 시작
  4. 0.1.0은 차트가 추가되기 전 태그이므로 `--source-revisions`를 붙이지 않습니다. 그래서 **Source는 `main` HEAD**(차트, 배포 훅)를 가져옵니다.
- 실행 ID를 출력하면 **`terraform apply` 종료**

### 7단계: apply 이후 비동기 파이프라인 실행

**① Source**: `main` HEAD를 가져옵니다. 이 커밋이 `CHART_COMMIT`이 됩니다.

**② Build (`package.py`)**

1. 버전과 SHA 형식을 검증합니다. 0.1.0이 아니면 앱 커밋과 차트 커밋이 같아야 합니다.
2. `helm-charts/releases.yaml`의 서비스 목록을 읽습니다. 현재 11개: `redis-cart` + 앱 10개이며 `shoppingassistantservice`, `loadgenerator`는 주석 처리되어 있습니다.
3. 각 차트의 `values.yaml`에서 `image.source`가 `ecr`인 서비스만 빌드합니다. `redis-cart`는 `external`이라 제외됩니다.
4. 서비스별로 다음을 수행합니다.
   - ECR에 `0.1.0-<sha>` 태그가 이미 있으면 빌드하지 않고 재사용
   - `0.1.0` 태그가 다른 이미지에 붙어 있으면 중단
   - 없으면 `aws codebuild start-build --source-version <sha>`로 서비스 빌드 요청
     - 서비스 빌드(`docker-build.yaml`)는 커밋 일치를 확인하고 **arm64** 이미지를 빌드해 `<ECR>:0.1.0-<sha>`로 push합니다.
5. 15초마다 상태를 확인하며 최대 110분 기다립니다. 하나라도 실패하거나 다른 커밋으로 빌드되면 중단합니다.
6. 모든 이미지의 digest를 검증한 뒤 `ecr put-image`로 `0.1.0` 태그를 추가합니다.
7. 배포 번들을 만듭니다.
   - `charts/<서비스>/`: 차트와 `common` 라이브러리 복사, `Chart.yaml`의 `version`/`appVersion`을 0.1.0으로 변경
   - `values.yaml`에 `image.repository`/`tag`/`digest`, `sourceCommit`, `chartCommit` 기록
   - `releases.txt`, `appspec.yml`, `deploy.sh`, `target.txt`
8. 번들을 S3 아티팩트로 저장합니다. Git 원본에는 커밋하지 않습니다.

**③ Deploy** (`release.enabled = true`일 때만)

1. CodeDeploy가 `CodeDeploy=<tag_value>` 태그가 붙은 실행기 EC2에 번들을 내려받습니다.
2. `ApplicationStart` 훅에서 `deploy.sh`를 root로 실행합니다(제한 시간 2400초).
   - `aws eks update-kubeconfig`
   - 모든 차트에 `helm lint`, `helm template`로 먼저 검증
   - `releases.txt` 순서대로 `helm upgrade --install <prefix>-<서비스> --wait --atomic --timeout 10m --history-max 5`

### apply 이후 평상시 동작

| 이벤트 | 동작 |
|---|---|
| `main` 브랜치 push | 경로 필터에 맞는 서비스 CodeBuild만 실행. ECR에 빌드 ID 태그로 push. **배포는 하지 않음** |
| 정식 Git 태그 push (`git push origin refs/tags/0.1.1`) | 태그 트리거 → 파이프라인 → 해당 커밋으로 빌드, 패키징, 배포 |

---

## 4. 수정 가이드

| 바꾸려는 것 | 수정할 파일 | apply 시 영향 |
|---|---|---|
| 서비스 빌드 설정(이미지, 사양, 환경 변수, 웹훅 경로) | `codebuild/<서비스>.yaml` | 해당 CodeBuild 프로젝트/웹훅 in-place 수정 |
| 서비스 추가 | `codebuild/<서비스>.yaml` 추가(frontend.yaml 복사), `helm-charts/<서비스>/` 추가, `helm-charts/releases.yaml`에 순서 추가 | ECR, CodeBuild, 웹훅 신규 생성. `tests/cicd.tftest.hcl`의 `length(module.codebuild) == 12` 수정 필요 |
| 서비스 비활성화 | 서비스 YAML의 `enabled: false` | CodeBuild 삭제, **ECR은 유지**. 해당 서비스를 `releases.yaml`에서도 빼야 함(아래 주의사항 참고) |
| 배포 대상/순서 | `helm-charts/releases.yaml` | Terraform 변경 없음. 다음 릴리스부터 반영(Git에 커밋 필요) |
| 대상 EKS 클러스터, 네임스페이스, Helm 옵션 | `codedeploy/values.yaml`의 `eks.*` | 패키징 프로젝트 buildspec(`target.txt`) 변경, EKS Access Entry 범위 변경 |
| 배포 활성화 방식 | `codedeploy/values.yaml`의 `enabled` (`auto` / `true` / `false`) | 실행기 EC2와 Deploy 단계 생성/삭제 |
| 실행기 사양, 서브넷, Helm 버전 | `codedeploy/values.yaml`의 `runner.*` | `helm_version` 변경 시 user_data가 바뀌어 **EC2 교체** |
| 파이프라인/패키징 이름, 패키징 이미지 | `codepipeline/pipeline.yaml` | `project_name` 변경 시 파이프라인과 트리거 프로젝트(`<이름>-trigger`) 교체, `package.name` 변경 시 패키징 프로젝트 교체. 이미지/사양 변경은 in-place |
| 최초 릴리스 버전/커밋 | `codepipeline/pipeline.yaml`의 `initial_release` | **이미 실행된 경우 다시 실행되지 않음**(아래 주의사항 참고) |
| GitHub 저장소/브랜치 강제 지정 | `variable "repository"` (tfvars) | 파이프라인 소스 변경, 아티팩트 버킷 강제 생성 |

### 자주 쓰는 명령

```bash
cd terraform/main-cicd
terraform init
terraform validate
terraform test          # mock provider 기반 plan 테스트
terraform plan
terraform apply

# 특정 CodeBuild만 변경
terraform apply -target='module.codebuild["frontend"]'

# 최초 릴리스를 다시 실행해야 할 때
terraform apply -replace='terraform_data.initial_release["pipeline"]'

# 새 릴리스
git tag -a 0.1.1 -m "Release 0.1.1"
git push origin refs/tags/0.1.1
```

---

## 5. 주의사항

### 5-1. 실행 환경

> [!WARNING]
> **Windows PowerShell/cmd에서 직접 apply하면 실패할 수 있습니다.**
> `local-exec`의 기본 인터프리터가 Windows에서는 `cmd /C`인데, `start-release.sh`와 CodeBuild `on_create` 스크립트는 `/bin/sh` 문법이고 `sha256sum`을 사용합니다. **WSL, Linux, CI 러너**에서 실행하세요.

- AWS CLI가 설치되어 있어야 하고, Terraform과 **같은 AWS 계정** 자격 증명을 써야 합니다(`start-release.sh`가 계정 일치 여부를 확인).
- 실행 주체에 필요한 권한: 리소스 생성 권한 외에 `eks:ListClusters`, `codepipeline:StartPipelineExecution`, `codebuild:StartBuild`
- 서울 리전에 CodeConnections 연결 `k8s-aiops`가 미리 있어야 하고 `AVAILABLE` 상태여야 합니다.
- state 버킷 `k8s-aiops-terraform`이 미리 있어야 합니다(`use_lockfile`이므로 Terraform 1.10 이상).

### 5-2. 최초 릴리스 (`initial_release`)

- `terraform_data`에 `triggers_replace`가 없어서 **처음 생성될 때 한 번만** 실행됩니다. `version`/`commit`을 바꾸거나 파이프라인을 다시 만들어도 다시 실행되지 않습니다. 필요하면 `-replace`로 강제합니다.
- apply 성공이 배포 성공을 뜻하지 않습니다. 파이프라인 결과는 따로 확인해야 합니다.
- 실행기 EC2는 생성 직후 user_data로 에이전트를 설치합니다. 보통은 Build 단계가 길어서 문제가 없지만, 에이전트 설치가 실패하면 Deploy 단계가 실패합니다.

### 5-3. 배포 활성화(`enabled: auto`)

- 클러스터 존재 여부는 **plan 시점에 한 번만** 판단합니다. 클러스터가 없는 상태로 apply하면 실행기와 Deploy 단계 없이 S3 패키징까지만 진행됩니다. 나중에 클러스터를 만들면 main-cicd를 **다시 apply**해야 합니다.
- `enabled: true`이면 클러스터가 없을 때 plan이 실패하고, `false`이면 배포를 끕니다.

### 5-4. 코드 분석 중 발견한 확인 필요 사항

> [!CAUTION]
> 아래 항목은 현재 설정 기준으로 **배포 단계가 활성화되지 않거나 실패할 가능성**이 있습니다. apply 전에 확인하세요.

1. **EKS 클러스터 이름 불일치**
   - main-cicd(`codedeploy/values.yaml`): `${project}-${env}-${region_name}-eks-svc-cluster` → `k8s-aiops-dev-seoul-eks-svc-cluster`
   - main-infra(`eks/eks-svc-cluster-01.yaml`): `${env}-${project}-${region_name}-eks-svc-cluster-01`
   - 이름이 다르면 `auto`가 `false`로 판단되어 **배포가 영원히 꺼진 상태**가 됩니다.
   - `tests/cicd.tftest.hcl`의 `with_eks` 테스트도 `dev-k8s-aiops-ap2-eks-svc-cluster-01`을 기대하고 있어 현재 설정으로는 실패할 것으로 보입니다.
2. **실행기 서브넷 이름 불일치**
   - main-cicd: `${project}-${env}-${region_name}-sbn-ext-pub-a`
   - main-infra VPC: `${env}-${project}-${region_name}-sbn-eks-pub-a`
   - 배포가 활성화되면 `data.aws_subnet.runner` 조회가 실패합니다.
3. **main-infra와 main-cicd의 tfvars 불일치**
   - main-infra `dev.auto.tfvars`: `project = "mirae"`, `account_id = "355606404223"`
   - main-cicd `terraform.tfvars`: `project = "k8s-aiops"`, `account_id = "181438959968"`
   - 같은 계정과 같은 클러스터를 대상으로 하는지 확인이 필요합니다.
4. **CPU 아키텍처 불일치 가능성**
   - 서비스 이미지는 모두 **arm64 전용**입니다(`amazonlinux-aarch64-standard`, `TARGET_ARCH=arm64`).
   - main-infra 노드 그룹은 `t3.medium`(x86_64)입니다. 이대로면 파드가 `exec format error`로 실행되지 않습니다. ARM 노드(Graviton)를 쓰거나 빌드 아키텍처를 바꿔야 합니다.
5. **EKS 인증 모드 확인**: EKS Access Entry precondition에 따라 클러스터 인증 모드가 `API` 또는 `API_AND_CONFIG_MAP`이어야 합니다(main-infra 설정에서 명시적으로 확인 필요).

### 5-5. 리소스 수정 시 주의

- **ECR 이름 = 서비스 YAML의 `build_name`**입니다. `build_name`, `project`, `env`를 바꾸면 ECR 리포지토리가 교체 대상이 되고, `force_delete = false`라서 이미지가 있으면 **apply가 실패**합니다.
- ECR 태그는 `IMMUTABLE`입니다. 이미 쓴 버전 태그(예: `0.1.0`)는 다른 이미지에 다시 붙일 수 없으니 **릴리스 태그를 재사용하지 마세요.**
- 서비스를 `enabled: false`로 바꾸고 `releases.yaml`에는 남겨두면, `package.py`의 `projects[name]`에서 KeyError가 나 패키징이 실패합니다. 두 곳을 함께 수정하세요.
- `loadgenerator`, `shoppingassistantservice`는 `on_create: true`라서 프로젝트 생성/교체 시 바로 빌드되지만 현재 배포 목록에서는 빠져 있습니다. 불필요한 빌드 비용이 생길 수 있습니다.
- 실행기 AMI는 SSM의 **최신 AL2023**을 조회합니다. 새 AMI가 나오면 다음 apply에서 `ami` 값이 바뀌어 **실행기 EC2가 교체**될 수 있습니다. 고정이 필요하면 `ami_parameter`를 특정 버전으로 지정하거나 `ignore_changes`를 검토하세요.
- `helm_version` 등 user_data가 바뀌면 `user_data_replace_on_change = true`이므로 EC2가 교체됩니다.
- `--atomic`은 **릴리스(서비스) 단위**입니다. 중간 서비스에서 실패하면 앞서 성공한 서비스는 새 버전으로 남습니다.
- `releases.yaml`에서 뺀 서비스의 기존 Helm 릴리스는 자동 삭제되지 않습니다.
- 실행기의 EKS 권한은 `codedeploy/values.yaml`의 `eks.namespace`(기본 `default`) 범위로만 부여됩니다. 네임스페이스는 미리 만들어 두어야 합니다.

### 5-6. 보안

- `deploy.sh`는 실행기에서 **root로** 실행되고, 태그 push만으로 배포가 시작됩니다. GitHub의 태그 생성 권한, `main` push 권한, 아티팩트 S3 쓰기 권한, 파이프라인 실행 권한을 릴리스 담당자로 제한하세요.
- 실행기는 기본적으로 **퍼블릭 IP를 가진 EC2**입니다(인바운드 없음, 443 아웃바운드만). NAT가 있는 사설 서브넷이면 `public_ip: false`로 바꾸세요.

### 5-7. 비용

- 실행기 EC2(t3.micro), EBS, 퍼블릭 IPv4, CodeBuild 빌드 시간(서비스 10개 이상 동시 빌드), ECR 저장, S3 버전 관리 객체 비용이 생깁니다.

### 5-8. 삭제(destroy)

- 먼저 `terraform plan -destroy`로 범위를 확인하세요.
- ECR(`force_delete = false`)에 이미지가 남아 있거나, S3 아티팩트 버킷(버전 관리 사용, `force_destroy` 없음)에 객체 버전이나 삭제 마커가 남아 있으면 **destroy가 실패**합니다.
- 롤백에 필요한 이미지와 패키지를 보존할지 먼저 결정하세요.
