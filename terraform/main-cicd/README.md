# 기존 EC2에 배포하기

Terraform 1.5 이상과 AWS 자격 증명을 준비합니다. 이 디렉터리에서 실행하세요.

1. terraform.tfvars가 없다면 terraform.tfvars.example을 복사합니다.
2. repository.name에 소유자/저장소 이름을 입력하고 같은 리전에서 인증을 완료한 CodeConnections ARN과 브랜치를 지정합니다. url은 출력용이며 생략하면 GitHub 주소를 생성합니다.
3. 대상 Linux EC2에 CodeDeploy 에이전트를 설치하고 실행합니다. 기본 태그 키는 CodeDeploy이고 값은 project_name입니다. deployment_tag_key와 deployment_tag_value로 변경할 수 있습니다.
4. EC2 인스턴스 역할에 아티팩트 버킷의 객체 읽기 권한을 부여합니다. 버킷 이름을 미리 지정하려면 artifact_bucket_name에 전역에서 고유한 새 이름을 입력합니다.
5. 소스 브랜치에 buildspec.yml과 배포 파일이 있는지 확인합니다. 다른 빌드 파일을 쓰려면 repository.buildspec에 경로를 지정하세요. 빌드 결과 최상위에 appspec.yml이 있어야 합니다.

```sh
terraform init
terraform validate
terraform plan
```

계획과 대상 태그를 검토한 뒤 배포하려면 `terraform apply`를 실행합니다. 파이프라인 생성 시와 지정 브랜치 변경 시 배포가 시작될 수 있습니다.
