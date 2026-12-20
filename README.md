# k8s-aiops: AWS CI/CD Terraform

AWS CodeConnections → CodePipeline → CodeBuild → CodeDeploy → 기존 EC2 인스턴스로 이어지는 기본 구성입니다. CodeDeploy는 EC2/On-Premises 플랫폼의 인플레이스 배포를 사용합니다. EKS 배포 구성은 포함하지 않습니다.

## CI/CD 설정

`terraform/main-cicd`에서 서비스별 YAML 파일 하나당 리소스 한 세트를 생성합니다.
CodeBuild는 `build_name`, CodeDeploy와 CodePipeline은 `project_name`이 AWS 이름입니다. 같은 서비스 안에서는 서로 다른 이름을 사용하세요.

- [CodeBuild](terraform/main-cicd/codebuild/module01.complete.yaml)에서 이미지, 컴퓨팅 유형, 빌드 명령과 산출물을 설정합니다.
- [CodeDeploy](terraform/main-cicd/codedeploy/deployspec.yaml)에서 EC2 태그와 배포 전략, 롤백을 설정합니다. 기본 대상은 CodeDeploy 태그 값이 배포 프로젝트 이름인 인스턴스입니다.
- [CodePipeline](terraform/main-cicd/codepipeline/pipeline.yaml)의 build와 deploy에는 각각 확장자를 뺀 YAML 파일명을 지정합니다. 파일명은 Terraform 상태 키이므로 변경 시 계획을 확인하세요.

terraform.tfvars에 project_name, env, region을 설정하세요. CodePipeline 사용 시 repository 객체(name, branch, connection_arn)를 추가하세요.
파이프라인별로 source에 같은 필드를 지정하면 해당 설정이 우선합니다.
빌드 결과에 포함되는 [appspec.yml](examples/ec2-deployment/appspec.yml)이 Linux EC2의 설치 경로를 지정합니다.
EC2에는 CodeDeploy 에이전트와 S3 아티팩트 읽기 권한이 필요합니다.

```sh
cd terraform/main-cicd
terraform init
terraform validate
terraform plan
```

### CodeBuild 프로젝트 추가

[완성본](terraform/main-cicd/codebuild/module01.complete.yaml)을 같은 폴더에 다른 이름으로 복사하고 build_name과 repository를 변경하세요. 원본 module01.yaml처럼 enabled가 없는 파일은 생성 대상에서 제외됩니다. 모든 파일은 YAML 문법에 맞아야 합니다. enabled를 false로 변경하거나 파일을 삭제하면 기존 프로젝트도 삭제 대상이 됩니다.

- `build_name` 등에서 `${project_name}`, `${env}`, `${region}`을 사용할 수 있습니다. 셸 변수는 `$APP_ENV` 또는 `$${APP_ENV}`처럼 작성하세요.
- GitHub 직접 빌드는 해당 계정과 리전에 GitHub 인증과 웹훅 생성 권한이 필요합니다. 예시 저장소 주소를 확인하세요. 기본 이벤트는 main 브랜치 PUSH입니다.
- Runner는 project_type을 runner_project로 설정하고 filter_groups를 비우세요. WORKFLOW_JOB_QUEUED 필터가 자동 생성됩니다.
- 운영체제와 런타임은 image로 선택합니다. EC2와 일반 Lambda를 지원합니다. Lambda MicroVM은 현재 모듈에서 지원하지 않습니다.
- 자동 IAM 역할은 프로젝트 로그와 필요 시 공용 아티팩트 버킷에만 접근합니다. 외부 리소스에 접근할 때는 권한이 있는 service_role ARN을 지정하세요.
- repository를 설정하면 [파이프라인용 빌드](terraform/main-cicd/codebuild/buildspec.yaml)도 생성됩니다. 기존 환경에서 repository를 제거하면 파이프라인과 해당 빌드가 삭제 대상이 됩니다. S3와 CodeDeploy는 별도로 관리합니다.

Terraform 1.7 이상에서 `terraform test`로 AWS 모의 계획을 확인할 수 있습니다. AWS 프로바이더 6.x 업그레이드와 기존 상태의 변경 사항은 적용 전에 plan으로 검토하세요.
