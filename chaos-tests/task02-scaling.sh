#!/usr/bin/env bash
set -euo pipefail

# TASK-02: JMeter 부하 급증 및 KEDA · Karpenter 스케일링 한계 수동 시나리오 스크립트
# 사용법:
#   ./chaos-tests/task02-scaling.sh check                 # 사전 정상 상태(Baseline) 확인
#   ./chaos-tests/task02-scaling.sh inject [180] [500]    # NodePool CPU=3 제한 + JMeter(stress.jmx) 부하 주입
#   ./chaos-tests/task02-scaling.sh status                # KEDA/HPA·Pending·Karpenter·알람 확인
#   ./chaos-tests/task02-scaling.sh recover [16]          # NodePool CPU 상한 확장(기본 16) 및 Pending 해소 확인
#   ./chaos-tests/task02-scaling.sh stop                  # JMeter 부하 종료 및 NodePool 상한(8) 원복

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JMX_FILE="${JMX_FILE:-${SCRIPT_DIR}/stress.jmx}"

AWS_REGION="${AWS_REGION:-ap-northeast-2}"
EXPECTED_CLUSTER="${EXPECTED_CLUSTER:-dev-aiops-seoul-eks-svc-cluster-01}"
NS="${NS:-application}"
DEPLOY="${DEPLOY:-frontend}"
SCALED_OBJECT="${SCALED_OBJECT:-frontend-keda-scaler}"
JMETER_POD="${JMETER_POD:-task02-jmeter-gen}"
JMETER_CM="${JMETER_CM:-task02-jmeter-plan}"
JMETER_PID_FILE="${JMETER_PID_FILE:-/tmp/aiops-task02-jmeter.pid}"
JMETER_LOG_FILE="${JMETER_LOG_FILE:-/tmp/aiops-task02-jmeter.log}"
JMETER_JTL_FILE="${JMETER_JTL_FILE:-/tmp/aiops-task02-result.jtl}"
ALARM_NAME="${ALARM_NAME:-dev-aiops-seoul-cwa-task02-pending-pods}"
ALB_HOST="${ALB_HOST:-dev-aiops-seoul-alb-ext-frontend-1155637643.ap-northeast-2.elb.amazonaws.com}"
ALB_PORT="${ALB_PORT:-80}"
ALB_PROTOCOL="${ALB_PROTOCOL:-http}"
ALB_URL="${ALB_URL:-${ALB_PROTOCOL}://${ALB_HOST}}"

FAULT_CPU_LIMIT="3"
NORMAL_CPU_LIMIT="8"

usage() {
  cat <<EOF
Usage: $0 <check|inject|status|recover|stop> [args...]

Commands:
  check                       사전 정상 상태(KEDA/HPA, NodePool, frontend, 알람) 확인
  inject [duration] [threads] ops-nodepool CPU=3 제한 후 JMeter(stress.jmx) 부하 주입 (기본: 180초 500스레드)
  status                      KEDA/HPA, Pending 파드, JMeter 상태, Karpenter 로그, CloudWatch 알람 확인
  recover [cpu_limit]         ops-nodepool CPU 상한 확장 (기본: 16) 및 신규 노드/Pending 0건 확인
  stop                        JMeter 부하 종료 및 ops-nodepool CPU 상한 기본값(8) 원복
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
  echo "=== [1/5] NodePool & 노드 상태 ==="
  echo "ops-nodepool limits.cpu = $(kubectl get nodepool ops-nodepool -o jsonpath='{.spec.limits.cpu}')"
  kubectl get nodes -l karpenter.sh/nodepool=ops-nodepool -o wide

  echo "=== [2/5] KEDA ScaledObject & HPA ==="
  kubectl -n "$NS" get scaledobjects.keda.sh "$SCALED_OBJECT" 2>/dev/null || echo "[WARN] ScaledObject '$SCALED_OBJECT' 없음"
  kubectl -n "$NS" get hpa 2>/dev/null || true

  echo "=== [3/5] $DEPLOY 파드 상태 ==="
  kubectl -n "$NS" get pods -l "app=$DEPLOY" -o wide
  kubectl -n "$NS" top pod -l "app=$DEPLOY" || true

  echo "=== [4/5] ALB 응답 및 JMX 파일 확인 ==="
  check_alb
  [[ -f "$JMX_FILE" ]] && echo "JMX 파일 확인: $JMX_FILE" || echo "[WARN] JMX 파일 없음: $JMX_FILE"

  echo "=== [5/5] CloudWatch Alarm ($ALARM_NAME) ==="
  show_alarm
}

