# Online Boutique 마이크로서비스

Google Cloud의 전자상거래 데모 **Online Boutique**를 `k8s-aiops`에서 빌드하고 테스트하기 위해 가져온 소스 코드입니다. 사용자가 상품을 탐색하고 장바구니에 담아 주문하는 과정을 여러 서비스가 나누어 처리합니다. 결제, 배송, 주문 확인 메일 발송은 모의로 동작합니다.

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
| [shoppingassistantservice](./shoppingassistantservice/) | Python · Flask | AlloyDB에서 관련 상품을 검색하고 Gemini를 이용해 사용자의 쇼핑 질문에 답합니다. |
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
- [shoppingassistantservice](./shoppingassistantservice/shoppingassistantservice.py)는 실행 시 Google Cloud 프로젝트, AlloyDB, Secret Manager 및 Gemini 접근 설정이 필요합니다. EKS에서 실행할 때도 이 의존성을 별도로 구성해야 합니다.
- [loadgenerator](./loadgenerator/)는 실제 주문 요청을 반복해서 보냅니다. 부하 테스트 전에 대상 환경을 확인하세요.
