# Kiro Crew 전용 EC2

EKS와 별도로 운영하는 서울 리전 개발 환경입니다. 기존 EKS stop 작업은
Project=aiops, Environment=dev 리소스를 검사하므로 이 루트는 Project=aiops-kiro를 사용합니다.
상태는 k8s-aiops-terraform 버킷의 main-aiops/terraform.tfstate에 저장합니다.

- vpc/main.yaml로 VPC와 퍼블릭 서브넷을 정의합니다. 공통 VPC 모듈이 인터넷 게이트웨이와 기본 경로를 생성합니다.
- sg/main.csv는 인바운드 규칙 없이 HTTPS 송신만 허용합니다. GitHub는 HTTPS로 이용합니다.
- iam/role/crew.yaml은 SSM 접속용 인스턴스 프로파일을 구성합니다.
- ec2/crew.yaml은 Ubuntu 24.04 인스턴스와 고정 사설 IP, Elastic IP를 정의합니다.
  서브넷을 바꿀 때 사설 IP도 함께 조정하세요.

## 실행

Terraform 1.10 이상에서 이 디렉터리를 기준으로 실행합니다.

```sh
terraform init
terraform plan -out=crew.tfplan
terraform apply crew.tfplan
terraform output instance_ids
```

EC2 콘솔의 Session Manager로 접속합니다. Kiro Crew 설치와 인증은 별도입니다.
EC2를 중지해도 EBS 및 Elastic IP 비용이 발생합니다. 인스턴스 교체 또는 삭제 시
루트 볼륨도 삭제되므로 작업 데이터를 먼저 백업하세요.