cmd_inject() {
  local duration="${1:-180}"
  local threads="${2:-500}"

  if [[ ! -f "$JMX_FILE" ]]; then
    echo "[ERROR] JMeter 테스트 플랜 파일이 없습니다: $JMX_FILE" >&2
    exit 1
  fi

  if ! kubectl -n "$NS" get scaledobjects.keda.sh "$SCALED_OBJECT" >/dev/null 2>&1; then
    echo "[WARN] ScaledObject '$SCALED_OBJECT'이 $NS 네임스페이스에 없습니다. KEDA 자동 증설이 동작하지 않을 수 있습니다."
  fi

  echo "=== [1/2] ops-nodepool CPU 상한을 ${FAULT_CPU_LIMIT} vCPU로 제한 ==="
  kubectl patch nodepool ops-nodepool --type=merge -p "{\"spec\":{\"limits\":{\"cpu\":\"${FAULT_CPU_LIMIT}\"}}}"

  echo "=== [2/2] JMeter 부하 주입 시작 (duration=${duration}s, threads=${threads}, target=${ALB_URL}) ==="
  if command -v jmeter >/dev/null 2>&1; then
    rm -f "$JMETER_JTL_FILE" "$JMETER_LOG_FILE"
    nohup jmeter -n -t "$JMX_FILE" \
      -JHOST="$ALB_HOST" -JPORT="$ALB_PORT" -JPROTOCOL="$ALB_PROTOCOL" \
      -JTHREADS="$threads" -JRAMP=15 -JDURATION="$duration" \
      -l "$JMETER_JTL_FILE" >"$JMETER_LOG_FILE" 2>&1 &
    echo $! > "$JMETER_PID_FILE"
    echo "로컬 JMeter 백그라운드 실행됨 (PID: $(cat "$JMETER_PID_FILE"), 로그: $JMETER_LOG_FILE)"
  else
    echo "로컬 jmeter 미설치 -> 클러스터 내 JMeter 컨테이너($JMETER_POD)로 실행합니다."
    kubectl -n "$NS" delete pod "$JMETER_POD" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    kubectl -n "$NS" create configmap "$JMETER_CM" --from-file=stress.jmx="$JMX_FILE" --dry-run=client -o yaml | kubectl apply -f -
    kubectl apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${JMETER_POD}
  namespace: ${NS}
spec:
  restartPolicy: Never
  containers:
    - name: jmeter
      image: alpine/jmeter:5.6.3
      args:
        - "-n"
        - "-t"
        - "/tests/stress.jmx"
        - "-JHOST=${ALB_HOST}"
        - "-JPORT=${ALB_PORT}"
        - "-JPROTOCOL=${ALB_PROTOCOL}"
        - "-JTHREADS=${threads}"
        - "-JRAMP=15"
        - "-JDURATION=${duration}"
      resources:
        requests:
          cpu: "100m"
          memory: "256Mi"
        limits:
          memory: "512Mi"
      volumeMounts:
        - name: jmx
          mountPath: /tests
  volumes:
    - name: jmx
      configMap:
        name: ${JMETER_CM}
EOF
  fi

  echo ""
  echo "장애 주입 완료. 아래 명령으로 KEDA 증설 -> Pending 누적 -> 알람을 확인하세요:"
  echo "  kubectl -n $NS get hpa,pods -l app=$DEPLOY -w"
  echo "  $0 status"
}

