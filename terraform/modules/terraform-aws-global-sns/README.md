# terraform-aws-global-sns

SNS Topic과 선택적 Access/Delivery Policy 및 Subscription을 YAML 정의 기반으로 생성하는 모듈입니다.

## Resources

- `aws_sns_topic.this`
- `aws_sns_topic_subscription.this` (`sns_subscriptions` 항목이 있을 때 생성)

## Inputs

| Name | Description | Type | Required |
|------|-------------|------|----------|
| `sns_info` | SNS Topic 및 선택적 Policy/Subscription 설정 맵 | `map(object({...}))` | yes |

## Outputs

| Name | Description |
|------|-------------|
| `sns_topic` | 생성된 SNS Topic 리소스 맵 |
| `sns_topic_subscription` | 생성된 SNS Topic Subscription 리소스 맵 |
