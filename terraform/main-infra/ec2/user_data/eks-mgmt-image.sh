#!/bin/bash
set -euo pipefail

# ==========================================
# 0. 기본 변수 설정 (Terraform templatefile 치환)
# ==========================================
REGION="${region}"
ACCOUNT_ID="${account_id}"
ECR_URI="$${ACCOUNT_ID}.dkr.ecr.$${REGION}.amazonaws.com"

# ==========================================
# 1. Docker 데몬 확인 및 ECR 로그인
# ==========================================
sudo systemctl is-active --quiet docker || sudo systemctl start docker

aws ecr get-login-password --region "$${REGION}" | \
  sudo docker login --username AWS --password-stdin "$${ECR_URI}"

# ==========================================
# 2. 이미지 Pull -> Tag -> Push
# ==========================================
# nginx
sudo docker pull --platform linux/amd64 nginx:latest
sudo docker tag nginx:latest "$${ECR_URI}/nginx:latest"
sudo docker push "$${ECR_URI}/nginx:latest"

# karpenter
sudo docker pull public.ecr.aws/karpenter/controller:1.14.1
sudo docker tag public.ecr.aws/karpenter/controller:1.14.1 "$${ECR_URI}/karpenter:1.14.1"
sudo docker push "$${ECR_URI}/karpenter:1.14.1"

# aws-load-balancer-controller
sudo docker pull public.ecr.aws/eks/aws-load-balancer-controller:v3.7.0
sudo docker tag public.ecr.aws/eks/aws-load-balancer-controller:v3.7.0 "$${ECR_URI}/aws-load-balancer-controller:v3.7.0"
sudo docker push "$${ECR_URI}/aws-load-balancer-controller:v3.7.0"

# argo-cd global
sudo docker pull quay.io/argoproj/argocd:v3.6.3
sudo docker tag quay.io/argoproj/argocd:v3.6.3 "$${ECR_URI}/argo-cd:argocd-v3.6.3"
sudo docker push "$${ECR_URI}/argo-cd:argocd-v3.6.3"

# argo-cd dex
sudo docker pull ghcr.io/dexidp/dex:v2.46.1
sudo docker tag ghcr.io/dexidp/dex:v2.46.1 "$${ECR_URI}/argo-cd:dex-v2.46.1"
sudo docker push "$${ECR_URI}/argo-cd:dex-v2.46.1"

# argo-cd redis
sudo docker pull public.ecr.aws/docker/library/redis:8.6.4-alpine
sudo docker tag public.ecr.aws/docker/library/redis:8.6.4-alpine "$${ECR_URI}/argo-cd:redis-8.6.4-alpine"
sudo docker push "$${ECR_URI}/argo-cd:redis-8.6.4-alpine"

echo "=== 모든 이미지 ECR 푸시 완료 ==="
