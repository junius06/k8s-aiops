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
    echo "Namespace not enabled for CodeDeploy: $service" >&2
    exit 1
  }
  release="${config[3]}-$service"
  (( ${#release} <= 53 ))
  helm lint "./charts/$service" --namespace "$service"
  helm template "$release" "./charts/$service" --namespace "$service" >/dev/null
done
for service in "${services[@]}"; do
  release="${config[3]}-$service"
  helm upgrade --install "$release" "./charts/$service" --namespace "$service" "${args[@]}"
done
