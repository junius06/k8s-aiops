# Online Boutique의 GCP 의존성 전환 기록

[원본 소스](https://github.com/GoogleCloudPlatform/microservices-demo/tree/a90a1c8ae12a847ede134c2c2731e7af721cd437/src)를 EKS에서 GCP 계정과 자격증명 없이 실행할 수 있도록 변경했습니다. **기본 PoC는 로컬 상품 JSON, 클러스터 내부 Redis, 모의 이메일을 사용합니다.** 쇼핑 도우미와 AWS 관리형 서비스 연동은 필요할 때 활성화합니다.

## 서비스별 변경 사항

| 대상 | 기존 구현 | 전환 후 동작 |
| --- | --- | --- |
| [쇼핑 도우미](./shoppingassistantservice/shoppingassistantservice.py) | AlloyDB 벡터 검색과 Gemini 응답 생성 | 현재 상품 목록과 질문·이미지를 Amazon Bedrock Converse API에 전달 |
| [상품 카탈로그](./productcatalogservice/catalog_loader.go) | 로컬 JSON 또는 AlloyDB 조회 | 로컬 JSON 또는 Amazon S3 객체를 같은 형식으로 읽음 |
| [장바구니](./cartservice/src/Startup.cs) | Redis, Spanner, AlloyDB, 메모리 중 선택 | Redis와 메모리 경로를 유지하고 동일한 Redis 클라이언트로 ElastiCache 연결 지원 |
| [주문 확인 메일](./emailservice/email_server.py) | 모의 발송만 구현 | 모의 발송을 유지하고 Amazon SES 실제 발송 기능 추가 |
| [프런트엔드](./frontend/deployment_details.go) | Google 메타데이터 서버에서 실행 환경 감지 | 호스트 이름과 환경변수에서 배포 정보 확인 |
| 인증 | Google Secret Manager에서 DB 접속 정보 조회 | DB 접속 경로를 제거하고 AWS API 권한은 서비스별 EKS Pod Identity로 부여 |

이번 변경 범위는 애플리케이션 코드와 배포 설정입니다. 기존 Spanner·AlloyDB의 상품 및 장바구니 데이터는 자동으로 이전되지 않습니다.

## 쇼핑 도우미의 요청 흐름

```mermaid
sequenceDiagram
    participant U as 사용자
    participant F as frontend
    participant C as productcatalogservice
    participant A as shoppingassistantservice
    participant B as Amazon Bedrock
    U->>F: POST /bot (질문, 선택 이미지)
    F->>C: ListProducts
    C-->>F: 현재 상품 목록
    F->>A: POST / (message, image, products)
    A->>B: Converse (상품 목록, 질문, 선택 이미지)
    B-->>A: 추천 설명과 [상품 ID]
    A->>A: 목록에 없는 상품 ID 표시 제거
    A-->>F: content
    F-->>U: message
    U->>F: 추천 상품별 상세 정보 요청
```

[프런트엔드 핸들러](./frontend/handlers.go)가 서버에서 상품 목록을 조회합니다. [쇼핑 도우미 화면](./frontend/templates/assistant.html)은 응답의 대괄호 안에서 ID를 추출해 상품 카드를 표시합니다. 쇼핑 도우미를 직접 호출하는 클라이언트도 이제 `products` 배열을 전달해야 합니다.

데모 상품 수가 적어 별도 임베딩 생성과 벡터 DB 운영을 생략했습니다. 요청마다 상품 목록 전체를 전송하므로 상품 수가 늘면 입력 토큰과 비용도 증가합니다. 이미지는 JPEG·PNG 형식으로 최대 3 MiB까지 받습니다.

## AWS 연동 활성화

[배포 설정](../terraform/main-cicd/codedeploy/values.yaml)의 `workloads`는 서비스별 IAM 권한을 제어합니다. [릴리스 목록](../helm-charts/releases.yaml)은 배포 대상을, 각 Helm 차트의 `env`는 애플리케이션 동작을 결정합니다. 세 설정은 독립적입니다.

| 기능 | Helm 설정 | Terraform의 `workloads` 설정 |
| --- | --- | --- |
| Bedrock | 릴리스 목록에 `shoppingassistantservice`를 포함하고 [frontend](../helm-charts/frontend/values.yaml)의 `ENABLE_ASSISTANT`를 `'true'`로 변경 | `shoppingassistantservice.enabled: true`로 설정하고 `bedrock:InvokeModel` 대상에 추론 프로필과 기반 모델 ARN 지정 |
| S3 | [productcatalogservice](../helm-charts/productcatalogservice/values.yaml)의 `CATALOG_S3_BUCKET`과 `CATALOG_S3_KEY` 지정 | `productcatalogservice.enabled: true`로 설정하고 `s3:GetObject` 대상에 해당 객체 ARN 지정 |
| SES | [emailservice](../helm-charts/emailservice/values.yaml)의 `SES_FROM_ADDRESS`에 검증된 발신 주소 지정 | `emailservice.enabled: true`로 설정하고 `ses:SendEmail` 대상에 발신자 자격 증명 ARN 지정 |
| ElastiCache | [cartservice](../helm-charts/cartservice/values.yaml)의 `REDIS_ADDR`를 캐시 접속 문자열로 변경 | 현재 Redis 클라이언트의 네트워크 연결과 인증을 별도 구성 |

### 설정 시 주의할 점

- **Bedrock** — [기본 모델](../helm-charts/shoppingassistantservice/values.yaml)은 `apac.amazon.nova-lite-v1:0`입니다. 질문과 이미지가 서울 외 APAC 리전에서 처리될 수 있습니다. 모델 변경 시 Helm과 IAM의 ARN을 함께 갱신합니다.
- **S3** — [products.json](./productcatalogservice/products.json)과 같은 구조로 객체를 준비합니다. 버킷이 비어 있으면 로컬 파일을 읽습니다. 버킷을 지정한 뒤 객체 조회나 파싱에 실패하면 서비스 시작이 중단됩니다. 객체 교체 후에는 Pod를 재시작해 반영할 수 있습니다.
- **SES** — 발신 주소를 설정하면 주문 시 실제 메일을 보냅니다. 부하 테스트에서는 빈 문자열을 유지합니다.
- **ElastiCache** — TLS 연결 문자열 예시는 `endpoint:6379,ssl=True,abortConnect=False`입니다. 기본값은 `redis-cart:6379`이며 주소를 비우면 Pod별 메모리에 저장합니다. 외부 캐시로 전환해도 기존 Redis 데이터나 Helm 릴리스는 자동으로 이동·삭제되지 않습니다.

### 권한 적용과 배포 순서

1. 대상 EKS 클러스터에 Pod Identity Agent가 실행 중인지 확인합니다. 필요한 S3 객체, SES 발신자, ElastiCache 클러스터는 별도로 준비합니다.
2. 사용할 서비스의 `workloads` 항목을 활성화합니다. [공통 Helm 템플릿](../helm-charts/common/templates/_workload.tpl)이 생성하는 ServiceAccount 이름은 해당 서비스 키와 같아야 합니다.
3. `terraform/main-cicd`에서 계획을 검토하고 적용합니다. [main-workloads.tf](../terraform/main-cicd/main-workloads.tf)는 EKS 배포와 해당 서비스 권한이 모두 활성화된 경우 IAM 역할, 정책, Pod Identity 연결을 생성합니다.
4. 변경한 소스와 Helm 설정을 포함한 릴리스를 배포합니다. 기존 Pod에 권한 연결만 추가했다면 Pod를 재시작합니다.

## 공통 의존성 정리

- **실행 환경** — [frontend 차트](../helm-charts/frontend/values.yaml)는 `ENV_PLATFORM=aws`를 지정합니다. 클러스터 이름과 가용 영역은 `EKS_CLUSTER_NAME`, `NODE_ZONE`을 제공한 경우에만 표시합니다.
- **컨테이너** — frontend, checkoutservice, productcatalogservice, shippingservice의 최종 이미지를 `gcr.io/distroless/static`에서 `scratch`로 변경했습니다. 빌드 단계에서 CA 인증서를 복사하고 숫자 사용자 ID 65532로 실행합니다.
- **관측성** — Google Cloud Profiler 관련 코드와 패키지를 제거했습니다. 기존 OpenTelemetry 추적은 [공통 설정](../helm-charts/common/values.yaml)에서 제어합니다. CPU 프로파일링 대체 기능과 CloudWatch·X-Ray 수집기는 이번 변경에 포함되지 않습니다.
- **남아 있는 Google 표기** — 원본 저작권, Go 모듈 경로, gRPC와 Protocol Buffers는 유지했습니다. 웹·메일 템플릿의 Google Fonts는 외부 글꼴 요청에 사용됩니다.

## 검증 범위

Go 서비스 4개의 테스트와 ARM64 교차 빌드, Node.js 구문 및 의존성 검사, Helm 차트 13개 렌더링, Terraform 검증과 모의 테스트, 배포 패키지 테스트를 통과했습니다. [Bedrock](./shoppingassistantservice/test_assistant.py), [S3](./productcatalogservice/catalog_loader_aws_test.go), [SES](./emailservice/test_email.py) 연동은 모의 요청으로 확인했습니다.

전체 Docker 이미지 빌드, 실제 AWS API 호출을 통한 기능 검증, EKS 배포 후 주문·추천 흐름 검증은 남아 있습니다.
