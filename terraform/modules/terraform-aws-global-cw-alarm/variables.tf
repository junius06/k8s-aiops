################################################################################
# CloudWatch Metric Alarm (+ 선택적 Log Metric Filter)
################################################################################
variable "cw_alarm_info" {
  description = "CloudWatch Metric Alarm 및 선택적 Log Metric Filter 설정 맵"
  type = map(object({
    cw_alarm_name                      = string
    cw_alarm_description               = optional(string, "")
    cw_alarm_comparison_operator       = string
    cw_alarm_evaluation_periods        = number
    cw_alarm_datapoints_to_alarm       = optional(number, null)
    cw_alarm_threshold                 = number
    cw_alarm_treat_missing_data        = optional(string, "notBreaching")
    cw_alarm_actions_enabled           = optional(bool, true)
    cw_alarm_namespace                 = optional(string, "")
    cw_alarm_metric_name               = optional(string, "")
    cw_alarm_period                    = optional(number, 60)
    cw_alarm_statistic                 = optional(string, "Sum")
    cw_alarm_extended_statistic        = optional(string, "")
    cw_alarm_dimensions                = optional(map(string), {})
    cw_alarm_unit                      = optional(string, "")
    cw_alarm_actions                   = optional(list(string), [])
    cw_alarm_ok_actions                = optional(list(string), [])
    cw_alarm_insufficient_data_actions = optional(list(string), [])
    cw_alarm_tags                      = optional(map(string), {})

    cw_alarm_metric_queries = optional(list(object({
      id          = string
      expression  = optional(string, "")
      label       = optional(string, "")
      return_data = optional(bool, true)
      metric = optional(object({
        metric_name = string
        namespace   = string
        period      = number
        stat        = string
        unit        = optional(string, "")
        dimensions  = optional(map(string), {})
      }), null)
    })), [])

    cw_log_metric_filter = optional(object({
      name           = string
      pattern        = string
      log_group_name = string
      metric_transformation = object({
        name          = string
        namespace     = string
        value         = optional(string, "1")
        default_value = optional(string, "0")
        unit          = optional(string, "")
      })
    }), null)
  }))

  validation {
    condition = alltrue([
      for _, v in var.cw_alarm_info :
      contains([
        "GreaterThanOrEqualToThreshold",
        "GreaterThanThreshold",
        "LessThanThreshold",
        "LessThanOrEqualToThreshold"
      ], v.cw_alarm_comparison_operator)
    ])
    error_message = "cw_alarm_comparison_operator는 유효한 CloudWatch 비교 연산자여야 합니다."
  }

  validation {
    condition = alltrue([
      for _, v in var.cw_alarm_info :
      contains(["breaching", "notBreaching", "ignore", "missing"], v.cw_alarm_treat_missing_data)
    ])
    error_message = "cw_alarm_treat_missing_data는 breaching, notBreaching, ignore, missing 중 하나여야 합니다."
  }
}
