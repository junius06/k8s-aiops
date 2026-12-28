#################################
# CloudWatch Log Metric Filter (선택적)
# Log Group 기반 알람(TASK-03/04/05 등)에서 사용
#################################
resource "aws_cloudwatch_log_metric_filter" "this" {
  for_each = {
    for k, v in var.cw_alarm_info :
    k => v.cw_log_metric_filter
    if v.cw_log_metric_filter != null
  }

  name           = each.value.name
  pattern        = each.value.pattern
  log_group_name = each.value.log_group_name

  metric_transformation {
    name          = each.value.metric_transformation.name
    namespace     = each.value.metric_transformation.namespace
    value         = each.value.metric_transformation.value
    default_value = each.value.metric_transformation.default_value
    unit          = each.value.metric_transformation.unit != "" ? each.value.metric_transformation.unit : null
  }
}

#################################
# CloudWatch Metric Alarm
#################################
resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = var.cw_alarm_info

  alarm_name          = each.value.cw_alarm_name
  alarm_description   = each.value.cw_alarm_description
  comparison_operator = each.value.cw_alarm_comparison_operator
  evaluation_periods  = each.value.cw_alarm_evaluation_periods
  datapoints_to_alarm = each.value.cw_alarm_datapoints_to_alarm
  threshold           = each.value.cw_alarm_threshold
  treat_missing_data  = each.value.cw_alarm_treat_missing_data
  actions_enabled     = each.value.cw_alarm_actions_enabled

  # 단일 메트릭 알람 설정 (metric_query 미사용 시)
  namespace          = length(each.value.cw_alarm_metric_queries) == 0 ? each.value.cw_alarm_namespace : null
  metric_name        = length(each.value.cw_alarm_metric_queries) == 0 ? each.value.cw_alarm_metric_name : null
  period             = length(each.value.cw_alarm_metric_queries) == 0 ? each.value.cw_alarm_period : null
  statistic          = length(each.value.cw_alarm_metric_queries) == 0 && each.value.cw_alarm_extended_statistic == "" ? each.value.cw_alarm_statistic : null
  extended_statistic = length(each.value.cw_alarm_metric_queries) == 0 && each.value.cw_alarm_extended_statistic != "" ? each.value.cw_alarm_extended_statistic : null
  dimensions         = length(each.value.cw_alarm_metric_queries) == 0 && length(each.value.cw_alarm_dimensions) > 0 ? each.value.cw_alarm_dimensions : null
  unit               = length(each.value.cw_alarm_metric_queries) == 0 && each.value.cw_alarm_unit != "" ? each.value.cw_alarm_unit : null

  # 복합 메트릭 쿼리 (Metric Math 사용 시)
  dynamic "metric_query" {
    for_each = each.value.cw_alarm_metric_queries
    content {
      id          = metric_query.value.id
      expression  = metric_query.value.expression != "" ? metric_query.value.expression : null
      label       = metric_query.value.label != "" ? metric_query.value.label : null
      return_data = metric_query.value.return_data

      dynamic "metric" {
        for_each = metric_query.value.metric != null ? [metric_query.value.metric] : []
        content {
          metric_name = metric.value.metric_name
          namespace   = metric.value.namespace
          period      = metric.value.period
          stat        = metric.value.stat
          unit        = metric.value.unit != "" ? metric.value.unit : null
          dimensions  = length(metric.value.dimensions) > 0 ? metric.value.dimensions : null
        }
      }
    }
  }

  alarm_actions             = each.value.cw_alarm_actions
  ok_actions                = each.value.cw_alarm_ok_actions
  insufficient_data_actions = each.value.cw_alarm_insufficient_data_actions

  tags = merge(
    {
      Name = each.value.cw_alarm_name
    },
    each.value.cw_alarm_tags
  )

  depends_on = [aws_cloudwatch_log_metric_filter.this]
}
