# terraform-aws-global-eventbridge

EventBridge Rule(`aws_cloudwatch_event_rule`)과 Target(`aws_cloudwatch_event_target`)을 생성하는 모듈입니다.
AWS Provider v6 기준의 `state` 속성(`ENABLED` / `DISABLED` / `ENABLED_WITH_ALL_CLOUDTRAIL_MANAGEMENT_EVENTS`)과 `event_pattern` / `schedule_expression`, `input_transformer`, `retry_policy`, `dead_letter_config`를 지원합니다.

## Resources

- `aws_cloudwatch_event_rule.this`
- `aws_cloudwatch_event_target.this`

## Inputs

| Name | Description | Type | Required |
|------|-------------|------|----------|
| `eventbridge_info` | EventBridge Rule 및 Target 설정 맵 | `map(object({...}))` | yes |

## Outputs

| Name | Description |
|------|-------------|
| `eventbridge_rule` | 생성된 EventBridge Rule 리소스 맵 |
| `eventbridge_target` | 생성된 EventBridge Target 리소스 맵 |
