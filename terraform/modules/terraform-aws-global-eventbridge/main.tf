locals {
  eventbridge_targets = merge(concat([{}], [
    for rule_key, rule in var.eventbridge_info : {
      for target in rule.eventbridge_targets :
      "${rule.eventbridge_rule_name}/${target.target_id}" => merge(target, {
        rule_key       = rule_key
        rule_name      = rule.eventbridge_rule_name
        event_bus_name = rule.eventbridge_event_bus_name
      })
    }
  ])...)
}

#################################
# EventBridge Rule
#################################
resource "aws_cloudwatch_event_rule" "this" {
  for_each = var.eventbridge_info

  name                = each.value.eventbridge_rule_name
  description         = each.value.eventbridge_rule_description
  event_bus_name      = each.value.eventbridge_event_bus_name
  event_pattern       = each.value.eventbridge_event_pattern != null ? jsonencode(each.value.eventbridge_event_pattern) : null
  schedule_expression = each.value.eventbridge_schedule_expression != "" ? each.value.eventbridge_schedule_expression : null
  state               = each.value.eventbridge_rule_state
  role_arn            = each.value.eventbridge_rule_role_arn != "" ? each.value.eventbridge_rule_role_arn : null

  tags = merge(
    {
      Name = each.value.eventbridge_rule_name
    },
    each.value.eventbridge_rule_tags
  )
}

#################################
# EventBridge Target
#################################
resource "aws_cloudwatch_event_target" "this" {
  for_each = local.eventbridge_targets

  rule           = aws_cloudwatch_event_rule.this[each.value.rule_key].name
  event_bus_name = aws_cloudwatch_event_rule.this[each.value.rule_key].event_bus_name
  target_id      = each.value.target_id
  arn            = each.value.arn
  role_arn       = each.value.role_arn != "" ? each.value.role_arn : null
  input          = each.value.input != null ? jsonencode(each.value.input) : null
  input_path     = each.value.input_path != "" ? each.value.input_path : null

  dynamic "input_transformer" {
    for_each = each.value.input_transformer != null ? [each.value.input_transformer] : []
    content {
      input_paths    = input_transformer.value.input_paths
      input_template = input_transformer.value.input_template
    }
  }

  dynamic "retry_policy" {
    for_each = each.value.retry_policy != null ? [each.value.retry_policy] : []
    content {
      maximum_event_age_in_seconds = retry_policy.value.maximum_event_age_in_seconds
      maximum_retry_attempts       = retry_policy.value.maximum_retry_attempts
    }
  }

  dynamic "dead_letter_config" {
    for_each = each.value.dead_letter_arn != "" ? [each.value.dead_letter_arn] : []
    content {
      arn = dead_letter_config.value
    }
  }
}
