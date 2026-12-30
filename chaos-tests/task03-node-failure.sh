#!/usr/bin/env bash
set -euo pipefail

# TASK-03: EKS 워커 노드 장애 (NotReady / Karpenter EC2 강제 중지) 수동 시나리오 스크립트
# 주의: Managed NodeGroup(eks-svc-ng-01)은 절대 건드리지 않고 ops-nodepool 소속 노드만 대상으로 지정합니다.
# 사용법:
#   ./chaos-tests/task03-node-failure.sh check    # 사전 정상 상태 및 대상 Karpenter 노드 확인
#   ./chaos-tests/task03-node-failure.sh inject   # Karpenter 워크로드 EC2 강제 중지
#   ./chaos-tests/task03-node-failure.sh status   # Node NotReady, EC2 상태, CloudWatch 알람 확인
#   ./chaos-tests/task03-node-failure.sh recover  # Cordon/Drain/노드 삭제/EC2 종료 및 대체 노드 검증

AWS_REGION="${AWS_REGION:-ap-northeast-2}"
EXPECTED_CLUSTER="${EXPECTED_CLUSTER:-dev-aiops-seoul-eks-svc-cluster-01}"
NS="${NS:-application}"
ALARM_NAME="${ALARM_NAME:-dev-aiops-seoul-cwa-task03-node-failure}"
ALB_URL="${ALB_URL:-http://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com}"
STATE_FILE="${STATE_FILE:-/tmp/aiops-task03-target.env}"

usage() {
  cat <<EOF
Usage: $0 <check|inject|status|recover>

Commands:
  check     대상 Karpenter(ops-nodepool) 노드, NodePool CPU 상한, 알람 확인
  inject    Karpenter 워크로드 EC2 강제 중지 (관리 노드 제외)
  status    노드 Conditions, EC2 상태, ALB 응답, CloudWatch 알람 확인
  recover   장애 노드 Cordon/Drain/삭제 + EC2 종료 후 대체 노드 및 파드 정상화 확인
EOF
  exit 2
}

verify_cluster() {
  local ctx
  ctx=$(kubectl config current-context 2>/dev/null || true)
  if [[ "$ctx" != *"$EXPECTED_CLUSTER"* ]]; then
    echo "[ERROR] 현재 kubectl context('$ctx')가 대상 클러스터('$EXPECTED_CLUSTER')와 다릅니다." >&2
    exit 1
  fi
}

show_alarm() {
  aws cloudwatch describe-alarms \
    --region "$AWS_REGION" \
    --alarm-names "$ALARM_NAME" \
    --query "MetricAlarms[0].{Alarm:AlarmName,State:StateValue,Reason:StateReason,Updated:StateUpdatedTimestamp}" \
    --no-cli-pager
}

check_alb() {
  curl -sk --max-time 5 -o /dev/null -w "ALB HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/" || echo "ALB 요청 실패"
}

