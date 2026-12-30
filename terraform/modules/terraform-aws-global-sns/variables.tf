################################################################################
# SNS Topic & Subscription
################################################################################
variable "sns_info" {
  description = "SNS Topic 및 선택적 Policy/Subscription 설정 맵"
  type = map(object({
    sns_name                        = string
    sns_display_name                = optional(string, "")
    sns_fifo_topic                  = optional(bool, false)
    sns_content_based_deduplication = optional(bool, false)
    sns_kms_master_key_id           = optional(string, "")
    sns_access_policy               = optional(any, null)
    sns_delivery_policy             = optional(any, null)
    sns_tags                        = optional(map(string), {})

    sns_subscriptions = optional(list(object({
      protocol             = string
      endpoint             = string
      raw_message_delivery = optional(bool, false)
      filter_policy        = optional(any, null)
      filter_policy_scope  = optional(string, "")
    })), [])
  }))

  validation {
    condition = alltrue([
      for _, v in var.sns_info :
      !v.sns_fifo_topic || endswith(v.sns_name, ".fifo")
    ])
    error_message = "sns_fifo_topic이 true인 경우 sns_name은 .fifo로 끝나야 합니다."
  }
}
