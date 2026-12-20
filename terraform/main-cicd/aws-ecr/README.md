# CodeBuild 환경 이미지용 프라이빗 ECR

1. `backend.yaml`에서 `create: true`로 변경합니다. 파일명에서 확장자를 뺀 값이 저장소 키입니다. 파일을 복사해 저장소를 추가할 때는 repository_name도 변경합니다.
2. CodeBuild는 우선 `environment_image: managed`로 둡니다. main-cicd에서 terraform plan을 검토한 후 적용하면 terraform output ecr_repository_urls로 주소를 확인할 수 있습니다.
3. 빌드 환경에 필요한 도구가 들어 있는 이미지를 해당 주소로 push합니다. 예시 태그는 latest입니다. 저장소만 생성하면 이미지는 비어 있습니다.
4. codebuild/module01.complete.yaml에서 ec2.environment_image를 custom으로, execution_mode를 container로 지정합니다. ec2.custom.container 아래 설정은 다음과 같습니다.

```yaml
image_registry: amazon_ecr
amazon_ecr:
  selection: provisioned
  repository_key: backend
  tag: latest
```

provisioned는 SERVICE_ROLE 방식으로 이미지를 가져옵니다. 자동 역할에는 해당 저장소의 pull 권한을 추가합니다. 기존 역할은 직접 권한을 설정해야 합니다. 이미지 push 권한은 포함하지 않습니다.

기존 저장소는 selection을 repository(주소, 저장소 이름, 태그) 또는 uri(전체 이미지 URI)로 설정합니다. create가 false인 키를 provisioned에서 참조하면 계획이 실패합니다.

이미 관리 중인 저장소에서 create를 false로 변경하거나 파일을 삭제하면 저장소 삭제가 계획됩니다. force_delete는 false이므로 이미지가 남은 저장소를 강제로 삭제하지 않습니다.
