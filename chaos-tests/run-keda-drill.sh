#!/usr/bin/env bash
set -euo pipefail
umask 077
state="${XDG_STATE_HOME:-$HOME/.local/state}/aiops-keda-oom"
namespace=application
normal=512Mi
fault=12Mi
profile=()
if [[ ${1:-} == simple-nginx ]]; then
  shift
  profile=(simple-nginx)
  state="$state-simple-nginx"
  namespace=default
  normal=128Mi
  fault=6Mi
fi
mode=${1:-check}
if [[ $mode == status ]]; then
  if [[ ! -s $state/status ]]; then echo "No run recorded in $state"; exit 1; fi
  cat "$state/status"
  if [[ $(<"$state/status") == Stopped* && -s $state/worker.log ]]; then
    tail -n 20 "$state/worker.log"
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
  echo 'Cannot read kubeconfig. Run ./run-keda-drill.sh setup for an isolated config.' >&2
  exit 1
fi
# Context names are labels. Verify a renamed cluster against EKS before any mutation.
if [[ $mode != setup ]]; then
  server=$(kubectl --context "$current" config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  if ! info=$(aws eks describe-cluster --region ap-northeast-2 --name "${ctx##*/}" --query 'cluster.[arn,endpoint]' --output text --no-cli-pager); then
    echo 'Cannot verify cluster alias. Run ./run-keda-drill.sh setup and use the printed export command.' >&2
    exit 1
  fi
  read -r arn endpoint <<< "$info"
  if [[ $arn != "$ctx" || -z $server || $server != "$endpoint" ]]; then
    printf 'Wrong cluster. Context: %s, expected: %s\n' "$current" "$ctx" >&2
    exit 1
  fi
fi
k() { kubectl --context "$current" --request-timeout=12s -n "$namespace" "$@"; }
if [[ ${1:-} == setup ]]; then
  k get pods -o name >/dev/null
  printf 'export KUBECONFIG=%q\n' "$cfg"
  exit 0
fi

case "$mode" in
  check|start|_worker|stop) ;;
  *) echo "Usage: $0 [simple-nginx] [setup|check|start|status|stop]"; exit 2 ;;
esac
backup="$state/deployment.pending"
if [[ $mode == start ]]; then
  exec 9>"$state/lock"
  flock -n 9 || { echo "Drill already active"; exit 1; }
  [[ ! -e $backup ]] || { echo "Recovery pending. Run $0 ${profile[*]} stop"; exit 1; }
  rm -f "$state/cancel"
  echo "Checking prerequisites" >"$state/status"
  nohup bash "$0" "${profile[@]}" _worker "$current" </dev/null >"$state/worker.log" 2>&1 &
  echo "Background check started. Use $0 ${profile[*]} status"
  exit 0
