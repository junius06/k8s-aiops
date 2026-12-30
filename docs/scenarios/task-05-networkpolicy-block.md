# TASK-05: NetworkPolicy 오설정으로 인한 통신 단절 (Silent 장애)

- **대상**: `application` 네임스페이스 `cartservice` → `redis-cart:6379` (VPC CNI `enableNetworkPolicy: "true"`)
- **장애 내용**: 모든 파드는 `Running 1/1`이지만 `redis-cart` 대상 Deny-All `NetworkPolicy` 적용으로 장바구니 기능만 먹통
- **연동 알람**: `dev-aiops-seoul-cwa-task05-redis-timeout` (1분 내 `cartservice` Redis 연결 오류/타임아웃 ≥ 3건)

---

## 0. 공통 변수 & 사전 상태(Baseline) 확인

```bash
export AWS_REGION="ap-northeast-2"
export NS="application"
export ALB_URL="https://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com"

# cartservice, redis-cart 파드 및 기존 NetworkPolicy 확인
kubectl -n "$NS" get pods -l 'app in (cartservice,redis-cart)' -o wide
kubectl -n "$NS" get networkpolicy

# redis-cart:6379 TCP 연결 정상(open) 확인
kubectl -n "$NS" run net-debug --rm -it --restart=Never --image=busybox:1.36 -- \
  nc -zv -w 3 redis-cart.application.svc.cluster.local 6379

# CloudWatch Alarm 정상(OK) 상태 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task05-redis-timeout \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```

---

## 1. 장애 주입 (Deny-All NetworkPolicy 적용)

```bash
# redis-cart로 들어오는 모든 Ingress 트래픽을 차단하는 오설정 NetworkPolicy 적용
kubectl apply -f - <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all-redis-cart-misconfig
  namespace: application
spec:
  podSelector:
    matchLabels:
      app: redis-cart
  policyTypes:
    - Ingress
EOF

# /cart 엔드포인트 호출로 cartservice -> redis-cart 타임아웃/오류 로그 유발
for i in $(seq 1 5); do curl -sk -o /dev/null -w "req#$i HTTP %{http_code}\n" "$ALB_URL/cart"; done
```

---

## 2. 모니터링 및 원인 진단

```bash
# 1) 파드는 모두 Running 1/1임을 확인 (Silent 장애 특징)
kubectl -n "$NS" get pods -l 'app in (cartservice,redis-cart)'

# 2) cartservice 로그에서 Redis 연결 실패/타임아웃 확인
kubectl -n "$NS" logs -l app=cartservice --tail=30

# 3) TCP 6379 연결 차단(timeout) 직접 검증
kubectl -n "$NS" run net-debug --rm -it --restart=Never --image=busybox:1.36 -- \
  nc -zv -w 3 redis-cart.application.svc.cluster.local 6379

# 4) 원인 NetworkPolicy 조회
kubectl -n "$NS" get networkpolicy
kubectl -n "$NS" describe networkpolicy deny-all-redis-cart-misconfig

# 5) CloudWatch Alarm 발화(ALARM) 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task05-redis-timeout \
  --query "MetricAlarms[0].{State:StateValue,Reason:StateReason,Updated:StateUpdatedTimestamp}"
```

---

## 3. 수동 조치 (복구)

```bash
# 오설정 NetworkPolicy 삭제
kubectl -n "$NS" delete networkpolicy deny-all-redis-cart-misconfig
```

---

## 4. 정상화 검증

```bash
# 1) redis-cart:6379 TCP 연결 복구(open) 확인
kubectl -n "$NS" run net-debug --rm -it --restart=Never --image=busybox:1.36 -- \
  nc -zv -w 3 redis-cart.application.svc.cluster.local 6379

# 2) /cart 엔드포인트 HTTP 200 복구 확인
curl -sk -o /dev/null -w "HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/cart"

# 3) CloudWatch Alarm OK 복귀 확인 (1~2분 후)
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task05-redis-timeout \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```
