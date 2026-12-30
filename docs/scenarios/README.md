# k8s-aiops 수동 장애 대응 시나리오 절차서

EKS 클러스터(`dev-aiops-seoul-eks-svc-cluster-01`, `ap-northeast-2`)에서 바로 복사해 실행할 수 있는 수동 장애 재현·모니터링·복구 절차서입니다.

## 시나리오 목록 (추천 진행 순서)

| 순서 | 문서 | 시나리오명 | 대상 컴포넌트 | CloudWatch Alarm |
| :---: | :--- | :--- | :--- | :--- |
| 1 | [task-01-oom-crashloop.md](./task-01-oom-crashloop.md) | OOMKilled & CrashLoopBackOff | `frontend` (`application`) | `dev-aiops-seoul-cwa-task01-oom-restarts` |
| 2 | [task-04-bad-release-500.md](./task-04-bad-release-500.md) | 잘못된 배포(Bad Release) → HTTP 500 | `frontend` (`application`) | `dev-aiops-seoul-cwa-task04-frontend-5xx` |
| 3 | [task-05-networkpolicy-block.md](./task-05-networkpolicy-block.md) | NetworkPolicy 통신 단절 (Silent 장애) | `cartservice` → `redis-cart` | `dev-aiops-seoul-cwa-task05-redis-timeout` |
| 4 | [task-02-keda-karpenter-limit.md](./task-02-keda-karpenter-limit.md) | 부하 급증 & KEDA·Karpenter 한계 | `frontend` · KEDA · `ops-nodepool` | `dev-aiops-seoul-cwa-task02-pending-pods` |
| 5 | [task-03-node-notready.md](./task-03-node-notready.md) | EKS 워커 노드 장애 (NotReady) | Karpenter `ops-nodepool` EC2 | `dev-aiops-seoul-cwa-task03-node-failure` |

---

## 공통 환경 변수 (최초 1회 실행)

```bash
export AWS_REGION="ap-northeast-2"
export CLUSTER_NAME="dev-aiops-seoul-eks-svc-cluster-01"
export NS="application"
export ALB_URL="https://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com"
```

> **Windows PowerShell에서 WSL로 `kubectl`을 실행할 때**
> ```powershell
> $env:WSLENV = "AWS_ACCESS_KEY_ID:AWS_SECRET_ACCESS_KEY:AWS_SESSION_TOKEN:AWS_DEFAULT_REGION"
> ```
> 위 변수를 설정하면 Windows 환경변수의 AWS 자격 증명이 WSL로 자동 전달됩니다.
