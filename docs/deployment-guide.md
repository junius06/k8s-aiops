# CI/CD 배포 가이드

## 흐름과 범위

CodePipeline V2는 인증된 CodeConnections 연결에서 지정 브랜치의 소스를 ZIP으로 받아 CodeBuild에서 `buildspec.yml`을 실행하고, 결과물을 CodeDeploy에 전달합니다. CodeDeploy는 지정된 태그와 일치하는 기존 EC2 인스턴스에 한 번에 하나씩 인플레이스 배포합니다. 실패 시 이전 성공 버전으로 자동 롤백을 시도합니다. 최초 배포 실패에는 이전 버전이 없어 롤백할 수 없습니다. S3 아티팩트는 SSE-S3로 암호화하고 버전 관리를 활성화합니다.

## 사전 준비

1. Terraform 1.5 이상과 AWS 자격 증명 및 리소스 생성 권한을 준비합니다. IAM 역할 생성 및 전달, CodeConnections 사용을 포함해야 합니다.
2. 같은 AWS 리전에 CodeConnections 연결을 생성하고 공급자 인증을 완료합니다. 연결 ARN과 `owner/repository` 형식의 저장소 이름을 준비합니다. 저장소 이름은 대소문자를 구분합니다. 연결은 이 Terraform에서 생성하지 않습니다.
3. 대상 Linux EC2 인스턴스에 CodeDeploy 에이전트를 설치하고 실행합니다. 인스턴스에 예제 변수의 키와 값에 해당하는 태그를 지정합니다. 대상 인스턴스는 CodeDeploy 및 S3 엔드포인트에 연결할 수 있어야 합니다.
4. EC2 인스턴스 프로파일에 아티팩트 버킷의 객체 읽기(`s3:GetObject`, `s3:GetObjectVersion`)와 버킷 위치 조회(`s3:GetBucketLocation`) 권한을 부여합니다. 인스턴스 및 프로파일은 이 구성에서 만들지 않습니다. 별도의 KMS 키를 사용하도록 변경한다면 복호화 권한도 필요합니다.
5. 애플리케이션 저장소 루트에 `buildspec.yml`을 두고, 빌드 결과 ZIP 루트에 `appspec.yml`과 AppSpec에서 참조하는 파일을 포함합니다. `examples/ec2-deployment/`의 내용을 저장소 루트에 복사해 기본 흐름을 시험할 수 있습니다. 예제는 `/opt/example-app`에 파일을 복사하며 웹 서버를 설치하거나 실행하지 않습니다. 실제 빌드·테스트와 서비스 재시작 명령은 애플리케이션에 맞게 작성하세요.

## 적용

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# terraform.tfvars의 버킷 이름, 연결 ARN, 저장소 및 태그를 실제 값으로 수정
terraform init
terraform fmt -check -recursive
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```

S3 버킷 이름은 전역적으로 고유해야 합니다. apply 이후 CodePipeline 콘솔에서 실행 상태와 CodeBuild 로그, CodeDeploy 배포 이벤트를 확인하세요. 저장소에 변경 사항을 푸시하여 소스 변경 감지도 확인할 수 있습니다. 최초 실행은 인스턴스 준비와 소스 파일이 완료된 뒤 진행해야 합니다.

## 상태 및 운영

기본 상태는 로컬에 저장됩니다. 팀 사용 전 별도로 준비한 암호화된 S3 백엔드와 상태 잠금을 구성하고 `terraform init -migrate-state`로 이전하세요. 상태와 tfvars에는 민감한 정보가 포함될 수 있으므로 접근을 제한하고 커밋하지 마세요. 환경별로 별도 상태, 리소스 이름, 버킷, 연결 및 계정을 사용하는 것을 권장합니다. 예제에는 수동 승인, 알림, 배포 알람, 사설 네트워크, 아티팩트 수명 주기 및 고객 관리형 KMS 키가 없습니다. 운영 요구에 맞게 추가하세요. 버전 관리 버킷에 객체가 있으면 `terraform destroy`가 버킷 삭제에 실패할 수 있으므로 보존 정책을 확인한 후 처리하세요.

## 참고 자료

- [CodeConnections 소스 작업](https://docs.aws.amazon.com/codepipeline/latest/userguide/action-reference-CodestarConnectionSource.html)
- [CodeBuild buildspec 참조](https://docs.aws.amazon.com/codebuild/latest/userguide/build-spec-ref.html)
- [CodeDeploy AppSpec 참조](https://docs.aws.amazon.com/codedeploy/latest/userguide/reference-appspec-file.html)
- [CodeDeploy EC2 인스턴스 프로파일](https://docs.aws.amazon.com/codedeploy/latest/userguide/getting-started-create-iam-instance-profile.html)
- [Terraform S3 백엔드](https://developer.hashicorp.com/terraform/language/backend/s3)
