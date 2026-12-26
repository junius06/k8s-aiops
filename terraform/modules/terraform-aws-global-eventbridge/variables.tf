################################################################################
# EventBridge Rule & Target
################################################################################
variable "eventbridge_info" {
  description = "EventBridge Rule 및 Target 설정 맵"
  type = map(object({
    eventbridge_rule_name           = string
    eventbridge_rule_description    = optional(string, "")
    eventbridge_event_bus_name      = optional(string, "default")
    eventbridge_event_pattern       = optional(any, null)
    eventbridge_schedule_expression = optional(string, "")
    eventbridge_rule_state          = optional(string, "ENABLED")
    eventbridge_rule_role_arn       = optional(string, "")
    eventbridge_rule_tags           = optional(map(string), {})

    eventbridge_targets = optional(list(object({
      target_id       = string
      arn             = string
      role_arn        = optional(string, "")
      input           = optional(any, null)
      input_path      = optional(string, "")
      dead_letter_arn = optional(string, "")

      input_transformer = optional(object({
        input_paths    = optional(map(string), null)
        input_template = string
      }), null)

      retry_policy = optional(object({
        maximum_event_age_in_seconds = optional(number, 86400)
        maximum_retry_attempts       = optional(number, 185)
      }), null)
    })), [])
  }))

  validation {
    condition = alltrue([
      for _, v in var.eventbridge_info :
      contains(["ENABLED", "DISABLED", "ENABLED_WITH_ALL_CLOUDTRAIL_MANAGEMENT_EVENTS"], v.eventbridge_rule_state)
    ])
    error_message = "eventbridge_rule_state는 ENABLED, DISABLED, ENABLED_WITH_ALL_CLOUDTRAIL_MANAGEMENT_EVENTS 중 하나여야 합니다."
  }

  validation {
    condition = alltrue([
      for _, v in var.eventbridge_info :
      (v.eventbridge_event_pattern != null) != (v.eventbridge_schedule_expression != "")
    ])
    error_message = "eventbridge_event_pattern과 eventbridge_schedule_expression 중 정확히 하나만 설정해야 합니다."
  }
}
