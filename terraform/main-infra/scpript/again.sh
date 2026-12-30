#!/bin/bash

rm -rf ~/.kube

CLUSTER_NAME="dev-aiops-seoul-eks-svc-cluster-01"
REGION="ap-northeast-2"
ACCOUNT_ID="181438959968"

aws eks update-kubeconfig --region "${REGION}" --name "${CLUSTER_NAME}" --alias "${CLUSTER_NAME}"

CURRENT_USER=$(kubectl config view --minify -o jsonpath='{.contexts[0].context.user}')
kubectl config set-credentials "$CURRENT_USER" \
  --exec-api-version=client.authentication.k8s.io/v1beta1 \
  --exec-command=/usr/local/bin/eks-token-cache.sh \
  --exec-arg="${CLUSTER_NAME}" \
  --exec-arg="${REGION}"
