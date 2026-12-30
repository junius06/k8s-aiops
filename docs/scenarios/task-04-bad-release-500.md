# TASK-04: 잘못된 배포(Bad Release) → 런타임 HTTP 500 장애

- **대상**: `application` 네임스페이스 `frontend` Deployment
- **장애 내용**: `CART_SERVICE_ADDR` 환경변수 포트 오타(`7070` → `9999`) 배포로 `/cart` 호출 시 런타임 HTTP 500 발생
- **연동 알람**: `dev-aiops-seoul-cwa-task04-frontend-5xx` (1분 내 frontend 500 / RPC 연결 오류 ≥ 3건)

---

## 0. 공통 변수 & 사전 상태(Baseline) 확인

```bash
export AWS_REGION="ap-northeast-2"
export NS="application"
export ALB_URL="https://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com"

# frontend 현재 환경변수(CART_SERVICE_ADDR) 및 롤아웃 이력 확인
kubectl -n "$NS" get deploy frontend -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="CART_SERVICE_ADDR")]}{"\n"}'
kubectl -n "$NS" rollout history deployment/frontend

# /cart 정상 응답(200) 확인
curl -sk -o /dev/null -w "HTTP %{http_code}\n" "$ALB_URL/cart"

# CloudWatch Alarm 정상(OK) 상태 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task04-frontend-5xx \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```

---

## 1. 장애 주입 (잘못된 ENV 배포)

```bash
# [추천] CART_SERVICE_ADDR 포트를 잘못된 9999로 변경
kubectl -n "$NS" set env deployment/frontend CART_SERVICE_ADDR=cartservice.application.svc.cluster.local:9999
kubectl -n "$NS" rollout status deployment/frontend --timeout=120s

# /cart 엔드포인트 5회 호출해 HTTP 500 에러 및 알람 조건(>= 3건) 유발
for i in $(seq 1 5); do curl -sk -o /dev/null -w "req#$i HTTP %{http_code}\n" "$ALB_URL/cart"; done
```

---

## 2. 모니터링 및 원인 진단

```bash
# 1) frontend 로그에서 cartservice:9999 연결 실패 및 500 에러 확인
kubectl -n "$NS" logs -l app=frontend --tail=30 | grep -iE "500|error|cartservice|9999|connection refused"

# 2) 현재 변경된 환경변수 및 배포 이력 확인
kubectl -n "$NS" describe pod -l app=frontend | grep -A 10 "Environment:"
kubectl -n "$NS" rollout history deployment/frontend

# 3) CloudWatch Alarm 발화(ALARM) 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task04-frontend-5xx \
  --query "MetricAlarms[0].{State:StateValue,Reason:StateReason,Updated:StateUpdatedTimestamp}"
```

---

## 3. 수동 조치 (복구)

```bash
# 직전 정상 리비전으로 즉시 롤백 (Helm 배포본일 경우 helm rollback도 가능)
kubectl -n "$NS" rollout undo deployment/frontend
```

---

## 4. 정상화 검증

```bash
# 1) 롤아웃 완료 및 CART_SERVICE_ADDR(:7070) 원복 확인
kubectl -n "$NS" rollout status deployment/frontend --timeout=120s
kubectl -n "$NS" get deploy frontend -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="CART_SERVICE_ADDR")]}{"\n"}'

# 2) /cart 엔드포인트 HTTP 200 복구 확인
curl -sk -o /dev/null -w "HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/cart"

# 3) CloudWatch Alarm OK 복귀 확인 (1~2분 후)
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task04-frontend-5xx \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```
