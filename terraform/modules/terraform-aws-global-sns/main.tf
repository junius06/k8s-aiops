terraform {
  required_providers {
    aws = { source = "hashicorp/aws" }
  }
}

locals {
  sns_subscriptions = merge(concat([{}], [
    for topic_key, topic in var.sns_info : {
      for sub in topic.sns_subscriptions :
      "${topic.sns_name}/${sub.protocol}/${sub.endpoint}" => merge(sub, {
        topic_key  = topic_key
        topic_name = topic.sns_name
      })
    }
  ])...)
}

#################################
# SNS Topic
#################################
resource "aws_sns_topic" "this" {
  for_each = var.sns_info

  name                        = each.value.sns_name
  display_name                = each.value.sns_display_name != "" ? each.value.sns_display_name : null
  fifo_topic                  = each.value.sns_fifo_topic
  content_based_deduplication = each.value.sns_fifo_topic ? each.value.sns_content_based_deduplication : null
  kms_master_key_id           = each.value.sns_kms_master_key_id != "" ? each.value.sns_kms_master_key_id : null
  policy                      = each.value.sns_access_policy != null ? jsonencode(each.value.sns_access_policy) : null
  delivery_policy             = each.value.sns_delivery_policy != null ? jsonencode(each.value.sns_delivery_policy) : null

  tags = merge(
    {
      Name = each.value.sns_name
    },
    each.value.sns_tags
  )
}

#################################
# SNS Topic Subscription
#################################
resource "aws_sns_topic_subscription" "this" {
  for_each = local.sns_subscriptions

  topic_arn            = aws_sns_topic.this[each.value.topic_key].arn
  protocol             = each.value.protocol
  endpoint             = each.value.endpoint
  raw_message_delivery = each.value.raw_message_delivery
  filter_policy        = each.value.filter_policy != null ? jsonencode(each.value.filter_policy) : null
  filter_policy_scope  = each.value.filter_policy_scope != "" ? each.value.filter_policy_scope : null
}
