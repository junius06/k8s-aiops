# Main Infra - 로컬 EKS 클러스터 접속 가이드

`k9s`는 클러스터 내부에 배포하는 애플리케이션이 아니라, `kubectl`과 마찬가지로 **로컬 PC에 설치해 `~/.kube/config`로 EKS 클러스터에 접속하는 터미널 UI 도구**입니다.

---

## 방법 B. WSL2(Ubuntu) 설치 및 세팅 (Windows 11 추천)

### 1. WSL2(Ubuntu) 설치 (Windows PowerShell)

1. **관리자 권한으로 PowerShell 실행** 후 아래 명령어를 입력합니다.
   ```powershell
   wsl --install
   ```
   *(기본값으로 WSL2 + Ubuntu가 자동 설치됩니다.)*

2. **PC 재부팅** 후 자동으로 Ubuntu 창이 열리면 Linux 사용자명(소문자 권장)과 비밀번호를 설정합니다.
   *(창이 열리지 않으면 시작 메뉴에서 `Ubuntu` 실행)*

3. PowerShell에서 WSL 버전이 `2`인지 확인합니다.
   ```powershell
   wsl -l -v
   ```

### 2. Ubuntu 기본 패키지 세팅 (WSL 터미널)

```bash
sudo apt update && sudo apt upgrade -y
sudo apt install -y curl unzip tar git ca-certificates jq
```

### 3. EKS 접속 도구 설치 (`aws`, `kubectl`, `k9s`)

#### ① AWS CLI v2
```bash
sudo apt install awscli
```

#### ② `kubectl` (EKS 1.35 기준)
```bash
curl -LO "https://dl.k8s.io/release/v1.35.0/bin/linux/amd64/kubectl"
sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
rm -f kubectl
kubectl version --client
```

#### ③ (선택) Helm
```bash
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
```

### 4. AWS 인증 및 EKS 클러스터 연결

```bash
# AWS 자격 증명 설정 (리전: ap-northeast-2)
aws configure          # 또는 aws configure sso / aws login
aws sts get-caller-identity

# EKS kubeconfig 등록
export AWS_ACCESS_KEY_ID=""
export AWS_SECRET_ACCESS_KEY=""
aws eks update-kubeconfig --region ap-northeast-2 --name dev-aiops-seoul-eks-svc-cluster-01

# 노드 확인 및 k9s 실행
kubectl get nodes
k9s
```

### 5. 추가 편의 세팅

- **`kubectl` 단축키(`k`) 및 탭 자동완성**:
  ```bash
  echo 'alias k=kubectl' >> ~/.bashrc
  echo 'source <(kubectl completion bash)' >> ~/.bashrc
  echo 'complete -o default -F __start_kubectl k' >> ~/.bashrc
  source ~/.bashrc
  ```
- **Windows 프로젝트 폴더 접근**: WSL 안에서 `/mnt/c/herdr/k8s-aiops` 경로로 접근할 수 있습니다.
- **VS Code 연동**: Windows VS Code에 **WSL** 확장(`ms-vscode-remote.remote-wsl`)을 설치하면 WSL 터미널과 에디터를 함께 사용할 수 있습니다.

---

## 자주 쓰는 `k9s` 단축키

| 단축키 | 동작 |
| :--- | :--- |
| `:pod`, `:node`, `:ns`, `:deploy` | 리소스 화면 전환 |
| `0` | 전체 네임스페이스 보기 |
| `l` | 선택한 파드 로그 보기 |
| `d` | 선택한 리소스 Describe 보기 |
| `s` | 선택한 컨테이너 셸 접속 |
| `Ctrl + C` | `k9s` 종료 |

---

## 접속 트러블슈팅

1. **`Unauthorized` 권한 에러**
   - `eks/eks-svc-cluster-01.yaml`의 `eks_cluster_allow_admin_access: "true"` 설정으로 클러스터를 생성한 IAM 계정에는 자동으로 Admin 권한이 부여됩니다.
   - 다른 IAM 사용자/역할로 접속하려면 `eks/eks-svc-cluster-01.yaml`의 `eks_cluster_iam_access` 항목 또는 AWS 콘솔(EKS → 액세스)에 해당 ARN을 Access Entry로 추가해야 합니다.
2. **네트워크 타임아웃**
   - `eks/eks-svc-cluster-01.yaml`에 `eks_cluster_public_endpoint_access: "true"`가 활성화되어 있고, `sg/main.csv`의 클러스터 보안 그룹에 `443/TCP ← 0.0.0.0/0` 인바운드 규칙이 열려 있는지 확인합니다.
