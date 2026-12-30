#########################################
# 모든 Root Module 공통 변수
#########################################
variable "project" {
  description = "프로젝트 식별자 (소문자 영숫자 및 하이픈 허용)"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.project))
    error_message = "project는 소문자 영숫자와 하이픈(-)만 사용할 수 있습니다."
  }
}

variable "region" {
  description = "AWS 리소스를 배포할 리전 (예: ap-northeast-2)"
  type        = string

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.region))
    error_message = "region은 유효한 AWS 리전 형식이어야 합니다. (예: ap-northeast-2)"
  }
}

variable "region_name" {
  description = "리소스 네이밍에 사용하는 리전 약어 (예: ap2, uw2)"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]+$", var.region_name))
    error_message = "region_name는 소문자 영숫자만 사용할 수 있습니다."
  }
}

variable "env" {
  description = "배포 환경 (dev, stg, prd)"
  type        = string

  validation {
    condition     = contains(["dev", "stg", "prd"], var.env)
    error_message = "env는 dev, stg, prd 중 하나여야 합니다."
  }
}

variable "account_id" {
  description = "AWS 계정 ID (12자리 숫자)"
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id는 12자리 숫자여야 합니다."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "frontend_https" {
  type    = bool
  default = false
}

variable "slack_webhook_url" {
  description = "CloudWatch Alarm -> SNS -> Lambda 알림을 전송할 Slack Incoming Webhook URL (secret.local.auto.tfvars 또는 TF_VAR_slack_webhook_url로 주입)"
  type        = string
  default     = ""
  sensitive   = true
}
