# terraform-aws-global-cw-log-group

CloudWatch Log Group과 선택적 Resource Policy(EventBridge 등 서비스 로그 전달 권한) 및 Subscription Filter를 생성하는 모듈입니다.

## Resources

- `aws_cloudwatch_log_group.this`
- `aws_cloudwatch_log_resource_policy.this` (`cw_log_group_resource_policy` 지정 시 생성)
- `aws_cloudwatch_log_subscription_filter.this` (`cw_log_group_subscription_filters` 항목이 있을 때 생성)

## Inputs

| Name | Description | Type | Required |
|------|-------------|------|----------|
| `cw_log_group_info` | CloudWatch Log Group 및 선택적 리소스 정책/구독 필터 설정 맵 | `map(object({...}))` | yes |

## Outputs

| Name | Description |
|------|-------------|
| `cw_log_group` | 생성된 CloudWatch Log Group 리소스 맵 |
| `cw_log_resource_policy` | 생성된 CloudWatch Log Resource Policy 리소스 맵 |
| `cw_log_subscription_filter` | 생성된 CloudWatch Log Subscription Filter 리소스 맵 |
