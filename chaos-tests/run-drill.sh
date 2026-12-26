#!/usr/bin/env bash
set -euo pipefail
umask 077
state="${XDG_STATE_HOME:-$HOME/.local/state}/aiops-oom"
mode=${1:-start}
if [[ $mode == status ]]; then
  if [[ ! -s $state/status ]]; then echo "No run recorded in $state"; exit 1; fi
  cat "$state/status"
  if [[ -f $state/worker.log ]]; then
    while IFS= read -r line; do
      case "$line" in
        *"Drill ready"*|*"Injection in 15"*|*"One injection"*|"") continue ;;
      esac
      printf '%s\n' "$line"
    done <"$state/worker.log" | sed -E 's/(currencyservice|paymentservice)(-[a-z0-9-]+)?/[app]/g' | tail -n 8
  fi
  exit 0
fi
mkdir -p "$state"
if [[ $mode == _worker ]]; then
  stage="cluster verification"
  trap 'rc=$?; if ((rc)); then echo "Stopped during $stage (exit $rc). No automatic retry." >"$state/status"; fi' EXIT
fi
ctx=arn:aws:eks:ap-northeast-2:181438959968:cluster/dev-aiops-seoul-eks-svc-cluster-01
if [[ ${1:-} == setup ]]; then
  umask 077
  dir=$(mktemp -d "$HOME/.kube/aiops-drill.XXXXXXXX")
  cfg="$dir/config"
  aws eks update-kubeconfig --region ap-northeast-2 --name "${ctx##*/}" --kubeconfig "$cfg" --alias "$ctx" >/dev/null
  export KUBECONFIG="$cfg"
fi
if ! current=$(kubectl config current-context); then
  echo 'Cannot read kubeconfig. Run ./run-drill.sh setup for an isolated config.' >&2
  exit 1
fi
target=$(kubectl --context "$current" config view --minify -o jsonpath='{.contexts[0].context.cluster}')
# Context names are labels. Verify a renamed cluster against EKS before any mutation.
if [[ $target != "$ctx" || ${1:-start} == _worker || ${1:-start} == check || $mode == stop ]]; then
  server=$(kubectl --context "$current" config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  if ! info=$(aws eks describe-cluster --region ap-northeast-2 --name "${ctx##*/}" --query 'cluster.[arn,endpoint]' --output text --no-cli-pager); then
    echo 'Cannot verify cluster alias. Run ./run-drill.sh setup and use the printed export command.' >&2
    exit 1
  fi
  read -r arn endpoint <<< "$info"
  if [[ $arn != "$ctx" || -z $server || $server != "$endpoint" ]]; then
    printf 'Wrong cluster. Context: %s, cluster: %s. Expected %s\n' "$current" "$target" "$ctx" >&2
    exit 1
  fi
fi
k() { kubectl --context "$current" --request-timeout=12s -n application "$@"; }
if [[ ${1:-} == setup ]]; then
  k get pods -o name >/dev/null
  printf 'export KUBECONFIG=%q\n' "$cfg"
  exit 0
fi

case "$mode" in
  cleanup-legacy) k delete pods -l exercise=incident-drill --field-selector=metadata.name=incident-drill --ignore-not-found; exit ;;
  check|start|_worker|stop) ;;
  *) echo "Usage: $0 [setup|check|start|status|stop|cleanup-legacy]"; exit 2 ;;
esac
backup="$state/deployment.pending"
if [[ $mode == start ]]; then
  exec 9>"$state/lock"
  flock -n 9 || { echo "Drill already active"; exit 1; }
  [[ ! -e $backup ]] || { echo "Recovery pending. Run $0 stop"; exit 1; }
  rm -f "$state/cancel"
  echo "Checking prerequisites" >"$state/status"
  nohup bash "$0" _worker "$current" </dev/null >"$state/worker.log" 2>&1 &
  echo "Background check started. Use $0 status"
  exit 0
