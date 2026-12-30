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
  value = { for vpc, group in module.sg : vpc => { for name, sg in group.sg : name => sg.id } }
}

output "instance_ids" {
  description = "SSM 접속에 사용할 EC2 이름별 인스턴스 ID"
  value       = { for name, instance in module.ec2 : name => instance.ec2[name].id }
}
