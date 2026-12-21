locals {
  route_files = fileset("${path.module}/route", "*.csv")

  routes = {
    for file in local.route_files :
    local.vpcs_by_file[trimsuffix(file, ".csv")].vpc_name => {
      route_rules = csvdecode(templatefile("${path.module}/route/${file}", {
        env         = var.env
        project     = var.project
        region_name = var.region_name
      }))
    }
  }
}

module "route" {
  source = "../modules/terraform-aws-global-route"

  for_each = local.routes

  # 라우팅 테이블 룰 (CSV 추출)
  route_rules = each.value.route_rules

  # Private 라우팅 테이블 정보
  pri_route_table_info = module.vpc[each.key].pri_rtb

  # 생성된 NAT 정보
  target_nat_exist = try(module.vpc[each.key].target_nat_exist, [])
  target_nat_info  = try(module.vpc[each.key].target_nat_info, null)

  # 미사용 대상 기본값 (TGW Attachment / GWLB Endpoint)
  target_tgwa_exist    = []
  target_tgwa_info     = null
  target_gwlb_ep_exist = []
  target_gwlb_ep_info  = null
}
