#!/usr/bin/env bash
# macOS, Linux, WSL, Git Bash에서는 ./setup.sh를 실행합니다.
# Windows PowerShell에서는 .\setup.ps1을 실행합니다.
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
set -euo pipefail

# ==========================================
# 1. 스크립트 실행 환경 확인
# ==========================================
# WSL에서도 uname은 Linux를 반환하므로 환경 변수와 커널 정보를 함께 확인합니다.
case "$(uname -s)" in
  Darwin)
    os=macOS
    ;;
  Linux*)
    if [[ -n "${WSL_DISTRO_NAME:-}" ]] || grep -qi microsoft /proc/version; then
      os=WSL
    else
      os=Linux
    fi
    ;;
  MINGW*|MSYS*|CYGWIN*)
    os=Windows
    ;;
  *)
    echo "지원하지 않는 운영체제입니다: $(uname -s)" >&2
    exit 1
    ;;
esac
echo "실행 환경: $os (Bash $BASH_VERSION)"

# 2. kubectx(클러스터 전환)와 kubens(네임스페이스 전환) 설치
# 기존에 사용자 디렉터리에 설치한 도구도 확인합니다.
export PATH="$HOME/.eks-tools/bin:$PATH"

has_command() {
  command -v "$1" >/dev/null 2>&1
}

# Linux 패키지 설치 시 일반 사용자에게만 sudo가 필요합니다.
run_as_root() {
  if (( EUID == 0 )); then
    "$@"
  elif has_command sudo; then
    sudo "$@"
  else
    echo "패키지를 설치하려면 sudo 또는 root 권한이 필요합니다." >&2
    exit 1
  fi
}

install_with_brew() {
  if ! has_command brew; then
    echo "Homebrew를 먼저 설치하세요." >&2
    exit 1
  fi
  brew install kubectx
}

if has_command kubectx && has_command kubens; then
  echo "kubectx와 kubens가 이미 설치되어 있습니다."
else
  # macOS와 Linux에서는 kubectx 패키지에 kubens도 포함됩니다.
  case "$os" in
    macOS)
      install_with_brew
      ;;
    Linux|WSL)
      # WSL도 설치된 Linux 배포판의 패키지 관리자를 사용합니다.
      if has_command apt-get; then
        run_as_root apt-get update
        run_as_root apt-get install -y kubectx
      elif has_command pacman; then
        run_as_root pacman -S --needed kubectx
      elif has_command brew; then
        install_with_brew
      else
        echo "apt-get, pacman, brew 중 하나가 필요합니다." >&2
        exit 1
      fi
      ;;
    Windows)
      # Chocolatey에서는 두 도구가 별도 패키지이므로 없는 것만 설치합니다.
      if ! has_command choco; then
        echo "Chocolatey를 먼저 설치하세요." >&2
        exit 1
      fi
      for tool in kubectx kubens; do
        if ! has_command "$tool"; then
          choco install -y "$tool"
        fi
      done
      ;;
  esac

  # 설치 후 현재 셸에서 두 명령을 모두 찾을 수 있는지 확인합니다.
  for tool in kubectx kubens; do
    if ! has_command "$tool"; then
      echo "$tool 명령을 찾을 수 없습니다. 설치 상태와 PATH를 확인하세요." >&2
      exit 1
    fi
  done
  echo "kubectx와 kubens 설치를 확인했습니다."
fi

# 3. AWS 기본 설정
# 이후 생성할 파일은 소유자만 접근하도록 하고 AWS CLI의 페이지 출력을 끕니다.
umask 077
export AWS_PAGER=""

# EKS 클러스터와 ECR 주소를 설정합니다. 이 단계에서는 AWS에 접속하지 않습니다.
CLUSTER_NAME="dev-aiops-seoul-eks-svc-cluster-01"
REGION="ap-northeast-2"
ACCOUNT_ID="181438959968"
ECR_URI="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"