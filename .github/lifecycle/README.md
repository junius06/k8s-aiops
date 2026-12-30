# EKS 개발 환경 시작과 종료

GitHub Actions에서 [start](../workflows/start.yml) 또는 [stop](../workflows/stop.yml)을 선택하고 `main` 브랜치의 **Run workflow**를 누릅니다. 브랜치 아래 **Terraform root module**에서 실행 범위를 선택합니다. 두 작업은 [공통 액션](action.yml)을 사용하며 동시에 실행되지 않습니다. 기존과 같이 `main` 브랜치에서만 실행합니다.

| 선택 | start | stop |
| --- | --- | --- |
| `all` (기본값) | 인프라, 컨트롤러, CI/CD, 앱 배포, KEDA와 HTTPS 검증을 순서대로 수행 | 모든 루트와 앱을 정리하고 전체 잔여 리소스를 검사 |
| `main-infra` | 인프라 적용 및 EKS 준비 확인 | 하위 루트가 비었는지 확인한 후 인프라 삭제 |
| `main-addons` | 컨트롤러와 네임스페이스 적용. 대상 Deployment가 모두 있으면 KEDA ScaledObject도 적용 | CI/CD 상태, 앱 릴리스 또는 클러스터 로드 밸런서가 남아 있으면 중단. 그 외에는 애드온과 관리 대상 네임스페이스 삭제 |
| `main-cicd` | CI/CD 적용, 태그 기반 앱 배포, 롤아웃 및 HTTPS 확인 | 파이프라인 종료 대기, 앱 Helm 릴리스와 관리 인증서 정리, 관리 대상 저장소 비우기 및 CI/CD 삭제 |

단독 실행은 선택한 루트에만 Terraform 변경을 적용합니다. 처음부터 따로 구성하려면 `main-infra` → `main-addons` → `main-cicd` → `main-addons` 순서로 실행하세요. 마지막 실행은 앱 설치 전에 보류했던 KEDA 설정을 적용합니다. 단독 삭제 순서는 `main-cicd` → `main-addons` → `main-infra`입니다. 전체 태그 검사는 `stop / all`에서만 실행합니다.

## stop 모의 실행과 상태 복구

`stop`의 **모의 실행**(`dry_run`)은 기본으로 켜져 있습니다. 체크한 상태에서 `all`을 선택하면 S3에서 관리하는 리소스 수와 EKS 및 Helm 상태를 대조하고, 비어 있지 않은 루트에 `terraform plan -destroy -lock=false`를 실행합니다. 변경 명령을 실행하지 않으므로 실제 삭제 권한과 삭제 시점의 종속성까지 검증하지는 않습니다. 로컬 Terraform 작업이 끝난 뒤 확인하세요. 실제 종료 시에만 체크를 해제하세요.

실제 클러스터 또는 애드온이 S3 상태에서 누락됐다는 메시지가 나오면 전체 삭제와 새 배포를 중단하고 원래 배포한 환경에서 확인합니다.

1. 기존에 로컬 백엔드를 사용했던 컴퓨터에서 변경 전 설정과 원본 상태를 안전한 별도 위치에 백업합니다. 상태 파일은 커밋하지 않습니다. `main-infra`와 `main-addons`에서 각각 `terraform workspace show`와 `terraform state list`로 원본 상태와 대상 리소스를 확인합니다.
2. 해당 상태가 현재 AWS 계정과 클러스터에 대응하는지 확인합니다. S3에서 같은 키에 관리 리소스가 이미 존재하면 자동으로 합치거나 덮어쓰지 마세요. 이전 클러스터의 S3 버전도 그대로 복구하지 마세요.
3. 대상 S3 키에 관리 리소스가 없고 로컬 원본이 확인된 경우, 변경된 S3 백엔드 설정을 받은 후 **원래 배포한 컴퓨터와 작업 폴더**에서 루트별로 `terraform init -migrate-state`를 실행합니다. 원본과 대상이 맞는지 확인한 뒤 복사 여부를 결정합니다. `-reconfigure`나 강제 복사는 사용하지 않습니다.
4. 각 루트에서 `terraform state list`와 `terraform plan`으로 이름, ID, 예기치 않은 재생성 여부를 확인합니다. 특히 SNS 모듈은 원래 배포한 모듈의 리소스 주소와 대조합니다. 기존 S3 상태가 있는 `main-cicd`는 이관하지 않습니다.
5. `stop / all` 모의 실행으로 다시 확인합니다. 원본 상태를 찾을 수 없다면 실제 리소스의 소유권과 Terraform 주소를 확인하고 별도로 가져와야 합니다.

## 기존 개발 환경 사용

Actions는 기존 개발 환경과 같은 프로젝트 이름 및 Terraform state를 사용합니다. **stop / all은 이 state에 기록된 리소스를 destroy하므로 기존 개발 환경 전체가 삭제됩니다.**

