#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/usr/local/bin:$PATH"
export HOME=/root
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export KUBECONFIG="$work/config"
readarray -t config < target.txt
aws eks update-kubeconfig --region "${config[0]}" --name "${config[1]}" --kubeconfig "$KUBECONFIG"
args=(--create-namespace --timeout "${config[4]}" --history-max "${config[5]}" --wait)
if [[ ${config[6]} == true ]]; then args+=(--atomic); fi
readarray -t services < releases.txt
(( ${#services[@]} > 0 ))
# 모든 차트의 유효성을 먼저 확인한 후 의존 서비스부터 순서대로 설치한다.
for service in "${services[@]}"; do
  [[ "$service" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]]
  [[ ",${config[2]}," == *",$service,"* ]] || {
    echo "Service not enabled for CodeDeploy: $service" >&2
    exit 1
  }
  release="${config[3]}-$service"
  (( ${#release} <= 53 ))
  helm lint "./charts/$service" --namespace application
  helm template "$release" "./charts/$service" --namespace application >/dev/null
done
for service in "${services[@]}"; do
  release="${config[3]}-$service"
  # 컨트롤러 초기 기동이나 노드 교체 중 웹훅 엔드포인트가 잠시 사라질 수 있다.
  for attempt in 1 2 3 4; do
    if helm upgrade --install "$release" "./charts/$service" --namespace application "${args[@]}" 2>&1 | tee "$work/upgrade.log"; then
      break
    fi
    if (( attempt == 4 )) || ! grep -Fq 'no endpoints available for service "aws-load-balancer-webhook-service"' "$work/upgrade.log"; then
      exit 1
    fi
    echo "Waiting for AWS Load Balancer Controller webhook before retrying $release" >&2
    sleep "$((attempt * 15))"
  done
done
