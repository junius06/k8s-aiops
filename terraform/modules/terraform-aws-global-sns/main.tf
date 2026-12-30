resource "aws_sns_topic" "this" {
  for_each = { for k, v in var.sns_info : k => v if v.sns_name != "" }

  name = each.value.sns_name
  # policy          = jsonencode(each.value.sns_access_policy)
  # delivery_policy = jsonencode(each.value.sns_delivery_policy)
  tags = each.value.sns_tags
}