cmd_status() {
  echo "=== [1/5] KEDA ScaledObject & HPA ==="
  kubectl -n "$NS" get scaledobjects.keda.sh "$SCALED_OBJECT" 2>/dev/null || true
  kubectl -n "$NS" get hpa 2>/dev/null || true

  echo "=== [2/5] $DEPLOY 파드 및 Pending 현황 ==="
  kubectl -n "$NS" get pods -l "app=$DEPLOY" -o wide
  echo "--- Pending 파드 ---"
  kubectl -n "$NS" get pods -l "app=$DEPLOY" --field-selector=status.phase=Pending

  echo "=== [3/5] JMeter 부하 상태 & NodePool/NodeClaims ==="
  if [[ -f "$JMETER_PID_FILE" ]] && kill -0 "$(cat "$JMETER_PID_FILE")" 2>/dev/null; then
    echo "로컬 JMeter 실행 중 (PID: $(cat "$JMETER_PID_FILE"))"
  else
    kubectl -n "$NS" get pod "$JMETER_POD" 2>/dev/null || echo "실행 중인 JMeter 없음"
  fi
  echo "ops-nodepool limits.cpu = $(kubectl get nodepool ops-nodepool -o jsonpath='{.spec.limits.cpu}')"
  kubectl get nodeclaims

  echo "=== [4/5] Karpenter 최근 한계 초과 로그 ==="
  kubectl -n karpenter logs -l app.kubernetes.io/name=karpenter --tail=30 | grep -iE "limit|cannot|error" | tail -n 8 || true

  echo "=== [5/5] ALB & CloudWatch Alarm ($ALARM_NAME) ==="
  check_alb
  show_alarm
}

cmd_recover() {
  local target_cpu="${1:-16}"

  echo "=== [1/3] ops-nodepool CPU 상한 확장 -> ${target_cpu} vCPU ==="
  kubectl patch nodepool ops-nodepool --type=merge -p "{\"spec\":{\"limits\":{\"cpu\":\"${target_cpu}\"}}}"

  echo "=== [2/3] 신규 NodeClaim/EC2 기동 및 Pending 해소 대기 (최대 90초) ==="
  local i pending
  for i in $(seq 1 18); do
    pending=$(kubectl -n "$NS" get pods -l "app=$DEPLOY" --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l | tr -d ' ')
    echo "  [${i}/18] Pending 파드 수: ${pending}"
    if [[ "$pending" == "0" ]]; then
      break
    fi
    sleep 5
  done

  echo "=== [3/3] 복구 상태 검증 ==="
  kubectl get nodeclaims,nodes -l karpenter.sh/nodepool=ops-nodepool
  kubectl -n "$NS" get pods -l "app=$DEPLOY" -o wide
  check_alb
  show_alarm
  echo ""
  echo "JMeter 부하를 종료하고 NodePool 상한을 평상시(${NORMAL_CPU_LIMIT})로 원복하려면: $0 stop"
}

cmd_stop() {
  echo "=== [1/2] JMeter 부하 종료 및 정리 ==="
  if [[ -f "$JMETER_PID_FILE" ]]; then
    local pid
    pid=$(cat "$JMETER_PID_FILE")
    kill "$pid" 2>/dev/null || true
    rm -f "$JMETER_PID_FILE"
  fi
  kubectl -n "$NS" delete pod "$JMETER_POD" --ignore-not-found
  kubectl -n "$NS" delete configmap "$JMETER_CM" --ignore-not-found

  echo "=== [2/2] ops-nodepool CPU 상한 평상시(${NORMAL_CPU_LIMIT} vCPU) 원복 ==="
  kubectl patch nodepool ops-nodepool --type=merge -p "{\"spec\":{\"limits\":{\"cpu\":\"${NORMAL_CPU_LIMIT}\"}}}"

  echo "JMeter 종료 및 원복 완료. (1~2분 후 KEDA 축소 및 Karpenter 유휴 노드 자동 반납이 진행됩니다.)"
}

mode="${1:-}"
[[ -n "$mode" ]] || usage
verify_cluster

case "$mode" in
  check)   cmd_check ;;
  inject)  cmd_inject "${2:-180}" "${3:-500}" ;;
  status)  cmd_status ;;
  recover) cmd_recover "${2:-16}" ;;
  stop)    cmd_stop ;;
  *)       usage ;;
esac
