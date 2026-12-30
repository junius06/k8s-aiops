#!/usr/bin/env bash
set -euo pipefail

# TASK-05: NetworkPolicy 오설정으로 인한 통신 단절 (Silent 장애) 수동 시나리오 스크립트
# 사용법:
#   ./chaos-tests/task05-netpol.sh check    # 사전 정상 상태 및 redis-cart:6379 연결 확인
#   ./chaos-tests/task05-netpol.sh inject   # redis-cart Deny-All NetworkPolicy 적용 + /cart 호출
#   ./chaos-tests/task05-netpol.sh status   # Running 파드, cartservice 타임아웃 로그, NetPol, 알람 확인
#   ./chaos-tests/task05-netpol.sh recover  # 오설정 NetworkPolicy 삭제 및 6379/ALB 정상화 검증

AWS_REGION="${AWS_REGION:-ap-northeast-2}"
EXPECTED_CLUSTER="${EXPECTED_CLUSTER:-dev-aiops-seoul-eks-svc-cluster-01}"
NS="${NS:-application}"
NETPOL_NAME="${NETPOL_NAME:-deny-all-redis-cart-misconfig}"
ALARM_NAME="${ALARM_NAME:-dev-aiops-seoul-cwa-task05-redis-timeout}"
ALB_URL="${ALB_URL:-http://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com}"

usage() {
  cat <<EOF
Usage: $0 <check|inject|status|recover>

Commands:
  check     cartservice/redis-cart 파드, NetworkPolicy, 6379 연결, 알람 확인
  inject    redis-cart 대상 Deny-All NetworkPolicy 적용 및 /cart 호출로 타임아웃 유발
  status    Running 파드(Silent 장애), cartservice 에러 로그, NetPol, 6379 연결, 알람 확인
  recover   오설정 NetworkPolicy 삭제 및 6379 open / /cart 200 정상화 확인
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

check_cart() {
  curl -sk --max-time 8 -o /dev/null -w "ALB /cart HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/cart" || echo "ALB /cart 요청 실패/타임아웃"
}

test_redis_port() {
  kubectl -n "$NS" run net-debug --rm -i --restart=Never --image=busybox:1.36 \
    --requests='cpu=20m,memory=32Mi' -- \
    nc -zv -w 3 "redis-cart.${NS}.svc.cluster.local" 6379 2>&1 || true
}

cmd_check() {
  echo "=== [1/4] cartservice & redis-cart 파드 / NetworkPolicy ==="
  kubectl -n "$NS" get pods -l 'app in (cartservice,redis-cart)' -o wide
  kubectl -n "$NS" get networkpolicy

  echo "=== [2/4] redis-cart:6379 TCP 연결 확인 ==="
  test_redis_port

  echo "=== [3/4] ALB /cart 응답 확인 ==="
  check_cart

  echo "=== [4/4] CloudWatch Alarm ($ALARM_NAME) ==="
  show_alarm
}

cmd_inject() {
  echo "=== [1/2] Deny-All NetworkPolicy($NETPOL_NAME) 적용 ==="
  kubectl apply -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: ${NETPOL_NAME}
  namespace: ${NS}
spec:
  podSelector:
    matchLabels:
      app: redis-cart
  policyTypes:
    - Ingress
EOF

  echo "=== [2/2] /cart 5회 호출로 cartservice -> redis-cart 타임아웃/에러 로그 유발 ==="
  for i in $(seq 1 5); do
    curl -sk --max-time 8 -o /dev/null -w "req#${i} HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/cart" || echo "req#${i} timeout"
  done

  echo ""
  echo "장애 주입 완료. 1~2분 내 알람 발화 여부를 확인하세요:"
  echo "  $0 status"
}

cmd_status() {
  echo "=== [1/5] 파드 상태 (모두 Running — Silent 장애) ==="
  kubectl -n "$NS" get pods -l 'app in (cartservice,redis-cart)'

  echo "=== [2/5] 적용 중인 NetworkPolicy ==="
  kubectl -n "$NS" get networkpolicy

  echo "=== [3/5] cartservice 최근 에러/타임아웃 로그 ==="
  kubectl -n "$NS" logs -l app=cartservice --tail=30 | tail -n 15 || true

  echo "=== [4/5] redis-cart:6379 TCP 연결 테스트 ==="
  test_redis_port

  echo "=== [5/5] ALB /cart & CloudWatch Alarm ($ALARM_NAME) ==="
  check_cart
  show_alarm
}

cmd_recover() {
  echo "=== [1/2] 오설정 NetworkPolicy($NETPOL_NAME) 삭제 ==="
  kubectl -n "$NS" delete networkpolicy "$NETPOL_NAME" --ignore-not-found

  echo "=== [2/2] 정상화 검증 (6379 open / /cart 200 / 알람) ==="
  test_redis_port
  check_cart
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
