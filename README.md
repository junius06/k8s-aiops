# k8s-aiops: AWS CI/CD와 GitOps

[Online Boutique](src/README.md)의 서비스별 ARM64 이미지를 CodeBuild로 빌드하고 ECR에 저장합니다. Terraform은 CI/CD 리소스를 관리하며 EKS 클러스터는 별도로 준비합니다.

## 시작하기

[사전 준비와 입력 변수](terraform/main-cicd/README.md)를 확인한 뒤 저장소 루트에서 실행합니다.

```sh
cd terraform/main-cicd
terraform init
terraform validate
terraform test
terraform plan
```

계획을 검토한 뒤 `terraform apply`를 실행합니다. 첫 전체 적용은 기존 서비스 프로젝트에도 0.1.0 릴리스를 한 번 요청합니다. 이후 정식 Git 태그로 릴리스를 시작합니다.

## 빌드와 배포

- [서비스별 CodeBuild](terraform/main-cicd/codebuild/frontend.yaml)는 main에 푸시된 변경 경로를 기준으로 ARM64 이미지를 빌드합니다.
- 정식 Git 태그를 푸시하면 [CodePipeline](terraform/main-cicd/codepipeline/pipeline.yaml)이 같은 커밋의 앱과 [Helm 차트](helm-charts/README.md)를 묶어 릴리스합니다.
- [CodeDeploy의 EKS 실행기](terraform/main-cicd/codedeploy/README.md)를 활성화하면 EC2에서 Helm으로 자동 배포합니다. 기본 설정은 적용 시 대상 EKS를 조회합니다. 클러스터가 없으면 S3 패키징까지 진행합니다.

## CodeBuild 프로젝트 추가

[frontend.yaml](terraform/main-cicd/codebuild/frontend.yaml)을 복사해 프로젝트명, 역할명, 소스 경로와 웹훅을 수정합니다. 파일명은 Terraform 상태 키이므로 변경하거나 삭제하기 전에 계획을 확인하세요.

- Runner는 project_type을 runner_project로 설정하고 filter_groups를 비우세요. WORKFLOW_JOB_QUEUED 필터가 자동 생성됩니다.
- 운영체제와 런타임은 image로 선택합니다. EC2와 일반 Lambda를 지원합니다. Lambda MicroVM은 현재 모듈에서 지원하지 않습니다.
