#!/bin/bash
set -euo pipefail

# ==========================================
# 0. 기본 변수 설정 (Terraform templatefile 치환)
# ==========================================
CLUSTER_NAME="${env}-${project}-${region_name}-eks-svc-cluster-01"
REGION="${region}"
ACCOUNT_ID="${account_id}"
ECR_URI="$${ACCOUNT_ID}.dkr.ecr.$${REGION}.amazonaws.com"

# ==========================================
# 1. 전역 바이너리 설치 (/usr/local/bin)
# ==========================================
# kubectx & kubens
sudo curl -fsSLo /usr/local/bin/kubectx https://raw.githubusercontent.com/ahmetb/kubectx/refs/heads/master/kubectx
sudo curl -fsSLo /usr/local/bin/kubens https://raw.githubusercontent.com/ahmetb/kubectx/refs/heads/master/kubens
sudo chmod +x /usr/local/bin/kubectx /usr/local/bin/kubens

# k9s (최신 버전)
K9S_VERSION=$(curl -fsSL https://api.github.com/repos/derailed/k9s/releases/latest | jq -r '.tag_name')
curl -fsSLo /tmp/k9s_Linux_amd64.tar.gz "https://github.com/derailed/k9s/releases/download/$${K9S_VERSION}/k9s_Linux_amd64.tar.gz"
sudo tar xfz /tmp/k9s_Linux_amd64.tar.gz -C /usr/local/bin k9s
rm -f /tmp/k9s_Linux_amd64.tar.gz

# eks-node-viewer
sudo curl -fsSLo /usr/local/bin/eks-node-viewer https://github.com/awslabs/eks-node-viewer/releases/download/v0.7.4/eks-node-viewer_Linux_x86_64
sudo chmod +x /usr/local/bin/eks-node-viewer

# EKS 토큰 10분 캐싱 래퍼
sudo tee /usr/local/bin/eks-token-cache.sh > /dev/null << 'EOF'
#!/bin/bash
CLUSTER=$1
REGION=$2
CACHE="$HOME/.eks_token_$${CLUSTER}"
NOW=$(date +%s)
MTIME=0
[ -f "$CACHE" ] && MTIME=$(stat -c %Y "$CACHE" 2>/dev/null || echo 0)

if [ $((NOW - MTIME)) -gt 600 ] || [ ! -s "$CACHE" ]; then
  aws eks get-token --cluster-name "$CLUSTER" --region "$REGION" --output json > "$CACHE"
  chmod 600 "$CACHE"
fi
cat "$CACHE"
EOF
sudo chmod +x /usr/local/bin/eks-token-cache.sh

# ==========================================
# 2. 사용자 쉘 환경 설정 (kube-ps1, 자동완성)
# ==========================================
mkdir -p "$HOME/.kube-ps1"
curl -fsSLo "$HOME/.kube-ps1/kube-ps1.sh" https://raw.githubusercontent.com/jonmosco/kube-ps1/master/kube-ps1.sh

# 기본 EKS 쉘 설정 (중복 추가 방지)
if ! grep -q "# === EKS_INIT_SETUP ===" "$HOME/.bashrc"; then
  cat << 'EOF' >> "$HOME/.bashrc"

# === EKS_INIT_SETUP ===
source <(kubectl completion bash)
alias k=kubectl
complete -o default -F __start_kubectl k

_kubens_complete() {
  local cur="$${COMP_WORDS[COMP_CWORD]}"
  local cache="$HOME/.kubens_cache"
  local now=$(date +%s)
  local mtime=0
  [ -f "$cache" ] && mtime=$(stat -c %Y "$cache" 2>/dev/null || echo 0)

  if [ $((now - mtime)) -gt 3600 ] || [ ! -s "$cache" ]; then
    kubectl get ns -o jsonpath='{.items[*].metadata.name}' 2>/dev/null > "$cache"
  fi

  COMPREPLY=( $(compgen -W "$(cat "$cache" 2>/dev/null)" -- "$${cur}") )
}
complete -F _kubens_complete kubens

source ~/.kube-ps1/kube-ps1.sh
PS1='[\u@\h \W $(kube_ps1)]\$ '
EOF
fi

# kubectl 단축 명령어 추가 (중복 추가 방지)
if ! grep -q "# === KUBECTL_ALIASES ===" "$HOME/.bashrc"; then
  cat << 'EOF' >> "$HOME/.bashrc"

# === KUBECTL_ALIASES ===
alias kg='kubectl get'
alias kgp='kubectl get pods'
alias kgpa='kubectl get pods -A'
alias kgpw='kubectl get pods -o wide'
alias kgs='kubectl get svc'
alias kgd='kubectl get deploy'
alias kgn='kubectl get nodes -o wide'
alias kgi='kubectl get ingress'
alias kgns='kubectl get ns'
alias kdp='kubectl describe pod'
alias kdn='kubectl describe node'
alias kl='kubectl logs'
alias klf='kubectl logs -f'
alias kex='kubectl exec -it'
alias ka='kubectl apply -f'
alias kdel='kubectl delete'
alias kctx='kubectx'
alias kns='kubens'
EOF
fi

# ==========================================
# 3. kubeconfig 생성 및 토큰 캐싱 연동
# ==========================================
aws eks update-kubeconfig --region "$${REGION}" --name "$${CLUSTER_NAME}" --alias "$${CLUSTER_NAME}"

CURRENT_USER=$(kubectl config view --minify -o jsonpath='{.contexts[0].context.user}')
kubectl config set-credentials "$CURRENT_USER" \
  --exec-api-version=client.authentication.k8s.io/v1beta1 \
  --exec-command=/usr/local/bin/eks-token-cache.sh \
  --exec-arg="$${CLUSTER_NAME}" \
  --exec-arg="$${REGION}"
