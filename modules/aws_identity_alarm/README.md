# aws_identity_alarm (M9 9.6)

CloudTrail management event -> EventBridge rule (default bus) -> own SNS topic -> the M8 notifier Lambda -> ntfy.sh -> phone.
Rules: `jarvis-infra-identity-unpinned-source`, `-unknown-role`, `-trail-tamper`.

**Cost:** management events on the default bus are free; rule matches, SNS and the Lambda invocation are cents at this volume (a few events a day). No CloudWatch Logs, no KMS key. Estimate: under $0.1 / month.

The notifier says a fixed generic line for this alarm's name (nothing from the event is copied). A specific line is a later change to `lambda/notifier.py`.

## Confirm the event shape before trusting the alarm
The CreateSession patterns assume `detail.requestParameters.roleArn` and `detail.sourceIPAddress`. Check a real event:

    aws cloudtrail lookup-events --region eu-central-1 \
      --lookup-attributes AttributeKey=EventName,AttributeValue=CreateSession --max-results 3

- If `requestParameters.roleArn` is missing, the two CreateSession rules never match: drop that condition.
- Check which address the server shows (IPv4 or IPv6). EventBridge cannot negate a CIDR, so `allowed_source_ips` is a list of exact addresses; add the IPv6 one if it appears, or the server alarms on every session.

## Test (no attacker traffic)
- Pattern: `aws events test-event-pattern --event-pattern file://pattern.json --event file://event.json` with a copy of a real event.
- Delivery to the phone: `aws sns publish --topic-arn <topic_arn> --message '{"AlarmName":"jarvis-watchdog-identity-alarm","NewStateValue":"ALARM"}'`, then look for the notifier's ntfy log line.
