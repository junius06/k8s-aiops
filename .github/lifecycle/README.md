# EKS 개발 환경 시작과 종료

GitHub Actions에서 [start](../workflows/start.yml) 또는 [stop](../workflows/stop.yml)을 선택하고 `main` 브랜치의 **Run workflow**를 누릅니다. 두 작업은 [공통 워크플로](../workflows/eks-lifecycle.yml)를 사용하며 동시에 실행되지 않습니다.

## 기존 환경과 분리

기존 S3 상태를 보존하기 위해 Actions가 관리하는 개발 환경을 분리했습니다. 기존 환경이 실행 중이면 두 환경의 비용이 함께 발생할 수 있습니다. **stop은 Actions가 생성한 환경에만 적용됩니다.**

| 구분 | S3 버킷 `k8s-aiops-terraform` 안의 키 |
| --- | --- |
| 기존 환경 · Actions 세션 접근 금지 | `main-infra/terraform.tfstate`, `main-addons/terraform.tfstate`, `main-cicd/terraform.tfstate` |
| Actions 전용 · Terraform이 갱신 | `actions/dev/main-infra/terraform.tfstate`, `actions/dev/main-addons/terraform.tfstate`, `actions/dev/main-cicd/terraform.tfstate` |

Terraform이 apply와 destroy 결과를 전용 키에 기록합니다. 종료 후에도 빈 상태와 이전 S3 버전을 남깁니다. 잠금에 쓰는 `.tflock`은 작업이 끝나면 Terraform이 해제합니다. 기존 키를 복사하거나 마이그레이션하지 않습니다. 운영 중에는 전용 키와 프로젝트 이름을 변경하지 마세요.

## 처음 한 번 준비할 항목

1. [dev.auto.tfvars](../../terraform/main-infra/dev.auto.tfvars)의 AWS 계정과 서울 리전, 기존 S3 버킷 소유 계정이 일치해야 합니다. 버킷 버전 관리를 활성화하고 세 전용 상태 키에 만료 규칙이 적용되지 않는지 확인합니다.
2. GitHub 저장소에 `eks-dev` Environment를 만들고 배포 브랜치를 `main`으로 제한합니다. Environment 변수 `AWS_ROLE_ARN`에 GitHub OIDC용 IAM 역할 ARN을 등록합니다. 역할 신뢰 정책은 `aud=sts.amazonaws.com`, `sub=repo:junius06/k8s-aiops:environment:eks-dev`로 제한합니다. 포크라면 저장소 이름을 조정합니다. 역할의 최대 세션은 4시간 이상이어야 합니다.
3. 해당 역할에 세 Terraform 루트의 리소스 생성·조회·삭제, 필요한 역할 전달, EKS 조회와 CodePipeline 실행·조회, tag:GetResources, ELB 조회, ECR 이미지 및 S3 객체 버전 조회·삭제 권한을 부여합니다. S3 백엔드는 버킷 목록·버전 관리 상태 조회, 전용 키 읽기·쓰기, 잠금 파일 읽기·쓰기·삭제 권한이 필요합니다. 상태 객체 삭제 권한은 필요하지 않습니다. 워크플로의 세션 정책은 역할에 이미 부여된 권한을 제한합니다.
4. 서울 리전에 GitHub 저장소 접근이 승인된 `k8s-aiops` CodeConnections 연결이 필요합니다. EKS 클러스터 생성자 권한으로 kubectl과 Helm을 실행하므로 시작과 종료에 동일한 IAM 역할을 유지합니다.
5. 워크플로와 스크립트를 기본 브랜치에 반영합니다. 배포할 코드에는 `0.1.0` 이상 정식 Git 태그를 사용합니다. 새 소스 변경은 새 태그를 붙여야 릴리스에 포함됩니다.

## 실행 동작

[prepare.py](prepare.py)가 실행기 임시 경로에 세 루트와 모듈을 복사합니다. 세 루트에 같은 개발 설정을 사용하고 프로젝트 이름 앞에 `gha-`를 붙입니다. 작업 복사본에서만 ARM64 이미지용 `t4g.large` 노드 2대와 EKS 버전에 맞는 AL2023 AMI를 선택합니다. 기본 노드 그룹의 Karpenter 전용 테인트를 제거하고 EKS에 애드온 버전 선택을 맡깁니다. CodeDeploy 실행기는 첫 번째 EKS 공개 서브넷에 배치됩니다.

- **start** — 인프라 적용 후 클러스터, 관리형 노드 그룹, 애드온, Kubernetes 노드와 CoreDNS를 확인합니다. 이후 main-addons를 적용하고 AWS Load Balancer Controller가 준비되면 main-cicd를 적용합니다. 그 후 [run.py](run.py)가 CodePipeline을 직접 한 번 시작하고 해당 실행 ID의 성공과 Helm 릴리스 및 Deployment 롤아웃을 확인합니다. application 네임스페이스의 frontend Ingress 주소로 외부 HTTP 응답을 확인하고 URL을 출력합니다. Terraform의 중복 초기 실행은 임시 복사본에서 끕니다.
- **배포 버전** — 실행 커밋에서 도달 가능한 가장 높은 정식 버전 태그를 사용합니다. 기존 `0.1.0`은 차트가 없어 실행 커밋의 차트와 태그의 소스를 조합합니다. 이후 버전은 태그 커밋의 소스와 차트를 함께 사용합니다.
- **stop** — 진행 중인 파이프라인이 있으면 중단합니다. Helm 릴리스와 전용 `application` 네임스페이스 전체를 삭제하고 ALB 삭제를 기다립니다. ECR과 아티팩트 버킷을 비운 후 main-cicd → main-addons → main-infra 순으로 `terraform destroy -auto-approve`를 실행합니다. 세 상태의 관리 리소스, 클러스터 ALB와 프로젝트·환경 태그로 조회되는 AWS 리소스를 출력합니다. 상태 밖의 태그 없는 리소스는 이 검사에서 누락될 수 있습니다. 중간 단계가 실패하면 다음 삭제 단계로 넘어가지 않습니다.

**종료하면 전용 ECR 이미지와 배포 아티팩트 버킷의 모든 버전도 삭제됩니다.** 상태 버킷은 삭제 범위에서 제외됩니다. 종료 중에는 별도 Git 태그 배포나 수동 파이프라인 실행을 피하세요. 전용 네임스페이스에는 별도 워크로드를 배포하지 마세요.

로컬에서 `python3 -B -m unittest discover -s .github/lifecycle`로 AWS 접속 없이 실행 순서와 오류 처리를 검사할 수 있습니다.
