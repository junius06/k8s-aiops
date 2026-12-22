variable "release_name" {
  description = "Helm 릴리즈 이름"
  type        = string
}

variable "namespace" {
  description = "Helm 릴리즈를 배포할 Kubernetes 네임스페이스"
  type        = string
}

variable "create_namespace" {
  description = "네임스페이스가 없을 경우 자동 생성 여부"
  type        = bool
  default     = true
}

variable "repository" {
  description = "원격 Helm 차트 리포지토리 URL (로컬 차트 사용 시 null)"
  type        = string
  default     = null
}

variable "chart" {
  description = "배포할 Helm 차트 이름 또는 로컬 차트 경로"
  type        = string
}

variable "chart_version" {
  description = "원격 Helm 차트 버전 (로컬 차트 사용 시 null)"
  type        = string
  default     = null
}

variable "values" {
  description = "Helm values YAML 문자열 리스트"
  type        = list(string)
  default     = []
}

variable "atomic" {
  description = "설치/업그레이드 실패 시 자동 롤백 여부"
  type        = bool
  default     = true
}

variable "wait" {
  description = "리소스가 Ready 상태가 될 때까지 대기 여부"
  type        = bool
  default     = true
}

variable "cleanup_on_fail" {
  description = "업그레이드 실패 시 새로 생성된 리소스 정리 여부"
  type        = bool
  default     = true
}

variable "timeout" {
  description = "Helm 작업 타임아웃 (초)"
  type        = number
  default     = 300
}
