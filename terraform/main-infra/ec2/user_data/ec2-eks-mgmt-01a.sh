#!/bin/bash
# Amazon Linux 외에 OS에 SSM Agent 설치 필요할 경우..
# dnf install -y --disablerepo="*" https://s3.${region}.amazonaws.com/amazon-ssm-${region}/latest/linux_amd64/amazon-ssm-agent.rpm
# systemctl enable amazon-ssm-agent
# systemctl start amazon-ssm-agent
systemctl restart amazon-ssm-agent

systemctl restart sshd
hostnamectl set-hostname ${ec2_name}

# Kubectl
curl -O https://s3.us-west-2.amazonaws.com/amazon-eks/1.35.6/2026-07-05/bin/linux/amd64/kubectl
sudo chmod +x ./kubectl
sudo mv ./kubectl /usr/local/bin

# Docker & jq
sudo yum install -y docker jq
sudo systemctl enable docker
sudo systemctl start docker
sudo usermod -aG docker ec2-user

# Helm - 동작 확인 필요
curl -fsSL -o get_helm.sh https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3
sudo chmod 700 get_helm.sh
sudo ./get_helm.sh
