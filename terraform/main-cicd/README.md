# 1. Code Build
## 1.1. 동작 방식
```text
terraform.tfvars
       ↓
codebuild/*.yaml
       ↓
main-codebuild.tf
  fileset → templatefile → yamldecode
       ↓
modules/codebuild
       ↓
AWS CodeBuild 프로젝트 생성
```

## 1.2. yaml 설정
| 구분        | 지원 설정 |
|-------------|--------------------------------------------------|
| Project     | 이름, 설명, 유형, 공개 여부, 배지, 동시 빌드 제한, 태그 |
| Source      | 기본 소스, 추가 소스, 브랜치, Git clone depth, 서브모듈 |
| Webhook     | 이벤트, 필터 그룹, 승인 정책, 수동 생성 |
| Environment | EC2, Lambda, 아키텍처, 이미지, 컴퓨팅 사양 |
| Auth        | IAM 역할 자동 생성 또는 기존 역할 사용 |
| Variables   | 일반 변수, Parameter Store, Secrets Manager |
| Network     | VPC, Subnet, Security Group |
| Buildspec   | 인라인 YAML 또는 저장소 파일 경로 |
| Artifacts   | S3, CodePipeline, 아티팩트 없음 |
| Cache       | Local, S3 |
| Logs        | CloudWatch, S3, 보존 기간 |