#!/usr/bin/env bash
set -euo pipefail

# TASK-01: frontend OOMKilled & CrashLoopBackOff 수동 시나리오 스크립트
# 사용법:
#   ./chaos-tests/task01-oom.sh check          # 사전 정상 상태(Baseline) 확인
#   ./chaos-tests/task01-oom.sh inject [6Mi]   # 장애 주입 (기본 6Mi 즉시 OOM / 12Mi는 트래픽과 함께 OOM)
#   ./chaos-tests/task01-oom.sh status         # 파드·이벤트·ALB·CloudWatch 알람 상태 확인
#   ./chaos-tests/task01-oom.sh recover        # 정상 스펙(64Mi/512Mi) 복구 및 검증

AWS_REGION="${AWS_REGION:-ap-northeast-2}"
EXPECTED_CLUSTER="${EXPECTED_CLUSTER:-dev-aiops-seoul-eks-svc-cluster-01}"
NS="${NS:-application}"
DEPLOY="${DEPLOY:-frontend}"
ALARM_NAME="${ALARM_NAME:-dev-aiops-seoul-cwa-task01-oom-restarts}"
ALB_URL="${ALB_URL:-http://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com}"

NORMAL_REQ_MEM="64Mi"
NORMAL_LIM_MEM="512Mi"

usage() {
  cat <<EOF
Usage: $0 <check|inject|status|recover> [memory_limit]

Commands:
  check                 사전 정상 상태(Baseline) 및 ops-nodepool CPU 상한 확인
  inject [6Mi|12Mi]     frontend 메모리 Limit 축소로 OOMKilled 유발 (기본: 6Mi)
  status                파드 상태, OOMKilled 이벤트, ALB 응답, CloudWatch 알람 확인
  recover               frontend 메모리(64Mi/512Mi) 원복 및 정상화 검증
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

cmd_check() {
  echo "=== [1/4] NodePool CPU 상한 확인 ==="
  local cpu_limit
  cpu_limit=$(kubectl get nodepool ops-nodepool -o jsonpath='{.spec.limits.cpu}' 2>/dev/null || echo "unknown")
  echo "ops-nodepool limits.cpu = $cpu_limit"
  if [[ "$cpu_limit" =~ ^[0-9]+$ ]] && (( cpu_limit < 4 )); then
    echo "[WARN] limits.cpu가 ${cpu_limit}이면 RollingUpdate 중 새 파드가 Pending 될 수 있습니다. 8 이상 권장."
  fi

  echo "=== [2/4] $DEPLOY 파드 및 메모리 설정 ==="
  kubectl -n "$NS" get pods -l "app=$DEPLOY" -o wide
  kubectl -n "$NS" get deploy "$DEPLOY" -o custom-columns=NAME:.metadata.name,READY:.status.readyReplicas,REQ_CPU:.spec.template.spec.containers[0].resources.requests.cpu,REQ_MEM:.spec.template.spec.containers[0].resources.requests.memory,LIM_MEM:.spec.template.spec.containers[0].resources.limits.memory
  kubectl -n "$NS" top pod -l "app=$DEPLOY" || true

  echo "=== [3/4] ALB 응답 확인 ==="
  check_alb

  echo "=== [4/4] CloudWatch Alarm 상태 ==="
  show_alarm
}

cmd_inject() {
  local fault_mem="${1:-6Mi}"

  local cpu_limit
  cpu_limit=$(kubectl get nodepool ops-nodepool -o jsonpath='{.spec.limits.cpu}' 2>/dev/null || echo "0")
  if [[ "$cpu_limit" =~ ^[0-9]+$ ]] && (( cpu_limit < 4 )); then
    echo "[ERROR] ops-nodepool limits.cpu=${cpu_limit} 입니다. RollingUpdate Pending 방지를 위해 먼저 8 이상으로 올려주세요." >&2
    echo "  kubectl patch nodepool ops-nodepool --type=merge -p '{\"spec\":{\"limits\":{\"cpu\":\"8\"}}}'" >&2
    exit 1
  fi

  echo "=== [장애 주입] $NS/$DEPLOY 메모리 Request/Limit -> ${fault_mem} ==="
  kubectl -n "$NS" patch deployment "$DEPLOY" --type='json' \
    -p="[{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/resources/limits/memory\",\"value\":\"${fault_mem}\"},{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/resources/requests/memory\",\"value\":\"${fault_mem}\"}]"

  if [[ "$fault_mem" != "6Mi" && "$fault_mem" != "4Mi" && "$fault_mem" != "5Mi" ]]; then
    echo "=== 트래픽 주입으로 메모리 초과 유도 (20회 요청) ==="
    sleep 5
    for _ in $(seq 1 20); do
      curl -sk --max-time 5 -o /dev/null -w "%{http_code} " "$ALB_URL/" || true
    done
    echo
  fi

  echo ""
  echo "장애 주입 완료. 아래 명령으로 실시간 관측하세요:"
  echo "  kubectl -n $NS get pods -l app=$DEPLOY -w"
  echo "  $0 status"
}

cmd_status() {
  echo "=== [1/4] $DEPLOY 파드 상태 ==="
  kubectl -n "$NS" get pods -l "app=$DEPLOY" -o wide

  echo "=== [2/4] Last State / Events (OOMKilled 확인) ==="
  kubectl -n "$NS" describe pod -l "app=$DEPLOY" | grep -A 10 -E "Last State:|Events:" || true

  echo "=== [3/4] ALB 응답 확인 ==="
  check_alb

  echo "=== [4/4] CloudWatch Alarm ($ALARM_NAME) ==="
  show_alarm
}

cmd_recover() {
  echo "=== [복구] $NS/$DEPLOY 메모리 원복 (${NORMAL_REQ_MEM} / ${NORMAL_LIM_MEM}) ==="
  kubectl -n "$NS" patch deployment "$DEPLOY" --type='json' \
    -p="[{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/resources/requests/memory\",\"value\":\"${NORMAL_REQ_MEM}\"},{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/resources/limits/memory\",\"value\":\"${NORMAL_LIM_MEM}\"}]"

  kubectl -n "$NS" rollout status "deployment/$DEPLOY" --timeout=120s

  echo "=== [검증] 파드 · 리소스 · ALB · 알람 확인 ==="
  kubectl -n "$NS" get pods -l "app=$DEPLOY" -o wide
  kubectl -n "$NS" get deploy "$DEPLOY" -o custom-columns=NAME:.metadata.name,READY:.status.readyReplicas,REQ_MEM:.spec.template.spec.containers[0].resources.requests.memory,LIM_MEM:.spec.template.spec.containers[0].resources.limits.memory
  kubectl -n "$NS" top pod -l "app=$DEPLOY" || true
  check_alb
  show_alarm
}

mode="${1:-}"
[[ -n "$mode" ]] || usage
verify_cluster

case "$mode" in
  check)   cmd_check ;;
  inject)  cmd_inject "${2:-6Mi}" ;;
  status)  cmd_status ;;
  recover) cmd_recover ;;
  *)       usage ;;
esac
