################################################################################
# CloudWatch Log Group
################################################################################
variable "cw_log_group_info" {
  description = "CloudWatch Log Group 및 선택적 리소스 정책/구독 필터 설정 맵"
  type = map(object({
    cw_log_group_name              = string
    cw_log_group_retention_in_days = optional(number, 14)
    cw_log_group_class             = optional(string, "STANDARD")
    cw_log_group_kms_key_arn       = optional(string, "")
    cw_log_group_skip_destroy      = optional(bool, false)
    cw_log_group_tags              = optional(map(string), {})

    cw_log_group_resource_policy = optional(object({
      policy_name     = string
      policy_document = any
    }), null)

    cw_log_group_subscription_filters = optional(list(object({
      name            = string
      role_arn        = optional(string, "")
      filter_pattern  = optional(string, "")
      destination_arn = string
      distribution    = optional(string, "")
    })), [])
  }))

  validation {
    condition = alltrue([
      for _, v in var.cw_log_group_info :
      contains(["STANDARD", "INFREQUENT_ACCESS", "DELIVERY"], v.cw_log_group_class)
    ])
    error_message = "cw_log_group_class는 STANDARD, INFREQUENT_ACCESS, DELIVERY 중 하나여야 합니다."
  }
}