| 구분 | S3 버킷 `k8s-aiops-terraform` 안의 키 |
| --- | --- |
| Terraform state 키 | `main-infra/terraform.tfstate`, `main-addons/terraform.tfstate`, `main-cicd/terraform.tfstate` |

전체 실행 기준으로 최초 실행이나 `stop` 이후에는 S3에 state 파일이 없거나 비어 있어도 `start`가 `main-infra`부터 순서대로 apply를 실행합니다. Terraform은 결과를 위 state 키에 기록합니다. 기존 리소스가 남아 있고 state가 로컬에만 있다면 중복 생성을 피하기 위해 먼저 S3로 마이그레이션하세요.

## 처음 한 번 준비할 항목

1. [dev.auto.tfvars](../../terraform/main-infra/dev.auto.tfvars)의 AWS 계정과 서울 리전, 기존 S3 버킷 소유 계정이 일치해야 합니다. 버킷 버전 관리를 활성화하고 세 상태 키에 만료 규칙이 적용되지 않는지 확인합니다.
2. GitHub 저장소에 `dev` Environment를 만들고 배포 브랜치를 `main`으로 제한합니다. Environment 변수 `AWS_ACCOUNT_ID`와 `AWS_REGION`을 등록합니다. GitHub OIDC 역할 신뢰 정책은 실제 토큰의 `aud`와 `sub`를 허용해야 합니다. 역할의 최대 세션은 1시간 이상이어야 합니다.
3. 해당 역할에 세 Terraform 루트의 리소스 생성·조회·삭제, 필요한 역할 전달, EKS 조회와 CodePipeline 실행·조회, tag:GetResources, ELB 조회, ECR 이미지 및 S3 객체 버전 조회·삭제 권한을 부여합니다. S3 백엔드는 버킷 목록·버전 관리 상태 조회, 전용 키 읽기·쓰기, 잠금 파일 읽기·쓰기·삭제 권한이 필요합니다. 상태 객체 삭제 권한은 필요하지 않습니다. 워크플로의 세션 정책은 역할에 이미 부여된 권한을 제한합니다.
4. 서울 리전에 GitHub 저장소 접근이 승인된 `k8s-aiops` CodeConnections 연결이 필요합니다. EKS 클러스터 생성자 권한으로 kubectl과 Helm을 실행하므로 시작과 종료에 동일한 IAM 역할을 유지합니다.
5. 워크플로와 스크립트를 기본 브랜치에 반영합니다. 배포할 코드에는 `0.2.0` 이상 정식 Git 태그를 사용합니다. 새 소스 변경은 새 태그를 붙여야 릴리스에 포함됩니다.

## 실행 동작

[prepare.py](prepare.py)가 실행기 임시 경로에 세 루트와 모듈을 복사합니다. 세 루트에 기존 개발 설정과 프로젝트 이름을 사용합니다. 작업 복사본에서는 `eks-svc-cluster-01.yaml`의 노드 그룹 크기와 인스턴스 타입을 그대로 사용하고, EKS 버전에 맞는 AL2023 AMI만 자동 선택합니다. 기본 노드 그룹의 Karpenter 전용 테인트는 유지하고 EKS에 애드온 버전 선택을 맡깁니다. CodeDeploy 실행기는 첫 번째 EKS 공개 서브넷에 배치됩니다.

- **start** — 인프라 적용 후 클러스터, 관리형 노드 그룹, 애드온, Kubernetes 노드와 CoreDNS를 확인합니다. 이후 main-addons에서 `application` 네임스페이스와 3단계까지의 컨트롤러를 먼저 준비합니다. AWS Load Balancer Controller가 준비되면 main-cicd를 적용합니다. 그 후 [run.py](run.py)가 CodePipeline을 직접 한 번 시작하고 해당 실행 ID의 성공과 Helm 릴리스 및 Deployment 롤아웃을 확인합니다. KEDA 웹훅이 대상 Deployment를 확인할 수 있도록 이때 main-addons 전체를 적용해 ScaledObject와 simple-nginx를 설치합니다. application 네임스페이스의 frontend Ingress 주소로 외부 HTTPS 응답을 확인하고 URL을 출력합니다. Terraform의 중복 초기 실행은 임시 복사본에서 끕니다.
- **기존 환경 이전** — 처음에는 `start`를 실행하세요. main-cicd 상태의 네임스페이스 UID가 클러스터와 같으면 main-addons에 가져오고, 이후 main-cicd는 실제 객체를 삭제하지 않고 기존 상태 기록을 해제합니다. UID가 다르면 중단합니다. 수동 실행 시에는 같은 백엔드와 클러스터를 확인한 뒤 기존 객체를 main-addons에서 `terraform import kubernetes_namespace_v1.application application`으로 먼저 등록하고 main-addons → main-cicd 순서로 적용하세요. 이미 등록된 객체는 다시 가져올 필요가 없습니다.
- **배포 버전** — 실행 커밋에서 도달 가능한 가장 높은 정식 버전 태그를 사용합니다. 앱과 Helm 차트는 항상 같은 커밋에서 가져옵니다.
- **stop** — 진행 중이거나 대기 중인 파이프라인이 모두 종료될 때까지 20초 간격으로 최대 15분간 확인합니다. 앱 Helm 릴리스 삭제 명령이 끝나면 릴리스와 관련 Kubernetes 리소스가 사라졌는지 5초 간격으로 최대 5분간 확인합니다. 제한 시간을 넘기면 남은 항목을 기록하고 인프라 삭제 전에 중단합니다. 이후 ALB 삭제를 기다린 후 관리 대상 자체 서명 인증서를 삭제합니다. ECR과 아티팩트 버킷을 비운 후 main-cicd → main-addons → main-infra 순으로 `terraform destroy -auto-approve`를 실행합니다. main-addons는 KEDA ScaledObject 제거 후 전용 `application` 네임스페이스를 삭제합니다. 세 상태의 관리 리소스, 클러스터 ALB와 프로젝트·환경 태그로 조회되는 AWS 리소스를 출력합니다. 상태 밖의 태그 없는 리소스는 이 검사에서 누락될 수 있습니다. 중간 단계가 실패하면 다음 삭제 단계로 넘어가지 않습니다.