load_target() {
  if [[ -f "$STATE_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$STATE_FILE"
  else
    TARGET_NODE=""
    TARGET_INSTANCE_ID=""
  fi
}

cmd_check() {
  echo "=== [1/4] Karpenter 워크로드 노드 (ops-nodepool) ==="
  kubectl get nodes -l karpenter.sh/nodepool=ops-nodepool -o custom-columns=NAME:.metadata.name,STATUS:.status.conditions[-1].type,INSTANCE:.spec.providerID
  echo "ops-nodepool limits.cpu = $(kubectl get nodepool ops-nodepool -o jsonpath='{.spec.limits.cpu}')"

  echo "=== [2/4] $NS 네임스페이스 파드 배치 현황 ==="
  kubectl -n "$NS" get pods -o custom-columns=NAME:.metadata.name,STATUS:.status.phase,NODE:.spec.nodeName

  echo "=== [3/4] ALB 응답 확인 ==="
  check_alb

  echo "=== [4/4] CloudWatch Alarm ($ALARM_NAME) ==="
  show_alarm
}

cmd_inject() {
  local cpu_limit
  cpu_limit=$(kubectl get nodepool ops-nodepool -o jsonpath='{.spec.limits.cpu}' 2>/dev/null || echo "0")
  if [[ "$cpu_limit" =~ ^[0-9]+$ ]] && (( cpu_limit < 4 )); then
    echo "[WARN] ops-nodepool limits.cpu=${cpu_limit} 입니다. 대체 노드 기동이 막히지 않도록 8 이상을 권장합니다."
  fi

  local target_node provider_id instance_id
  target_node=$(kubectl get nodes -l karpenter.sh/nodepool=ops-nodepool -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  if [[ -z "$target_node" ]]; then
    echo "[ERROR] ops-nodepool 소속 워크로드 노드를 찾을 수 없습니다." >&2
    exit 1
  fi

  provider_id=$(kubectl get node "$target_node" -o jsonpath='{.spec.providerID}')
  instance_id="${provider_id##*/}"

  cat > "$STATE_FILE" <<EOF
TARGET_NODE="$target_node"
TARGET_INSTANCE_ID="$instance_id"
EOF

  echo "=== [장애 주입] 대상 노드: $target_node (EC2: $instance_id) ==="
  echo "--- 영향받는 파드 목록 ---"
  kubectl get pods -A --field-selector "spec.nodeName=$target_node"

  echo "--- EC2 강제 중지 실행 ---"
  aws ec2 stop-instances --region "$AWS_REGION" --instance-ids "$instance_id" --force --no-cli-pager

  echo ""
  echo "장애 주입 완료. 약 40초 후 Node NotReady 전환 및 EventBridge/CloudWatch 알람을 확인하세요:"
  echo "  kubectl get nodes -w"
  echo "  $0 status"
}

cmd_status() {
  load_target
  echo "=== [1/4] 전체 노드 상태 ==="
  kubectl get nodes -o wide

  if [[ -n "${TARGET_NODE:-}" ]]; then
    echo "=== [2/4] 대상 노드($TARGET_NODE) Conditions & EC2 상태 ==="
    kubectl describe node "$TARGET_NODE" 2>/dev/null | grep -A 10 "Conditions:" || echo "노드 오브젝트 없음"
    aws ec2 describe-instance-status \
      --region "$AWS_REGION" \
      --instance-ids "$TARGET_INSTANCE_ID" \
      --include-all-instances \
      --query "InstanceStatuses[0].{Id:InstanceId,State:InstanceState.Name,System:SystemStatus.Status,Instance:InstanceStatus.Status}" \
      --no-cli-pager || true
  fi

  echo "=== [3/4] 비정상 파드 및 ALB 응답 ==="
  kubectl get pods -A | grep -vE "STATUS|Running|Completed" || echo "비정상 파드 없음"
  check_alb

  echo "=== [4/4] CloudWatch Alarm ($ALARM_NAME) ==="
  show_alarm
}

cmd_recover() {
  load_target
  if [[ -z "${TARGET_NODE:-}" || -z "${TARGET_INSTANCE_ID:-}" ]]; then
    echo "[ERROR] 기록된 장애 대상($STATE_FILE)이 없습니다. 먼저 inject를 실행했는지 확인하세요." >&2
    exit 1
  fi

  echo "=== [1/3] 장애 노드 Cordon -> Drain -> 삭제 ($TARGET_NODE) ==="
  if kubectl get node "$TARGET_NODE" >/dev/null 2>&1; then
    kubectl cordon "$TARGET_NODE" || true
    kubectl drain "$TARGET_NODE" --ignore-daemonsets --delete-emptydir-data --force --grace-period=30 --timeout=60s || true
    kubectl delete node "$TARGET_NODE" --ignore-not-found
  else
    echo "노드 $TARGET_NODE 는 이미 클러스터에서 제거되었습니다."
  fi

  echo "=== [2/3] 중지된 EC2 종료 ($TARGET_INSTANCE_ID) ==="
  aws ec2 terminate-instances --region "$AWS_REGION" --instance-ids "$TARGET_INSTANCE_ID" --no-cli-pager || true
  rm -f "$STATE_FILE"

  echo "=== [3/3] 대체 노드 및 파드 정상화 확인 ==="
  kubectl get nodes -l karpenter.sh/nodepool=ops-nodepool -o wide
  kubectl get pods -A | grep -vE "STATUS|Running|Completed" || echo "전체 파드 Running/Completed 정상"
  check_alb
  show_alarm
}

mode="${1:-}"
[[ -n "$mode" ]] || usage
verify_cluster

case "$mode" in
  check)   cmd_check ;;
  inject)  cmd_inject ;;
  status)  cmd_status ;;
  recover) cmd_recover ;;
  *)       usage ;;
esac
