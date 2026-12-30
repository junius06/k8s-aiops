# TASK-01: OOMKilled & CrashLoopBackOff (`frontend`)

- **대상**: `application` 네임스페이스 `frontend` Deployment
- **장애 내용**: 메모리 Limit을 `12Mi`로 축소해 `OOMKilled (Exit Code 137)` 및 `CrashLoopBackOff` 유발
- **연동 알람**: `dev-aiops-seoul-cwa-task01-oom-restarts` (5분 내 컨테이너 재시작 ≥ 3회)

---

## 0. 공통 변수 & 사전 상태(Baseline) 확인

```bash
export AWS_REGION="ap-northeast-2"
export NS="application"
export ALB_URL="http://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com"

# frontend 파드 상태 및 현재 메모리 설정(64Mi / 512Mi) 확인
kubectl -n "$NS" get pods -l app=frontend -o wide
kubectl -n "$NS" get deploy frontend -o custom-columns=NAME:.metadata.name,READY:.status.readyReplicas,REQ:.spec.template.spec.containers[0].resources.requests.memory,LIM:.spec.template.spec.containers[0].resources.limits.memory
kubectl -n "$NS" top pod -l app=frontend

# ALB 정상 응답(200) 확인
curl -sk -o /dev/null -w "HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/"

# CloudWatch Alarm 정상(OK) 상태 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task01-oom-restarts \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```

---

## 1. 장애 주입

```bash
# frontend 메모리 Request/Limit을 12Mi로 축소 (OOMKilled 유발)
kubectl -n "$NS" patch deployment frontend --type='json' \
  -p='[{"op":"replace","path":"/spec/template/spec/containers/0/resources/limits/memory","value":"12Mi"},{"op":"replace","path":"/spec/template/spec/containers/0/resources/requests/memory","value":"12Mi"}]'

# (선택) 즉시 OOM이 발생하지 않을 경우 가벼운 트래픽 주입으로 메모리 초과 유도
for i in $(seq 1 20); do curl -sk -o /dev/null -w "%{http_code} " "$ALB_URL/"; done; echo
```

---

## 2. 모니터링 및 원인 진단

```bash
# 1) 파드 OOMKilled -> CrashLoopBackOff 및 RESTARTS >= 3 실시간 관측
kubectl -n "$NS" get pods -l app=frontend -w

# 2) Last State(OOMKilled, Exit Code 137) 및 이벤트 확인
kubectl -n "$NS" describe pod -l app=frontend | grep -A 12 -E "Last State:|Events:"

# 3) 직전 종료 컨테이너 로그 확인
kubectl -n "$NS" logs -l app=frontend --previous --tail=50

# 4) ALB 외부 응답 확인
curl -sk -o /dev/null -w "HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/"

# 5) CloudWatch Alarm 발화(ALARM) 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task01-oom-restarts \
  --query "MetricAlarms[0].{State:StateValue,Reason:StateReason,Updated:StateUpdatedTimestamp}"
```

---

## 3. 수동 조치 (복구)

```bash
# 직전 정상 리비전(64Mi / 512Mi)으로 롤백
kubectl -n "$NS" rollout undo deployment/frontend
```

---

## 4. 정상화 검증

```bash
# 1) 롤아웃 완료 및 파드 Ready 확인
kubectl -n "$NS" rollout status deployment/frontend --timeout=120s
kubectl -n "$NS" get pods -l app=frontend -o wide

# 2) 메모리 설정 원복 및 사용량 확인
kubectl -n "$NS" get deploy frontend -o custom-columns=NAME:.metadata.name,REQ:.spec.template.spec.containers[0].resources.requests.memory,LIM:.spec.template.spec.containers[0].resources.limits.memory
kubectl -n "$NS" top pod -l app=frontend

# 3) ALB HTTP 200 복구 확인
curl -sk -o /dev/null -w "HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/"

# 4) CloudWatch Alarm OK 복귀 확인 (5분 윈도우 경과 후)
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task01-oom-restarts \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```
