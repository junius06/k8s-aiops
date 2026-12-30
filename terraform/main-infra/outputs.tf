output "vpc_ids" {
  description = "VPC 이름별 VPC ID 맵"
  value       = { for k, v in module.vpc : k => v.vpc_id }
}

output "public_subnet_ids" {
  description = "VPC별 Public 서브넷 이름-ID 맵"
  value = {
    for vpc_name, vpc in module.vpc :
    vpc_name => { for sbn_name, sbn in vpc.pub_sbn : sbn_name => sbn.id }
  }
}

output "private_subnet_ids" {
  description = "VPC별 Private 서브넷 이름-ID 맵"
  value = {
    for vpc_name, vpc in module.vpc :
    vpc_name => { for sbn_name, sbn in vpc.pri_sbn : sbn_name => sbn.id }
  }
}

output "private_route_table_ids" {
  description = "VPC별 Private 라우트 테이블 이름-ID 맵"
  value = {
    for vpc_name, vpc in module.vpc :
    vpc_name => { for rtb_name, rtb in vpc.pri_rtb : rtb_name => rtb.id }
  }
}

output "security_group_ids" {
  description = "VPC별 Security Group 이름-ID 맵"
  value = {
    for vpc_name, sg_mod in module.sg :
    vpc_name => { for sg_name, sg in sg_mod.sg : sg_name => sg.id }
  }
}

output "eks_cluster_endpoints" {
  description = "EKS 클러스터 이름별 엔드포인트 맵"
  value = {
    for cluster_name, eks_mod in module.eks :
    cluster_name => eks_mod.eks_cluster[cluster_name].endpoint
  }
}

# output "ec2_instance_ids" {
#   description = "EC2 인스턴스 이름별 인스턴스 ID 맵"
#   value = {
#     for ec2_name, ec2_mod in module.ec2 :
#     ec2_name => ec2_mod.ec2[ec2_name].id
#   }
# }

# output "ec2_private_ips" {
#   description = "EC2 인스턴스 이름별 Private IP 맵"
#   value = {
#     for ec2_name, ec2_mod in module.ec2 :
#     ec2_name => ec2_mod.ec2[ec2_name].private_ip
#   }
# }

# output "ec2_public_ips" {
#   description = "EC2 인스턴스 이름별 Public IP 맵"
#   value = {
#     for ec2_name, ec2_mod in module.ec2 :
#     ec2_name => ec2_mod.ec2[ec2_name].public_ip
#   }
# }

output "cw_log_group_arns" {
  description = "CloudWatch Log Group 이름별 ARN 맵"
  value = {
    for lg_name, lg_mod in module.cw_log_group :
    lg_name => lg_mod.cw_log_group[lg_name].arn
  }
}

output "eventbridge_rule_arns" {
  description = "EventBridge Rule 이름별 ARN 맵"
  value = {
    for rule_name, eb_mod in module.eventbridge :
    rule_name => eb_mod.eventbridge_rule[rule_name].arn
  }
}

output "cw_alarm_arns" {
  description = "CloudWatch Metric Alarm 이름별 ARN 맵"
  value = {
    for alarm_name, alarm_mod in module.cw_alarm :
    alarm_name => alarm_mod.cw_alarm[alarm_name].arn
  }
}

output "sns_topic_arns" {
  description = "SNS Topic 이름별 ARN 맵"
  value = {
    for topic_name, sns_mod in module.sns :
    topic_name => sns_mod.sns_topic[topic_name].arn
  }
}
