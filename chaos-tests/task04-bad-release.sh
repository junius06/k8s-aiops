#!/usr/bin/env bash
set -euo pipefail

# TASK-04: 잘못된 배포(Bad Release) -> frontend 런타임 HTTP 500 장애 수동 시나리오 스크립트
# 사용법:
#   ./chaos-tests/task04-bad-release.sh check    # 사전 정상 상태 및 CART_SERVICE_ADDR 확인
#   ./chaos-tests/task04-bad-release.sh inject   # CART_SERVICE_ADDR 포트 오타(:9999) 주입 + /cart 호출
#   ./chaos-tests/task04-bad-release.sh status   # frontend 에러 로그, /cart 500, CloudWatch 알람 확인
#   ./chaos-tests/task04-bad-release.sh recover  # CART_SERVICE_ADDR(:7070) 원복 및 HTTP 200 검증

AWS_REGION="${AWS_REGION:-ap-northeast-2}"
EXPECTED_CLUSTER="${EXPECTED_CLUSTER:-dev-aiops-seoul-eks-svc-cluster-01}"
NS="${NS:-application}"
DEPLOY="${DEPLOY:-frontend}"
ALARM_NAME="${ALARM_NAME:-dev-aiops-seoul-cwa-task04-frontend-5xx}"
ALB_URL="${ALB_URL:-http://dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com}"

NORMAL_CART_ADDR="cartservice.application.svc.cluster.local:7070"
FAULT_CART_ADDR="cartservice.application.svc.cluster.local:9999"

usage() {
  cat <<EOF
Usage: $0 <check|inject|status|recover>

Commands:
  check     frontend 현재 CART_SERVICE_ADDR, /cart 200 응답, 알람 상태 확인
  inject    CART_SERVICE_ADDR을 :9999로 변경 후 /cart 6회 호출해 HTTP 500 유발
  status    frontend 에러 로그, /cart 응답 코드, CloudWatch 알람 상태 확인
  recover   CART_SERVICE_ADDR을 :7070으로 원복 후 /cart 200 정상화 확인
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
  curl -sk --max-time 5 -o /dev/null -w "ALB /cart HTTP %{http_code} (%{time_total}s)\n" "$ALB_URL/cart" || echo "ALB /cart 요청 실패"
}

cmd_check() {
  echo "=== [1/4] $DEPLOY 현재 CART_SERVICE_ADDR 및 파드 상태 ==="
  kubectl -n "$NS" get deploy "$DEPLOY" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="CART_SERVICE_ADDR")]}'
  echo
  kubectl -n "$NS" get pods -l "app=$DEPLOY" -o wide

  echo "=== [2/4] ops-nodepool CPU 상한 ==="
  echo "ops-nodepool limits.cpu = $(kubectl get nodepool ops-nodepool -o jsonpath='{.spec.limits.cpu}')"

  echo "=== [3/4] ALB /cart 정상 응답 확인 ==="
  check_cart

  echo "=== [4/4] CloudWatch Alarm ($ALARM_NAME) ==="
  show_alarm
}

cmd_inject() {
  echo "=== [1/2] $NS/$DEPLOY CART_SERVICE_ADDR -> $FAULT_CART_ADDR ==="
  kubectl -n "$NS" set env "deployment/$DEPLOY" "CART_SERVICE_ADDR=${FAULT_CART_ADDR}"
  kubectl -n "$NS" rollout status "deployment/$DEPLOY" --timeout=120s

  echo "=== [2/2] /cart 6회 호출로 런타임 HTTP 500 및 알람 조건(>= 3건) 유발 ==="
  for i in $(seq 1 6); do
    curl -sk --max-time 5 -o /dev/null -w "req#${i} HTTP %{http_code}\n" "$ALB_URL/cart" || true
  done

  echo ""
  echo "장애 주입 완료. 1~2분 내 알람 발화 여부를 확인하세요:"
  echo "  $0 status"
}

cmd_status() {
  echo "=== [1/4] 현재 CART_SERVICE_ADDR & 파드 ==="
  kubectl -n "$NS" get deploy "$DEPLOY" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="CART_SERVICE_ADDR")]}'
  echo
  kubectl -n "$NS" get pods -l "app=$DEPLOY"

  echo "=== [2/4] frontend 최근 500 / RPC 에러 로그 ==="
  kubectl -n "$NS" logs -l "app=$DEPLOY" --tail=40 | grep -iE 'http.resp.status.:500|could not retrieve cart|rpc error|connection refused|9999' | tail -n 10 || echo "매칭 에러 로그 없음"

  echo "=== [3/4] ALB /cart 응답 확인 ==="
  check_cart

  echo "=== [4/4] CloudWatch Alarm ($ALARM_NAME) ==="
  show_alarm
}

cmd_recover() {
  echo "=== [1/2] $NS/$DEPLOY CART_SERVICE_ADDR 원복 -> $NORMAL_CART_ADDR ==="
  kubectl -n "$NS" set env "deployment/$DEPLOY" "CART_SERVICE_ADDR=${NORMAL_CART_ADDR}"
  kubectl -n "$NS" rollout status "deployment/$DEPLOY" --timeout=120s

  echo "=== [2/2] 정상화 검증 ==="
  kubectl -n "$NS" get pods -l "app=$DEPLOY" -o wide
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