### 프런트엔드 접속

GitHub Actions 실행 역할에는 [기본 정책](dev-aiops-githubActions-role.json)과 [ACM 정책](frontend-acm-policy.json)이 필요합니다. Terraform이 대상 그룹을 만들고 AWS Load Balancer Controller가 ALB와 Pod를 연결합니다. 기존 0.2.0 태그에도 현재 Ingress 템플릿을 적용합니다. ALB 보안 그룹은 처음부터 외부 TCP 443만 허용합니다. ALB에서 TLS를 종료하고 Pod에는 HTTP 8080으로 전달합니다.

1. 기본 설정에서는 최초 Ingress가 외부에서 접근할 수 없는 80 리스너로 ALB 주소를 확보합니다. 실행기가 DNS 이름을 확인한 뒤 OpenSSL로 해당 주소 전용 RSA 2048 인증서를 만들어 서울 리전 ACM에 가져옵니다. 개인 키는 임시 디렉터리에서만 사용하며 Terraform 상태에 저장하지 않습니다.
2. 인증서 유효기간은 365일입니다. 같은 주소에서 30일 넘게 남은 인증서는 재사용하며, 만료가 가까워지면 다음 `start`에서 교체합니다. 상시 갱신 작업은 없습니다. Helm 업그레이드는 기존 Ingress의 인증서 연결을 유지합니다.
3. `start`는 HTTPS 443 리스너만 남은 것을 확인하고 ACM에서 받은 공개 인증서로 HTTPS를 검증합니다. 브라우저에서 자체 서명 경고가 표시될 수 있습니다. 실행 로그에서 SHA-256 지문을 확인하고 GitHub Actions 요약에서 최신 접속 주소를 확인하세요.
4. `stop`은 ALB 삭제 후 태그 네 개(`Project=aiops`, `Environment=dev`, `Name=dev-aiops-frontend-self-signed`, `ManagedBy=eks-lifecycle`)와 인증서 유형, 주체, DNS 이름이 일치하는 인증서만 정리합니다. 다른 곳에 연결된 인증서는 삭제하지 않습니다. 재생성 후에는 DNS 주소와 인증서가 바뀔 수 있습니다.

직접 관리하는 공인 인증서로 전환하려면 GitHub dev 환경에 `FRONTEND_CERTIFICATE_ARN`과 `FRONTEND_HOST`를 함께 설정하고 도메인 DNS를 ALB에 연결합니다. 자체 서명 자동화에는 두 값을 비워 둡니다.

### 아티팩트 버킷

main-cicd의 CodePipeline/CodeBuild 아티팩트 버킷은 `k8s-aiops-artifacts`입니다. `start`는 버킷이 없으면 생성하고, main-cicd 상태에서 이미 관리 중이면 계속 관리합니다. 상태에 없는 기존 버킷은 계정과 서울 리전을 확인한 뒤 참조만 합니다. 이 경우 버전 관리, 암호화, 퍼블릭 액세스 차단 설정은 기존 값을 유지하며 `stop`도 버킷과 객체를 삭제하지 않습니다.

**종료하면 기존 ECR 이미지와 배포 아티팩트 버킷의 모든 버전도 삭제됩니다.** 상태 버킷은 삭제 범위에서 제외됩니다. 종료 중에는 별도 Git 태그 배포나 수동 파이프라인 실행을 피하세요. `application` 네임스페이스에는 별도 워크로드를 배포하지 마세요.

로컬에서 `python3 -B -m unittest discover -s .github/lifecycle`로 AWS 접속 없이 실행 순서와 오류 처리를 검사할 수 있습니다.