fi
report() { echo "$1" >"$state/status"; }
inspect() {
  k get deployment "$app" -o jsonpath='{.metadata.uid}{" "}{.metadata.generation}{" "}{.spec.template.spec.containers[0].resources.requests.memory}{" "}{.spec.template.spec.containers[0].resources.limits.memory}{" "}{.spec.replicas}{" "}{.status.readyReplicas}{" "}{.spec.template.spec.containers[*].name}'
}
patch_memory() {
  local path=/spec/template/spec/containers/0
  k patch deployment "$app" --type=json "${@:5}" -p "[
    {\"op\":\"test\",\"path\":\"/metadata/uid\",\"value\":\"$uid\"},
    {\"op\":\"test\",\"path\":\"/metadata/generation\",\"value\":$gen},
    {\"op\":\"test\",\"path\":\"$path/name\",\"value\":\"$app\"},
    {\"op\":\"test\",\"path\":\"$path/resources/requests/memory\",\"value\":\"$1\"},
    {\"op\":\"test\",\"path\":\"$path/resources/limits/memory\",\"value\":\"$2\"},
    {\"op\":\"replace\",\"path\":\"$path/resources/requests/memory\",\"value\":\"$3\"},
    {\"op\":\"replace\",\"path\":\"$path/resources/limits/memory\",\"value\":\"$4\"}
  ]" >/dev/null
}
restore() {
  read -r app uid original req lim <"$backup" || return 1
  [[ $app == currencyservice || $app == paymentservice ]] || return 1
  [[ $req == 64Mi && $lim == 512Mi && $original =~ ^[0-9]+$ ]] || return 1
  local live id r l rest
  live=$(inspect) || return 1
  read -r id gen r l rest <<< "$live"
  [[ $id == "$uid" ]] || return 1
  if [[ $r != "$req" || $l != "$lim" ]]; then
    [[ $gen == "$((original+1))" && $r == 12Mi && $l == 12Mi ]] || return 1
    patch_memory 12Mi 12Mi "$req" "$lim" || return 1
  fi
  k rollout status "deployment/$app" --timeout=90s --request-timeout=100s >/dev/null || return 1
  mv "$backup" "$state/deployment.last" || return 1
}
if [[ $mode == stop ]]; then
  exec 9>"$state/lock"
  touch "$state/cancel"
  flock -w 140 9 || { echo "Worker busy. Check status."; exit 1; }
  if [[ -f $backup ]]; then
    restore || { echo "Restore not confirmed. Inspect $backup"; exit 1; }
    report "Restored and rollout verified."
  fi
  echo "No pending deployment change."
  exit 0
fi
finish() {
  local rc=$?
  trap - EXIT INT TERM
  if [[ -f $backup ]]; then
    report "$result Restoring..."
    if restore; then report "$result Restored and rollout verified."
    else report "Recovery unconfirmed. Run ./run-drill.sh stop. Backup: $backup"; exit 1; fi
  elif ((rc)); then report "Stopped during $stage. No injection."; fi
  exit "$rc"
}
if [[ $mode == _worker ]]; then
  [[ $current == "$2" ]] && flock -n 9 || exit 1
  [[ ! -e $backup ]] || exit 1
  result="OOM not confirmed."
  trap finish EXIT
  trap 'exit 1' INT TERM
fi
stage="Deployment preflight"
apps=(currencyservice paymentservice)
first=$((RANDOM % 2))
eligible=0
for index in "$first" "$((1-first))"; do
  app=${apps[index]}
  live=$(inspect) || continue
  read -r uid gen req lim replicas ready names <<< "$live"
  [[ $replicas == 1 && $ready == 1 && $names == "$app" && $req == 64Mi && $lim == 512Mi ]] || continue
  k rollout status "deployment/$app" --timeout=5s >/dev/null || continue
  patch_memory "$req" "$lim" 12Mi 12Mi --dry-run=server || continue
  eligible=$((eligible+1))
  if [[ $mode == _worker ]]; then break; fi
done
echo "Eligible deployments: $eligible/2"
((eligible > 0)) || exit 1
if [[ $mode == check ]]; then echo "Server dry-run only. No change."; exit 0; fi
pods() {
  k get pods -l "app=$app" -o jsonpath='{range .items[*]}{.metadata.uid}{" "}{.spec.containers[0].resources.limits.memory}{" "}{.status.containerStatuses[0].lastState.terminated.reason}{" "}{.status.containerStatuses[0].state.terminated.reason}{"\n"}{end}'
}
report "Ready. Change in 15 seconds."
sleep 15
old=$(pods)
[[ -n $old && $(inspect) == "$live" ]] || exit 1
if [[ -e $state/cancel ]]; then report "Cancelled."; exit 0; fi
printf '%s %s %s %s %s\n' "$app" "$uid" "$gen" "$req" "$lim" >"$backup.tmp"
mv "$backup.tmp" "$backup"
patch_memory "$req" "$lim" 12Mi 12Mi
report "Deployment updated. Waiting up to 120 seconds for OOMKilled."
start=$SECONDS
confirmed=0
while ((SECONDS-start < 900)); do
  [[ ! -e $state/cancel ]] || break
  now=$(inspect)
  [[ $now == "$uid $((gen+1)) 12Mi 12Mi "* ]] || break
  if ((confirmed == 0)); then
    records=$(pods)
    while read -r id limit last currentReason; do
      [[ -n $id && $old != *"$id"* && $limit == 12Mi ]] || continue
      if [[ $last == OOMKilled || $currentReason == OOMKilled ]]; then
        confirmed=1
        result="OOMKilled confirmed."
        report "$result Recovery scheduled 15 minutes after injection."
        break
      fi
    done <<< "$records"
    if ((confirmed == 0 && SECONDS-start >= 120)); then break; fi
  fi
  sleep 4
done
