# 서비스별 Helm 차트

[배포 목록](releases.yaml)은 한 번의 Git 태그 릴리스에서 배포할 서비스와 순서를 지정합니다. 각 디렉터리의 `Chart.yaml`, `values.yaml`, `templates/workload.yaml`이 하나의 독립 차트입니다. [common](common/)은 Deployment와 Service 템플릿을 공유하는 라이브러리입니다.

- 앱 네임스페이스는 `application`입니다. 예를 들어 frontend에서 장바구니를 호출할 때는 `cartservice.application.svc.cluster.local:7070`을 사용합니다.
- 기본 대상은 앱 12개와 Redis입니다. 부하 생성기는 내부 요청을 발생시킵니다. 쇼핑 도우미의 Bedrock 호출 권한과 frontend 연동은 기본적으로 꺼져 있습니다.
- 특정 서비스만 배포하려면 목록을 `services: [frontend]`처럼 지정합니다. 다른 서비스의 기존 릴리스는 유지됩니다. 이 설정은 다음 태그에도 적용됩니다.
- [frontend 설정](frontend/values.yaml)처럼 서비스별로 복제본, 리소스, 환경변수와 스케줄링을 지정합니다. 아래 예시는 `pool=web` 노드를 선택하고 해당 taint를 허용합니다. ARM64 조건은 공통으로 적용됩니다.

```yaml
replicas: 2
nodeSelector: {pool: web}
tolerations:
  - {key: workload, operator: Equal, value: frontend, effect: NoSchedule}
```

## Frontend 공개 ALB

[frontend 설정](frontend/values.yaml)의 `ingress.enabled`가 활성화되어 있어 AWS Load Balancer Controller가 인터넷 공개 ALB를 생성합니다. [GitHub Actions start](../.github/lifecycle/README.md)는 ALB 주소에 맞는 인증서를 준비하고 외부 HTTPS 443만 허용합니다. 독립적으로 차트를 설치하면 인증서 지정 전에는 HTTP 80이 기본값입니다. frontend의 ClusterIP Service 80 포트를 통해 Pod IP의 8080 포트로 전달합니다. 헬스 체크 경로는 `/_healthz`입니다.

기본값은 `kubernetes.io/role/elb` 태그가 있는 공개 서브넷을 자동 탐색하고 컨트롤러가 보안 그룹을 관리합니다. 서로 다른 가용 영역의 공개 서브넷 두 개 이상이 필요합니다. ALB 사용 요금이 발생하며 HTTP 통신은 암호화되지 않습니다. 공개가 필요 없는 환경에서는 `ingress.enabled: false`로 설정하세요.

```bash
kubectl -n application get ingress frontend
```

## 검증과 배포

저장소 루트에서 아래 명령으로 한 차트를 검증할 수 있습니다. 로컬 테스트용 이미지 값은 Git에 저장하지 않습니다.

```bash
helm dependency build --skip-refresh helm-charts/frontend
helm template online-boutique-frontend helm-charts/frontend --namespace application \
  --set image.repository=example/frontend --set-string image.tag=0.1.0
python3 -B terraform/main-cicd/tests/test_package.py
```

[CodePipeline](../terraform/main-cicd/codedeploy/README.md)이 배포 시 공통 라이브러리를 각 차트에 포함하고 ECR 이미지 태그와 digest를 주입합니다. Redis는 외부 이미지를 사용합니다. 기본 릴리스 이름은 `online-boutique-frontend` 형식입니다.

기존 통합 릴리스가 이미 설치된 환경은 동일한 이름의 Kubernetes 리소스 소유권이 충돌할 수 있습니다. 전환 전에 `helm list -A`로 확인하세요. 서비스별 이력은 `helm history online-boutique-frontend -n frontend`로 확인합니다.
