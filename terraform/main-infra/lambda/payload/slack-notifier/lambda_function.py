import json
import os
import urllib.error
import urllib.request


STATE_STYLE = {
    "ALARM": ("🚨", "#E01E5A"),
    "OK": ("✅", "#2EB67D"),
    "INSUFFICIENT_DATA": ("⚠️", "#ECB22E"),
}


def format_slack_payload(sns_record: dict) -> dict:
    subject = sns_record.get("Subject") or "AWS SNS Notification"
    raw_message = sns_record.get("Message") or ""
    cluster_name = os.environ.get("CLUSTER_NAME", "")

    try:
        alarm = json.loads(raw_message)
    except (TypeError, ValueError):
        alarm = None

    if isinstance(alarm, dict) and "AlarmName" in alarm:
        state = alarm.get("NewStateValue", "UNKNOWN")
        old_state = alarm.get("OldStateValue", "-")
        emoji, color = STATE_STYLE.get(state, ("🔔", "#439FE0"))

        alarm_name = alarm.get("AlarmName", "-")
        description = alarm.get("AlarmDescription") or "-"
        reason = alarm.get("NewStateReason") or "-"
        region = alarm.get("Region") or "-"
        change_time = alarm.get("StateChangeTime") or "-"
        trigger = alarm.get("Trigger") or {}
        metric = trigger.get("MetricName") or "-"
        namespace = trigger.get("Namespace") or "-"

        fields = [
            {"title": "상태 변경", "value": f"{old_state} → *{state}*", "short": True},
            {"title": "리전 / 클러스터", "value": f"{region} / `{cluster_name}`", "short": True},
            {"title": "메트릭", "value": f"`{namespace} / {metric}`", "short": True},
            {"title": "발생 시각", "value": change_time, "short": True},
            {"title": "설명", "value": description, "short": False},
            {"title": "원인 (StateReason)", "value": reason, "short": False},
        ]

        return {
            "text": f"{emoji} *[{state}] {alarm_name}*",
            "attachments": [
                {
                    "color": color,
                    "fields": fields,
                    "footer": "k8s-aiops CloudWatch Alarm -> SNS -> Lambda",
                }
            ],
        }

    # CloudWatch Alarm 외 일반 SNS 메시지(테스트 발행 등) 처리
    return {
        "text": f"🔔 *{subject}*\n```{raw_message}```",
    }


def send_to_slack(webhook_url: str, payload: dict) -> None:
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        webhook_url,
        data=data,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=10) as resp:
        body = resp.read().decode("utf-8", errors="replace")
        print(f"Slack response: status={resp.status}, body={body}")


def lambda_handler(event, context):
    webhook_url = os.environ.get("SLACK_WEBHOOK_URL", "").strip()
    if not webhook_url:
        raise ValueError("SLACK_WEBHOOK_URL environment variable is not set.")

    records = event.get("Records", [])
    sent = 0
    for record in records:
        sns = record.get("Sns")
        if not sns:
            continue
        payload = format_slack_payload(sns)
        try:
            send_to_slack(webhook_url, payload)
            sent += 1
        except urllib.error.HTTPError as e:
            err_body = e.read().decode("utf-8", errors="replace")
            print(f"Slack HTTP error: status={e.code}, body={err_body}")
            raise

    return {"statusCode": 200, "sent": sent}
