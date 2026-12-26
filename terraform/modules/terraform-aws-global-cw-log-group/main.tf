locals {
  subscription_filters = merge(concat([{}], [
    for k, v in var.cw_log_group_info : {
      for sf in v.cw_log_group_subscription_filters :
      "${v.cw_log_group_name}/${sf.name}" => merge(sf, {
        log_group_key  = k
        log_group_name = v.cw_log_group_name
      })
    }
  ])...)
}

#################################
# CloudWatch Log Group
#################################
resource "aws_cloudwatch_log_group" "this" {
  for_each = var.cw_log_group_info

  name              = each.value.cw_log_group_name
  retention_in_days = each.value.cw_log_group_retention_in_days
  log_group_class   = each.value.cw_log_group_class
  kms_key_id        = each.value.cw_log_group_kms_key_arn != "" ? each.value.cw_log_group_kms_key_arn : null
  skip_destroy      = each.value.cw_log_group_skip_destroy

  tags = merge(
    {
      Name = each.value.cw_log_group_name
    },
    each.value.cw_log_group_tags
  )
}

#################################
# CloudWatch Log Resource Policy
#################################
resource "aws_cloudwatch_log_resource_policy" "this" {
  for_each = {
    for k, v in var.cw_log_group_info :
    k => v.cw_log_group_resource_policy
    if v.cw_log_group_resource_policy != null
  }

  policy_name     = each.value.policy_name
  policy_document = jsonencode(each.value.policy_document)

  depends_on = [aws_cloudwatch_log_group.this]
}

#################################
# CloudWatch Log Group Subscription Filter
#################################
resource "aws_cloudwatch_log_subscription_filter" "this" {
  for_each = local.subscription_filters

  name            = each.value.name
  role_arn        = each.value.role_arn != "" ? each.value.role_arn : null
  log_group_name  = aws_cloudwatch_log_group.this[each.value.log_group_key].name
  filter_pattern  = each.value.filter_pattern
  destination_arn = each.value.destination_arn
  distribution    = each.value.distribution != "" ? each.value.distribution : null
}
