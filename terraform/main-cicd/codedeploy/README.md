# Git 태그에서 EKS까지

이 저장소는 CodeDeploy의 Server 플랫폼을 사용합니다. [CodeDeploy 지원 대상](https://docs.aws.amazon.com/codedeploy/latest/userguide/welcome.html)에 EKS가 없으므로 전용 EC2 한 대에서 [AppSpec](appspec.yml)이 [Helm 배포 스크립트](deploy.sh)를 실행합니다. 워커 노드에는 에이전트를 설치하지 않습니다.

## 차트와 이미지 버전

[서비스별 차트](../../../helm-charts/README.md)는 앱과 같은 Git 저장소에 보관합니다. [releases.yaml](../../../helm-charts/releases.yaml)에 이름을 지정한 서비스만 순서대로 배포합니다. 각 Helm 릴리스 이름은 `<release_prefix>-<서비스명>`입니다.

1. [태그 웹훅](../codebuild/buildspec/release-trigger.yaml)이 정식 Git 태그와 커밋 SHA로 파이프라인을 한 번 시작합니다. GitHub에서 태그 생성·변경 권한을 릴리스 담당자로 제한하세요.
2. [패키징 프로젝트](../codepipeline/package.py)가 배포 목록에서 ECR 서비스를 찾아 같은 SHA로 빌드를 요청합니다. 외부 이미지와 목록에 없는 서비스는 제외합니다. 성공한 `버전-SHA` 이미지는 재시도 시 재사용합니다.
3. 모든 이미지가 준비되면 ECR에 `0.1.1` 같은 버전 태그를 추가하고, **배포 패키지 안의** `charts/<서비스명>/values.yaml`에 서비스별 repository, tag, digest를 기록합니다. 컨테이너는 `저장소:버전@sha256:…`으로 고정됩니다. Git 원본에는 자동 커밋하지 않습니다.
4. CodePipeline이 차트, AppSpec, deploy.sh, target.txt를 S3에 보관합니다. 실행기를 켜면 CodeDeploy가 모든 차트를 먼저 검증하고 서비스마다 `helm upgrade --install --wait --atomic`을 실행합니다. `--atomic`은 해당 릴리스 단위로 동작하므로 앞서 성공한 서비스는 별도로 확인하세요. 배포 실패 시 이전 성공 리비전과 이미지를 보존해야 롤백할 수 있습니다.

## 최초 설정

- EKS에 ARM64 노드, private endpoint, API 또는 API_AND_CONFIG_MAP 인증, ECR 및 Redis 이미지 다운로드 경로가 필요합니다. [실행기 설정](values.yaml)에서 클러스터와 기존 네임스페이스를 확인하세요. 전용 네임스페이스 사용을 권장합니다.
- 실행기 서브넷에는 HTTPS 외부 통신이 필요합니다. 기본 설정은 인바운드가 없는 퍼블릭 EC2입니다. NAT를 사용하는 사설 서브넷은 `public_ip: false`로 설정하세요. EC2와 EBS, 공인 IP, 빌드 및 저장 비용이 발생합니다.
- [values.yaml](values.yaml)의 최상단 `enabled`를 `true`로 변경하고 [Terraform 계획과 적용](../README.md)을 진행합니다. 기본값 `false`에서는 앱과 배포 그룹은 생성하지만 실행기와 Deploy 단계는 생성하지 않습니다. EC2의 초기화와 CodeDeploy 에이전트 기동이 끝난 뒤 릴리스하세요.
- GitHub 저장소에 차트와 배포 훅이 반영돼 있어야 합니다. 태그의 배포 스크립트는 실행기에서 root로 실행되므로 소스 변경, 태그, 파이프라인 실행 및 S3 쓰기 권한을 제한하세요.

## 릴리스

저장소 루트에서 검토한 커밋에 새 태그를 붙입니다. 이미 공개한 태그는 재사용하지 마세요.

```bash
git tag -a 0.1.1 -m "Release 0.1.1"
git push origin refs/tags/0.1.1
```

**기존 0.1.0만 예외**입니다. 이 태그는 차트와 웹훅보다 먼저 생성됐습니다. 새 차트를 main에 반영한 뒤 아래 명령을 한 번 실행하면 앱 소스는 기존 태그, 차트와 훅은 현재 main에서 가져옵니다. 실제 빌드가 시작되고 실행기가 켜져 있으면 자동 배포됩니다.

```bash
set -eu
git fetch origin refs/tags/0.1.0:refs/tags/0.1.0
commit=$(git rev-parse 'refs/tags/0.1.0^{commit}')
aws codepipeline start-pipeline-execution --region ap-northeast-2 \
  --name k8s-aiops-dev-release \
  --variables name=ReleaseVersion,value=0.1.0 "name=ReleaseCommit,value=$commit"
```

이후 버전은 앱과 차트의 커밋이 다르면 패키징이 중단됩니다. 배포 확인에는 대상 클러스터의 올바른 kubectl 컨텍스트와 네임스페이스를 사용하세요.

```bash
helm status online-boutique-frontend -n default
kubectl -n default get deployments,services
kubectl -n default port-forward svc/frontend 8080:80
```
