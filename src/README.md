# Online Boutique 마이크로서비스

Google Cloud의 전자상거래 데모 **Online Boutique**를 `k8s-aiops`에서 빌드하고 테스트하기 위해 가져온 소스 코드입니다. 사용자가 상품을 탐색하고 장바구니에 담아 주문하는 과정을 여러 서비스가 나누어 처리합니다. 기본 설정에서 결제, 배송, 주문 확인 메일 발송은 모의로 동작합니다.

## 원본 및 라이선스

- [Origin Code · GoogleCloudPlatform/microservices-demo/src](https://github.com/GoogleCloudPlatform/microservices-demo/tree/main/src)
- [가져온 시점의 소스 · 커밋 `a90a1c8`](https://github.com/GoogleCloudPlatform/microservices-demo/tree/a90a1c8ae12a847ede134c2c2731e7af721cd437/src)
- [원본 프로젝트 문서](https://github.com/GoogleCloudPlatform/microservices-demo/blob/a90a1c8ae12a847ede134c2c2731e7af721cd437/README.md) · [Apache License 2.0](./LICENSE)

## 서비스 구성

각 서비스 이름을 클릭하면 해당 소스 디렉터리로 이동합니다.

| 서비스 | 언어 및 도구 | 역할 |
| --- | --- | --- |
| [frontend](./frontend/) | Go | 웹 요청을 받고 방문자별 세션을 생성합니다. 여러 서비스의 응답을 모아 상품, 장바구니, 주문 화면을 구성합니다. |
| [productcatalogservice](./productcatalogservice/) | Go | JSON 상품 데이터에서 목록, 상세 정보, 검색 결과를 제공합니다. |
| [currencyservice](./currencyservice/) | JavaScript · Node.js | 상품 가격과 주문 금액을 사용자가 선택한 통화로 환산합니다. |
| [cartservice](./cartservice/) | C# · .NET | 사용자별 장바구니를 관리합니다. 기본 배포 구성에서는 Redis에 상품과 수량을 저장합니다. |
| [checkoutservice](./checkoutservice/) | Go | 장바구니와 상품 정보를 조회해 총액을 계산하고 결제, 배송, 주문 확인 메일 요청을 순서대로 처리합니다. |
| [paymentservice](./paymentservice/) | JavaScript · Node.js | 카드 결제를 시뮬레이션하고 거래 ID를 반환합니다. |
| [shippingservice](./shippingservice/) | Go | 예상 배송비를 계산하고 모의 배송 요청에 운송장 번호를 반환합니다. |
| [emailservice](./emailservice/) | Python | 주문 내역으로 확인 메일을 만들고 발송 과정을 시뮬레이션합니다. |
| [recommendationservice](./recommendationservice/) | Python | 상품 목록에서 요청에 포함된 상품을 제외한 뒤 무작위로 추천 상품을 고릅니다. |
| [adservice](./adservice/) | Java | 페이지의 문맥 키워드에 맞는 텍스트 광고를 제공합니다. |
| [shoppingassistantservice](./shoppingassistantservice/) | Python · Flask | Amazon Bedrock으로 상품 목록과 사용자의 질문·이미지를 분석해 상품을 추천합니다. |
| [loadgenerator](./loadgenerator/) | Python · Locust | 상품 탐색, 장바구니 추가, 주문 등 사용자 행동을 재현해 웹 서비스에 부하를 발생시킵니다. |

## 주문 요청 흐름

아래 그림은 주문을 제출했을 때의 주요 호출을 보여 줍니다. 주문이 지연되면 `checkoutservice`에서 어느 하위 서비스의 응답을 기다리는지 확인할 수 있습니다.

```mermaid
flowchart LR
    user[사용자] --> frontend
    loadgenerator --> frontend
    frontend -->|주문 제출| checkoutservice
    checkoutservice -->|장바구니 조회 및 비우기| cartservice
    cartservice --> Redis[(Redis)]
    checkoutservice -->|상품 가격 조회| productcatalogservice
    checkoutservice -->|통화 환산| currencyservice
    checkoutservice -->|결제 요청| paymentservice
    checkoutservice -->|배송비 조회 및 배송 요청| shippingservice
    checkoutservice -->|주문 확인 메일| emailservice
```

## Docker 빌드와 실행 시 참고 사항

12개 서비스 각각에 Dockerfile이 있습니다. 저장소 루트에서 빌드할 때는 대부분 `src/<서비스명>`을 빌드 컨텍스트로 사용합니다. **cartservice는 한 단계 아래인 `src/cartservice/src`를 사용합니다.**

```bash
docker build -t frontend:local src/frontend
docker build -t cartservice:local src/cartservice/src
```

- 서비스별 빌드 경로는 [원본 skaffold.yaml](https://github.com/GoogleCloudPlatform/microservices-demo/blob/a90a1c8ae12a847ede134c2c2731e7af721cd437/skaffold.yaml)에서 확인할 수 있습니다.
- [loadgenerator](./loadgenerator/)는 실제 주문 요청을 반복해서 보냅니다. 부하 테스트 전에 대상 환경을 확인하세요.

## EKS에서 AWS 연동하기

기본 배포는 로컬 상품 JSON, 클러스터 내부 Redis, 모의 이메일을 사용합니다. GCP 계정이나 DB 비밀번호가 필요하지 않습니다. 각 서비스의 설정은 [helm-charts](../helm-charts/) 아래 서비스별 `values.yaml`의 `env`에 있습니다.

| 서비스 | AWS 연동 방법 |
| --- | --- |
| shoppingassistantservice | [releases.yaml](../helm-charts/releases.yaml)에서 주석을 해제하고 frontend의 `ENABLE_ASSISTANT`를 `'true'`로 변경합니다. frontend가 카탈로그 전체와 질문, 선택한 JPEG·PNG 이미지를 전달합니다. 작은 데모 카탈로그에 맞춘 방식으로 상품 수가 늘면 입력 토큰과 비용이 증가합니다. |
| productcatalogservice | 기존 S3 버킷에 [products.json](./productcatalogservice/products.json) 형식으로 업로드하고 `CATALOG_S3_BUCKET`, `CATALOG_S3_KEY`를 지정합니다. 변경한 상품은 Pod 재시작 시 읽습니다. S3를 지정한 상태에서 읽기에 실패하면 시작이 중단됩니다. |
| cartservice | ElastiCache for Valkey 또는 Redis OSS를 사용하려면 `REDIS_ADDR`를 접속 문자열로 변경합니다. 예시는 `endpoint:6379,ssl=True,abortConnect=False`입니다. 네트워크 접근을 허용하고 인증 정보는 별도 Secret으로 주입하세요. 외부 캐시로 전환한 뒤에는 redis-cart 릴리스를 제외할 수 있습니다. |
| emailservice | `SES_FROM_ADDRESS`에 해당 리전의 SES에서 검증한 발신 주소를 지정하면 실제로 발송합니다. 부하 테스트 시 비워 두세요. |

### 권한과 배포 순서

1. EKS Pod Identity Agent가 실행 중인지 확인합니다. [codedeploy/values.yaml](../terraform/main-cicd/codedeploy/values.yaml)의 `workloads`에서 사용할 서비스만 활성화하고 S3 객체 또는 SES 발신자 ARN을 지정합니다. Helm 서비스 계정 이름과 서비스 키가 같아야 합니다.
2. [main-workloads.tf](../terraform/main-cicd/main-workloads.tf)는 대상 클러스터가 있고 배포가 활성화된 경우에 서비스별 역할과 Pod Identity 연결을 생성합니다. `main-cicd`에서 Terraform 변경을 적용한 뒤 새 릴리스를 배포합니다. 기존 Pod에 권한만 연결했다면 Pod를 재시작합니다.
3. 기본 Bedrock 모델은 `apac.amazon.nova-lite-v1:0`입니다. APAC 내 다른 리전에서 요청을 처리할 수 있습니다. 모델을 변경할 때는 Helm의 `BEDROCK_MODEL_ID`와 IAM의 추론 프로필 및 기반 모델 ARN을 함께 변경하세요. 외부 공개 전에는 요청량과 비용을 제한하세요.

GCP Profiler 에이전트는 제거했습니다. 기존 OpenTelemetry 추적은 `COLLECTOR_SERVICE_ADDR`로 내보낼 수 있습니다. CloudWatch 또는 X-Ray 연동에는 별도의 수집기와 권한이 필요합니다.
