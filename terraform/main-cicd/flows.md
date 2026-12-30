# Online Boutique 애플리케이션 아키텍처 Flows

`terraform/main-cicd`에서 `terraform apply`를 실행하면 CI/CD 파이프라인이 **Online Boutique** 마이크로서비스를 빌드해 EKS에 배포합니다. 이 문서는 아래 순서로 흐름을 설명합니다.

1. [전체 흐름 한눈에 보기](#1-전체-흐름-한눈에-보기): 코드부터 사용자까지
2. [런타임 아키텍처](#2-런타임-아키텍처-eks): EKS 안에서 서비스끼리 연결되는 구조
3. [사용자 요청 흐름](#3-사용자-요청-흐름): 화면별 호출과 주문 처리 순서
4. [배포 흐름](#4-배포-흐름-terraform-apply--eks): `terraform apply`부터 EKS 반영까지
5. [배포 순서](#5-helm-배포-순서-releasesyaml): Helm 릴리스 설치 순서

> [!NOTE]
> 설정 기준 파일은 [releases.yaml](../../helm-charts/releases.yaml), [서비스별 Helm values](../../helm-charts/), [codedeploy/values.yaml](codedeploy/values.yaml), [codepipeline/pipeline.yaml](codepipeline/pipeline.yaml)입니다. 이 파일의 설정을 바꾸면 이 문서도 함께 수정하세요.

---

## 1. 전체 흐름 한눈에 보기

```mermaid
flowchart LR
    dev["👩‍💻 개발자"] -->|"git push / git tag"| gh["GitHub<br/>junius06/k8s-aiops"]
    tf["terraform apply<br/>(main-cicd)"] -->|"선택적 초기 0.2.2 릴리스 시작"| cicd

    subgraph AWS["AWS · ap-northeast-2"]
        cicd["CI/CD<br/>CodePipeline · CodeBuild<br/>CodeDeploy"]
        ecr[("ECR<br/>ARM64 이미지")]
        s3[("S3<br/>배포 패키지")]
        subgraph EKS["EKS · eks-svc-cluster"]
            app["Online Boutique<br/>마이크로서비스 11개"]
        end
    end

    gh -->|"CodeConnections"| cicd
    cicd -->|"이미지 push"| ecr
    cicd -->|"Helm 차트 패키지"| s3
    cicd -->|"helm upgrade --install"| app
    ecr -.->|"image pull (digest 고정)"| app
    user["🛒 사용자"] -->|"HTTP"| app

    classDef ext fill:#f5f5f5,stroke:#999,color:#333
    classDef aws fill:#fff4e5,stroke:#ff9900,color:#333
    classDef k8s fill:#e8f0fe,stroke:#326ce5,color:#333
    class dev,gh,tf,user ext
    class cicd,ecr,s3 aws
    class app k8s
```

---

## 2. 런타임 아키텍처 (EKS)

각 서비스는 자신의 이름으로 자동 생성된 네임스페이스에 Helm 릴리스 `online-boutique-<서비스명>`으로 배포됩니다. 각 서비스는 Deployment 1개와 ClusterIP Service 1개로 구성되며 ARM64 노드에서 실행됩니다. 서비스 간 통신은 대부분 **gRPC**를 사용합니다.

```mermaid
flowchart LR
    user["🛒 사용자 / 브라우저"]
    lg["loadgenerator<br/>Python · Locust"]

    subgraph EKS["EKS · 서비스별 네임스페이스 · ARM64 노드"]
        fe["frontend<br/>Go · :80→8080"]

        subgraph browse["상품 탐색"]
            pc["productcatalogservice<br/>Go · :3550"]
            cur["currencyservice<br/>Node.js · :7000"]
            rec["recommendationservice<br/>Python · :8080"]
            ad["adservice<br/>Java · :9555"]
        end

        subgraph cartg["장바구니"]
            cart["cartservice<br/>C# · :7070"]
            redis[("redis-cart<br/>redis:7.4-alpine · :6379")]
        end

        subgraph order["주문 처리"]
            co["checkoutservice<br/>Go · :5050"]
            pay["paymentservice<br/>Node.js · :50051"]
            ship["shippingservice<br/>Go · :50051"]
            email["emailservice<br/>Python · :5000→8080"]
        end

        sa["shoppingassistantservice<br/>Python · Flask · :8080"]
    end

    subgraph awsx["AWS 관리형 서비스 · Pod Identity (기본 비활성)"]
        s3c[("S3<br/>products.json")]
        ses["SES<br/>주문 확인 메일"]
        br["Bedrock<br/>Nova Lite"]
    end

    user -->|"HTTP · port-forward svc/frontend"| fe
    lg -.->|"HTTP · frontend.frontend.svc.cluster.local:80"| fe

    fe --> pc
    fe --> cur
    fe --> rec
    fe --> ad
    fe --> cart
    fe --> ship
    fe -->|"주문 제출"| co
    fe -.->|"HTTP POST /bot"| sa

    rec -->|"상품 목록"| pc
    cart -->|"장바구니 저장"| redis

    co -->|"장바구니 조회/비우기"| cart
    co -->|"상품 가격"| pc
    co -->|"통화 환산"| cur
    co -->|"결제"| pay
    co -->|"배송비/배송"| ship
    co -->|"확인 메일"| email

    pc -.->|"CATALOG_S3_BUCKET 설정 시"| s3c
    email -.->|"SES_FROM_ADDRESS 설정 시"| ses
    sa -.->|"bedrock:InvokeModel"| br

    classDef edge fill:#e6f4ea,stroke:#34a853,color:#333
    classDef svc fill:#e8f0fe,stroke:#326ce5,color:#333
    classDef data fill:#fce8e6,stroke:#ea4335,color:#333
    classDef aws fill:#fff4e5,stroke:#ff9900,color:#333
    classDef off fill:#f5f5f5,stroke:#999,stroke-dasharray:5 5,color:#777
    class fe edge
    class pc,cur,rec,ad,cart,co,pay,ship,email svc
    class redis data
    class s3c,ses,br aws
    class lg,sa off
```

| 표기 | 의미 |
| --- | --- |
| 실선 화살표 | 기본 배포에서 동작하는 호출 (gRPC, Redis 프로토콜) |
| 점선 화살표 · 회색 노드 | 기본 비활성 구성. `loadgenerator`와 `shoppingassistantservice`는 [releases.yaml](../../helm-charts/releases.yaml)에서 주석 처리되어 있고, frontend는 `ENABLE_ASSISTANT: 'false'`로 설정되어 있음 |
| `:80→8080` | Service 포트 → 컨테이너 포트. frontend와 emailservice만 두 포트가 다름 |

> [!IMPORTANT]
> - **외부 노출 없음**: `frontend` Service는 `ClusterIP`이며 Ingress/LoadBalancer가 정의되어 있지 않습니다. 접속하려면 `kubectl -n frontend port-forward svc/frontend 8080:80`을 사용합니다.
> - **AWS 연동은 모의 모드가 기본값**: 환경변수가 비어 있으면 productcatalogservice는 이미지에 포함된 `products.json`을 읽고, emailservice는 메일을 보내지 않고 발송을 시뮬레이션합니다. 실제로 연동하려면 Helm values의 환경변수와 [codedeploy/values.yaml](codedeploy/values.yaml)의 `workloads.<서비스>.enabled`(Pod Identity IAM 역할)를 함께 설정하세요.
> - 트레이싱과 통계는 꺼져 있습니다(`DISABLE_TRACING=1`, `DISABLE_STATS=1`).

---

## 3. 사용자 요청 흐름

### 3-1. 화면별 호출 서비스

| 화면 / 동작 | frontend 경로 | 호출하는 서비스 |
| --- | --- | --- |
| 홈 | `GET /` | currency(통화 목록, 가격 환산) · productcatalog(목록) · cart(개수) · ad |
| 상품 상세 | `GET /product/{id}` | productcatalog · currency · cart · recommendation(→ productcatalog) · ad |
| 장바구니 담기 | `POST /cart` | productcatalog(상품 확인) → cart(→ Redis) |
| 장바구니 보기 | `GET /cart` | currency · cart · recommendation · shipping(배송비 견적) · productcatalog |
| 장바구니 비우기 | `POST /cart/empty` | cart |
| 통화 변경 | `POST /setCurrency` | 쿠키만 변경 (서비스 호출 없음) |
| **주문하기** | `POST /cart/checkout` | **checkout** → 아래 시퀀스 참고, 이후 recommendation · currency |
| 쇼핑 도우미 (비활성) | `POST /bot` | productcatalog(목록) → shoppingassistant(→ Bedrock) |

### 3-2. 주문 처리 시퀀스 (`POST /cart/checkout`)

주문이 느리거나 실패하면 아래 순서에서 checkoutservice가 어느 단계를 기다리는지 확인합니다.

```mermaid
sequenceDiagram
    autonumber
    actor U as 사용자
    participant FE as frontend
    participant CO as checkoutservice
    participant CA as cartservice
    participant R as redis-cart
    participant PC as productcatalogservice
    participant CU as currencyservice
    participant SH as shippingservice
    participant PA as paymentservice
    participant EM as emailservice

    U->>FE: POST /cart/checkout (주소, 카드, 이메일)
    FE->>CO: PlaceOrder
    rect rgb(232, 240, 254)
    note over CO,CU: ① 주문 준비
    CO->>CA: GetCart
    CA->>R: 장바구니 조회
    loop 장바구니 상품마다
        CO->>PC: GetProduct (USD 가격)
        CO->>CU: Convert (사용자 통화)
    end
    CO->>SH: GetQuote (배송비)
    CO->>CU: Convert (배송비)
    end
    rect rgb(255, 244, 229)
    note over CO,PA: ② 결제와 배송
    CO->>PA: Charge (모의 결제 → 거래 ID)
    CO->>SH: ShipOrder (모의 배송 → 운송장 번호)
    end
    rect rgb(230, 244, 234)
    note over CO,EM: ③ 마무리
    CO->>CA: EmptyCart
    CA->>R: 장바구니 삭제
    CO-)EM: SendOrderConfirmation (실패해도 주문 유지)
    end
    CO-->>FE: OrderResult
    FE-->>U: 주문 완료 화면
```

---

## 4. 배포 흐름 (terraform apply → EKS)

`terraform apply`는 기본적으로 CI/CD 리소스만 구성합니다. `-var=start_initial_release=true`를 지정하면 **선택적 초기 0.2.2 릴리스 파이프라인을 시작만 한 뒤 종료**합니다. 이미지 빌드, 패키징, 배포는 apply 종료 후 AWS에서 비동기로 진행되며 진행 상황은 CodePipeline 콘솔에서 확인합니다.

```mermaid
flowchart TD
    subgraph trig["릴리스 시작 방법"]
        t1["① terraform apply -var=start_initial_release=true<br/>initial_release · 0.2.2 (최초 1회)"]
        t2["② Git 태그 push<br/>예: 0.2.1"]
        t3["③ main 브랜치 push<br/>src/&lt;서비스&gt;/ 변경"]
    end

    t2 --> trigger["태그 전용 CodeBuild<br/>release-trigger"]
    t1 -->|"start_release.py"| src
    trigger -->|"버전 + 커밋 SHA 전달"| src

    subgraph cp["CodePipeline · k8s-aiops-dev-release · QUEUED 모드"]
        src["Source<br/>GitHub 커밋 체크아웃"]
        pkg["Build · 패키징 CodeBuild<br/>package.py · releases.yaml 읽기"]
        dep["Deploy · CodeDeploy"]
        src --> pkg
    end

    pkg -->|"동일 SHA로 빌드 요청"| svcb["서비스별 CodeBuild x10<br/>ARM64 docker build"]
    t3 -->|"경로 필터가 일치하는 프로젝트만"| svcb
    svcb -->|"태그: 버전-SHA<br/>(main push는 빌드 UUID)"| ecr[("ECR · IMMUTABLE")]
    ecr -->|"전체 성공 확인 후<br/>버전 태그 추가 · digest 조회"| pkg
    pkg -->|"차트 + values(이미지·digest)<br/>appspec.yml · deploy.sh"| s3[("S3 아티팩트 버킷")]
    s3 --> dep

    dep -->|"EKS 클러스터가 있을 때만"| runner["배포 실행기 EC2<br/>t3.micro · CodeDeploy agent · Helm"]
    runner -->|"1. 전체 차트 helm lint/template<br/>2. 순서대로 helm upgrade --install --create-namespace --atomic"| eks["EKS 워크로드 갱신"]
    ecr -.->|"repo:버전@sha256 pull"| eks

    classDef starter fill:#f3e8fd,stroke:#a142f4,color:#333
    classDef aws fill:#fff4e5,stroke:#ff9900,color:#333
    classDef k8s fill:#e8f0fe,stroke:#326ce5,color:#333
    class t1,t2,t3 starter
    class trigger,src,pkg,dep,svcb,ecr,s3,runner aws
    class eks k8s
```

| 시작 방법 | 빌드 대상 | 배포 여부 |
| --- | --- | --- |
| ① `terraform apply -var=start_initial_release=true` | releases.yaml의 ECR 서비스 12개 (0.2.2 커밋) | EKS가 있으면 배포 |
| ② 정식 Git 태그 push | releases.yaml의 ECR 서비스 (태그 커밋) | EKS가 있으면 배포 |
| ③ `main` push | 변경된 경로의 서비스만 | **배포 안 함** (ECR 저장만) |

> [!NOTE]
> [codedeploy/values.yaml](codedeploy/values.yaml)의 `enabled: auto`는 apply 시점에 대상 클러스터(`k8s-aiops-dev-seoul-eks-svc-cluster`)가 있는지 확인합니다. 클러스터가 없으면 파이프라인에 Deploy 단계가 만들어지지 않고 S3 패키징까지만 진행됩니다. 나중에 클러스터를 만들었다면 main-cicd를 다시 apply한 뒤 새 태그를 push하세요.

---

## 5. Helm 배포 순서 (releases.yaml)

`deploy.sh`는 [releases.yaml](../../helm-charts/releases.yaml)의 순서대로 서비스를 하나씩 설치합니다. 다른 서비스가 의존하는 서비스(데이터 저장소, 하위 서비스)를 먼저 설치하고 진입점인 frontend를 마지막에 설치합니다.

```mermaid
flowchart LR
    r1["1 · redis-cart"] --> r2["2 · cartservice"] --> r3["3 · adservice"] --> r4["4 · currencyservice"] --> r5["5 · shippingservice"] --> r6["6 · emailservice"]
    r6 --> r7["7 · paymentservice"] --> r8["8 · productcatalogservice"] --> r9["9 · recommendationservice"] --> r10["10 · checkoutservice"] --> r11["11 · frontend"]
    x1["shoppingassistantservice"]:::off
    x2["loadgenerator"]:::off

    classDef off fill:#f5f5f5,stroke:#999,stroke-dasharray:5 5,color:#777
    style r1 fill:#fce8e6,stroke:#ea4335
    style r11 fill:#e6f4ea,stroke:#34a853
```

> [!WARNING]
> `--atomic`은 서비스별 릴리스 단위로 동작합니다. 중간 서비스에서 배포가 실패하면 앞서 성공한 서비스는 새 버전으로 남으므로 `helm list -A`로 전체 상태를 확인하세요. 목록에서 제외한 서비스의 기존 릴리스는 자동으로 삭제되지 않습니다.
