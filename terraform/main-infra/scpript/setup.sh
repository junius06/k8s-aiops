#!/bin/bash
set -euo pipefail

# ==========================================
# 0. 기본 변수 설정
# ==========================================
CLUSTER_NAME="dev-aiops-seoul-eks-svc-cluster-01"
REGION="ap-northeast-2"
ACCOUNT_ID="181438959968"
ECR_URI="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"

# ==========================================
# 1. 스크립트 실행 환경 확인
# ==========================================
case "$(uname -s)" in
  Darwin)
    os=macOS
    ;;
  MINGW*|MSYS*|CYGWIN*)
    os=Windows
    ;;
  Linux*)
    os=Linux
    if grep -qi microsoft /proc/version || [[ -n ${WSL_DISTRO_NAME:-} ]]; then
      os=WSL
    fi
    ;;
  *)
    echo "Unsupported OS" >&2
    exit 1
    ;;
esac

# ==========================================
# 2. 전역 바이너리 설치 (/usr/local/bin)
# ==========================================
case "$os" in
  macOS)
    brew install kubectx
    brew install k9s
    brew install eks-node-viewer
    brew install kube-ps1
    ;;

  Windows)
    # kubectx & kubens
    sudo curl -fsSLo /usr/local/bin/kubectx https://raw.githubusercontent.com/ahmetb/kubectx/refs/heads/master/kubectx
    sudo curl -fsSLo /usr/local/bin/kubens https://raw.githubusercontent.com/ahmetb/kubectx/refs/heads/master/kubens
    sudo chmod +x /usr/local/bin/kubectx /usr/local/bin/kubens

    K9S_VERSION=$(curl -fsSL https://api.github.com/repos/derailed/k9s/releases/latest | jq -r '.tag_name')
    curl -fsSLo /tmp/k9s_Linux_amd64.tar.gz "https://github.com/derailed/k9s/releases/download/${K9S_VERSION}/k9s_Linux_amd64.tar.gz"
    sudo tar xfz /tmp/k9s_Linux_amd64.tar.gz -C /usr/local/bin k9s
    rm -f /tmp/k9s_Linux_amd64.tar.gz

    sudo curl -fsSLo /usr/local/bin/eks-node-viewer https://github.com/awslabs/eks-node-viewer/releases/download/v0.7.4/eks-node-viewer_Linux_x86_64
    sudo chmod +x /usr/local/bin/eks-node-viewer

    mkdir -p "$HOME/.kube-ps1"
    curl -fsSLo "$HOME/.kube-ps1/kube-ps1.sh" https://raw.githubusercontent.com/jonmosco/kube-ps1/master/kube-ps1.sh
    ;;

  Linux)
    ;;

  *)
    ;;
esac

# ==========================================
# 3. EKS Token Caching
# ==========================================


# ==========================================
# 4. 자동완성
# ==========================================
case "$os" in
  macOS)
    os_shell="zshrc"
    ;;
  Windows)
    ;;
  Linux)
    os_shell="bashrc"
    ;;
esac

if ! grep -q "# === KUBECTL_ALIASES ===" "$HOME/.$os_shell"; then
  cat << 'EOF' >> "$HOME/.$os_shell"
# === KUBECTL_ALIASES ===
alias k='kubectl'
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
# 5. ~/.kube/config 확인
# ==========================================
# config 파일이 없는 경우
# config 파일이 있는 경우
## config 파일이 있는데, eks cluster 정보와 일치할 경우
## config 파일이 있는데, eks cluster 정보와 불일치할 경우
## eks cluster가 2개 이상이며, config 파일에는 eks cluster 정보가 하나일 경우
## eks cluster가 2개 이상이며, config 파일과 전체 일치할 경우


# ==========================================
# 5. kubeconfig 생성 및 토큰 캐싱 연동
# ==========================================
aws eks update-kubeconfig --region "${REGION}" --name "${CLUSTER_NAME}" --alias "${CLUSTER_NAME}"

CURRENT_USER=$(kubectl config view --minify -o jsonpath='{.contexts[0].context.user}')
kubectl config set-credentials "$CURRENT_USER" \
  --exec-api-version=client.authentication.k8s.io/v1beta1 \
  --exec-command=/usr/local/bin/eks-token-cache.sh \
  --exec-arg="${CLUSTER_NAME}" \
  --exec-arg="${REGION}"