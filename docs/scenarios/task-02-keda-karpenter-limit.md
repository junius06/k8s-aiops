# TASK-02: 부하 급증 & KEDA · Karpenter 스케일링 한계

- **대상**: `frontend` (`application`), KEDA(`frontend-keda-scaler`), Karpenter(`ops-nodepool`)
- **장애 내용**: 트래픽 급증 → KEDA 파드 증설 → `ops-nodepool` CPU 상한(`3` vCPU) 도달로 파드 `Pending` 누적
- **연동 알람**: `dev-aiops-seoul-cwa-task02-pending-pods` (`application` NS Pending 파드 1분 연속 ≥ 1개)

---

## 0. 공통 변수 & 사전 상태(Baseline) 확인

```bash
export AWS_REGION="ap-northeast-2"
export NS="application"
export ALB_URL="https://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com"

# KEDA ScaledObject / HPA / frontend 파드 상태 확인
kubectl -n "$NS" get scaledobjects.keda.sh,hpa
kubectl -n "$NS" get pods -l app=frontend -o wide

# Karpenter NodePool 현재 CPU 상한 및 노드 확인
kubectl get nodepool ops-nodepool -o jsonpath='{.spec.limits}{"\n"}'
kubectl get nodes -l karpenter.sh/nodepool=ops-nodepool -o wide

# CloudWatch Alarm 정상(OK) 상태 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task02-pending-pods \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```

---

## 1. 장애 주입 (NodePool 상한 제한 + 부하 주입)

```bash
# 1) ops-nodepool CPU 상한을 3 vCPU로 고정 (이미 3이면 유지)
kubectl patch nodepool ops-nodepool --type=merge -p '{"spec":{"limits":{"cpu":"3"}}}'

# 2-A) 로컬 JMeter(Non-GUI)로 ALB 부하 주입
jmeter -n -t chaos-tests/stress.jmx \
  -JHOST=dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com \
  -JPORT=80 -JPROTOCOL=http -JTHREADS=500 -JRAMP=15 -JDURATION=180 \
  -l result.jtl

# 2-B) (대안) 스크립트로 자동 실행 (로컬 jmeter 없으면 클러스터 내 alpine/jmeter 파드로 자동 실행)
# ./chaos-tests/task02-scaling.sh inject 180 500
```

---

## 2. 모니터링 및 원인 진단

```bash
# 1) KEDA 증설 및 Pending 파드 누적 실시간 관측 (별도 터미널)
kubectl -n "$NS" get scaledobject,hpa,pods -l app=frontend -w

# 2) Pending 상태 파드 및 스케줄링 실패 사유 확인
kubectl -n "$NS" get pods --field-selector=status.phase=Pending
kubectl -n "$NS" describe pod -l app=frontend | grep -A 5 "FailedScheduling"

# 3) Karpenter 컨트롤러의 CPU 상한 초과(limit exceeded) 로그 확인
kubectl -n karpenter logs -l app.kubernetes.io/name=karpenter --tail=50 | grep -iE "limit|cannot|error"

# 4) CloudWatch Alarm 발화(ALARM) 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task02-pending-pods \
  --query "MetricAlarms[0].{State:StateValue,Reason:StateReason,Updated:StateUpdatedTimestamp}"
```

---

## 3. 수동 조치 (복구)

```bash
# ops-nodepool CPU 상한 확장 (3 -> 16 vCPU)
kubectl patch nodepool ops-nodepool --type=merge -p '{"spec":{"limits":{"cpu":"16"}}}'
```

---

## 4. 정상화 검증 및 원복

```bash
# 1) Karpenter 신규 NodeClaim / EC2 조인 확인 (약 60~90초 소요)
kubectl get nodeclaims,nodes -l karpenter.sh/nodepool=ops-nodepool

# 2) Pending 파드 0건 및 frontend 전체 Running 확인
kubectl -n "$NS" get pods -l app=frontend -o wide
kubectl -n "$NS" get pods --field-selector=status.phase=Pending

# 3) ALB 응답 정상(200) 확인
curl -sk -o /dev/null -w "HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/"

# 4) CloudWatch Alarm OK 복귀 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task02-pending-pods \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"

# 5) (선택) 부하 종료 후 KEDA 축소 및 Karpenter 유휴 노드 반납(1분 뒤) 확인 후 상한 원복
# kubectl patch nodepool ops-nodepool --type=merge -p '{"spec":{"limits":{"cpu":"3"}}}'
```