fi
report() { echo "$1" >"$state/status"; }
inspect() {
  k get deployment "$app" -o jsonpath='{.metadata.uid}{" "}{.metadata.generation}{" "}{.spec.template.spec.containers[0].resources.requests.memory}{" "}{.spec.template.spec.containers[0].resources.limits.memory}{" "}{.spec.replicas}{" "}{.status.readyReplicas}{" "}{.spec.template.spec.containers[*].name}'
}
patch_memory() {
  local path=/spec/template/spec/containers/0 container=$app
  if [[ $namespace == default ]]; then container=nginx; fi
  k patch deployment "$app" --type=json "${@:5}" -p "[
    {\"op\":\"test\",\"path\":\"/metadata/uid\",\"value\":\"$uid\"},
    {\"op\":\"test\",\"path\":\"/metadata/generation\",\"value\":$gen},
    {\"op\":\"test\",\"path\":\"$path/name\",\"value\":\"$container\"},
    {\"op\":\"test\",\"path\":\"$path/resources/requests/memory\",\"value\":\"$1\"},
    {\"op\":\"test\",\"path\":\"$path/resources/limits/memory\",\"value\":\"$2\"},
    {\"op\":\"replace\",\"path\":\"$path/resources/requests/memory\",\"value\":\"$3\"},
    {\"op\":\"replace\",\"path\":\"$path/resources/limits/memory\",\"value\":\"$4\"}
  ]" >/dev/null
}
allowed() {
  if [[ $namespace == default ]]; then
    [[ $1 == simple-nginx-deployment ]]
    return
  fi
  case "$1" in
    frontend|adservice|cartservice|checkoutservice|currencyservice|emailservice|paymentservice|productcatalogservice|recommendationservice|shippingservice|shoppingassistantservice) return 0 ;;
    *) return 1 ;;
  esac
}

# Require a ready ScaledObject and its own HPA. Active=False may simply mean idle.
scaler() {
  local soid kind name ready paused owner hkind htarget scaling
  local obj h
  obj=$(k get scaledobjects.keda.sh "$so" -o jsonpath='{.metadata.uid}{"|"}{.spec.scaleTargetRef.kind}{"|"}{.spec.scaleTargetRef.name}{"|"}{.status.hpaName}{"|"}{.status.conditions[?(@.type=="Ready")].status}{"|"}{.status.conditions[?(@.type=="Paused")].status}') || return 1
  IFS='|' read -r soid kind name hname ready paused <<< "$obj"
  [[ -n $soid && ${kind:-Deployment} == Deployment && $name == "$app" && -n $hname && $ready == True && $paused != True ]] || {
    echo "$so: expected ready, unpaused Deployment with HPA. kind=${kind:-Deployment} ready=${ready:-missing} paused=${paused:-unset} hpa=${hname:-missing}"
    return 1
  }
  h=$(k get hpa "$hname" -o jsonpath='{.metadata.ownerReferences[?(@.kind=="ScaledObject")].uid}{"|"}{.spec.scaleTargetRef.kind}{"|"}{.spec.scaleTargetRef.name}{"|"}{.status.conditions[?(@.type=="ScalingActive")].status}') || return 1
  IFS='|' read -r owner hkind htarget scaling <<< "$h"
  [[ $owner == "$soid" && $hkind == Deployment && $htarget == "$app" && $scaling == True ]] || {
    echo "$so: HPA=$hname target=$hkind/$htarget ScalingActive=${scaling:-missing}"
    if [[ $owner != "$soid" ]]; then echo "$so: HPA owner UID mismatch"; fi
    return 1
  }
}
restore() {
  read -r app uid original req lim <"$backup" || return 1
  allowed "$app" || return 1
  [[ $req == 64Mi && $lim == "$normal" && $original =~ ^[0-9]+$ ]] || return 1
  local live id r l rest
  live=$(inspect) || return 1
  read -r id gen r l rest <<< "$live"
  [[ $id == "$uid" ]] || return 1
  if [[ $r != "$req" || $l != "$lim" ]]; then
    [[ ( $r == $fault || $r == "$req" ) && ( $l == $fault || $l == "$lim" ) ]] || return 1
    patch_memory "$r" "$l" "$req" "$lim" || return 1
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
    else report "Recovery unconfirmed. Run ./run-keda-drill.sh ${profile[*]} stop. Backup: $backup"; exit 1; fi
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
stage="KEDA preflight (see worker.log)"
objects=$(k get scaledobjects.keda.sh -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.scaleTargetRef.name}{"\n"}{end}')
[[ -n $objects ]] || { echo "No ScaledObject in $namespace. Check: kubectl get scaledobjects.keda.sh -A"; exit 1; }
eligible=0
while read -r so app; do
  allowed "$app" || { echo "$so: unsupported target $app"; continue; }
  expected=$app
  if [[ $namespace == default ]]; then
    [[ $so == simple-nginx-keda ]] || continue
    expected=nginx
  fi
  scaler || continue
  live=$(inspect) || continue
  read -r uid gen req lim replicas ready names <<< "$live"
  if [[ ! $replicas =~ ^[1-9][0-9]*$ || $ready != "$replicas" || $names != "$expected" || $req != 64Mi || $lim != "$normal" ]]; then
    echo "$app: ready=$ready/$replicas containers=$names request=$req limit=$lim; expected all ready, one matching container, 64Mi/$normal"
    continue
  fi
  k rollout status "deployment/$app" --timeout=5s >/dev/null || { echo "$app: rollout incomplete"; continue; }
  patch_memory "$req" "$lim" $fault $fault --dry-run=server || { echo "$app: server dry-run failed"; continue; }
  eligible=$((eligible+1))
  if ((RANDOM % eligible == 0)); then chosen=$app; chosen_so=$so; baseline=$live; fi
done <<< "$objects"
echo "Eligible KEDA deployments: $eligible"
((eligible > 0)) || { echo "Check ScaledObject Ready, HPA ScalingActive, replica readiness and memory settings."; exit 1; }
if [[ $mode == check ]]; then echo "Server dry-run only. No change."; exit 0; fi
app=$chosen
so=$chosen_so
live=$baseline
read -r uid gen req lim replicas ready names <<< "$live"
pods() {
  k get pods -l "app=${profile[0]:-$app}" -o jsonpath='{range .items[*]}{.metadata.uid}{" "}{.spec.containers[0].resources.limits.memory}{" "}{.status.containerStatuses[0].lastState.terminated.reason}{" "}{.status.containerStatuses[0].state.terminated.reason}{"\n"}{end}'
}
report "Ready. Change in 15 seconds."
sleep 15
scaler
old=$(pods)
[[ -n $old && $(inspect) == "$live" ]] || exit 1
if [[ -e $state/cancel ]]; then report "Cancelled."; exit 0; fi
printf '%s %s %s %s %s\n' "$app" "$uid" "$gen" "$req" "$lim" >"$backup.tmp"
mv "$backup.tmp" "$backup"
patch_memory "$req" "$lim" $fault $fault
report "Deployment updated. Waiting up to 120 seconds for OOMKilled."
start=$SECONDS
confirmed=0
next_sample=0
echo "elapsed current / desired / max" >"$state/replicas.log"
while ((SECONDS-start < 1800)); do
  [[ ! -e $state/cancel ]] || break
  now=$(inspect)
  if (( (SECONDS-start) >= next_sample )); then
    printf "%ss " "$((SECONDS-start))" >>"$state/replicas.log"
    k get hpa "$hname" -o jsonpath='{.status.currentReplicas}{" / "}{.status.desiredReplicas}{" / "}{.spec.maxReplicas}{"\n"}' >>"$state/replicas.log"
    next_sample=$((SECONDS-start+15))
  fi
  [[ $now == "$uid "* && $now == *" $fault $fault "* ]] || break
  if ((confirmed == 0)); then
    records=$(pods)
    while read -r id limit last currentReason; do
      [[ -n $id && $old != *"$id"* && $limit == $fault ]] || continue
      if [[ $last == OOMKilled || $currentReason == OOMKilled ]]; then
        confirmed=1
        result="OOMKilled confirmed."
        report "$result Recovery scheduled 30 minutes after injection."
        break
      fi
    done <<< "$records"
    if ((confirmed == 0 && SECONDS-start >= 120)); then break; fi
  fi
  sleep 4
done

