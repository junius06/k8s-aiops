# TASK-03: EKS 워커 노드 장애 (NotReady / EC2 강제 중지)

- **대상**: Karpenter 워크로드 노드 (`karpenter.sh/nodepool=ops-nodepool`)
- **장애 내용**: 워크로드 EC2 강제 중지 → `Node NotReady` 전환 및 해당 노드 위 파드 중단
- **연동 알람**: `dev-aiops-seoul-cwa-task03-node-failure` (EventBridge EC2 상태 변경 로그 메트릭 필터 기반)

> **주의**: Managed NodeGroup(`dev-aiops-seoul-eks-svc-ng-01`)에는 Karpenter 등 핵심 애드온이 떠 있으므로 **절대 중지하지 마세요.** 반드시 `karpenter.sh/nodepool=ops-nodepool` 라벨 노드만 대상으로 지정합니다.

---

## 0. 공통 변수 & 사전 상태(Baseline) 확인

```bash
export AWS_REGION="ap-northeast-2"
export NS="application"
export ALB_URL="https://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com"

# Karpenter 워크로드 노드 및 EC2 인스턴스 ID 자동 추출 (관리 노드 제외)
kubectl get nodes -l karpenter.sh/nodepool=ops-nodepool -o custom-columns=NAME:.metadata.name,ID:.spec.providerID
export TARGET_NODE=$(kubectl get nodes -l karpenter.sh/nodepool=ops-nodepool -o jsonpath='{.items[0].metadata.name}')
export TARGET_INSTANCE_ID=$(kubectl get node "$TARGET_NODE" -o jsonpath='{.spec.providerID}' | awk -F/ '{print $NF}')
echo "TARGET_NODE=$TARGET_NODE / TARGET_INSTANCE_ID=$TARGET_INSTANCE_ID"

# 대상 노드 위 실행 중인 파드 목록 확인
kubectl get pods -A --field-selector "spec.nodeName=$TARGET_NODE"

# CloudWatch Alarm 정상(OK) 상태 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task03-node-failure \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```

---

## 1. 장애 주입 (워크로드 EC2 강제 중지)

```bash
# 대상 Karpenter EC2 강제 중지
aws ec2 stop-instances --region "$AWS_REGION" --instance-ids "$TARGET_INSTANCE_ID" --force
```

---

## 2. 모니터링 및 원인 진단

```bash
# 1) 약 40초 후 노드 상태 NotReady 전환 실시간 관측
kubectl get nodes -w

# 2) 노드 Conditions(Ready=Unknown) 및 EC2 실제 상태 확인
kubectl describe node "$TARGET_NODE" | grep -A 12 "Conditions:"
aws ec2 describe-instance-status --region "$AWS_REGION" \
  --instance-ids "$TARGET_INSTANCE_ID" --include-all-instances \
  --query "InstanceStatuses[0].{Id:InstanceId,State:InstanceState.Name,System:SystemStatus.Status,Instance:InstanceStatus.Status}"

# 3) CloudWatch Alarm 발화(ALARM) 확인 (EventBridge -> Logs -> Alarm)
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task03-node-failure \
  --query "MetricAlarms[0].{State:StateValue,Reason:StateReason,Updated:StateUpdatedTimestamp}"
```

---

## 3. 수동 조치 (복구)

```bash
# 1) 신규 파드 배치 차단(Cordon)
kubectl cordon "$TARGET_NODE"

# 2) 장애 노드 파드 강제 퇴거(Drain) -> Karpenter가 대체 EC2 자동 기동 유도
kubectl drain "$TARGET_NODE" --ignore-daemonsets --delete-emptydir-data --force --grace-period=30

# 3) 장애 노드 오브젝트 삭제 및 중지된 EC2 종료(정리)
kubectl delete node "$TARGET_NODE"
aws ec2 terminate-instances --region "$AWS_REGION" --instance-ids "$TARGET_INSTANCE_ID"
```

---

## 4. 정상화 검증

```bash
# 1) Karpenter 대체 노드 조인 및 Ready 확인
kubectl get nodes -l karpenter.sh/nodepool=ops-nodepool -o wide

# 2) 비정상 파드 0건 확인
kubectl get pods -A | grep -vE "Running|Completed"

# 3) ALB 정상 응답(200) 확인
curl -sk -o /dev/null -w "HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/"

# 4) CloudWatch Alarm OK 복귀 확인
aws cloudwatch describe-alarms --region "$AWS_REGION" \
  --alarm-names dev-aiops-seoul-cwa-task03-node-failure \
  --query "MetricAlarms[0].{State:StateValue,Updated:StateUpdatedTimestamp}"
```
