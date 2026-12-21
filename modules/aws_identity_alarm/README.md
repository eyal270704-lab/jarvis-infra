# aws_identity_alarm (M9 9.6)

CloudTrail management event -> EventBridge rule (default bus) -> own SNS topic -> the M8 notifier Lambda -> ntfy.sh -> phone.
Rules: `jarvis-infra-identity-unpinned-source`, `-unknown-role`, `-assume-role`, `-trail-tamper`.
`-assume-role` covers STS `AssumeRole` of any `jarvis-infra-*` role from a source other than Roles Anywhere itself or the allow-list.

**Cost:** management events on the default bus are free; rule matches, SNS and the Lambda invocation are cents at this volume (a few events a day). No CloudWatch Logs, no KMS key. Estimate: under $0.1 / month.

The notifier says a fixed generic line for this alarm's name (nothing from the event is copied). A specific line is a later change to `lambda/notifier.py`.

## Confirm the event shape before trusting the alarm
The CreateSession patterns assume `detail.requestParameters.roleArn` and `detail.sourceIPAddress`. Check a real event:

    aws cloudtrail lookup-events --region eu-central-1 \
      --lookup-attributes AttributeKey=EventName,AttributeValue=CreateSession --max-results 3

- If `requestParameters.roleArn` is missing, the two CreateSession rules never match: drop that condition.
- Check which address the server shows. `allowed_source_ips` is a list of exact addresses (EventBridge cannot negate a CIDR) and holds both families: the server's IPv4 and its IPv6 `::1` (`cidrhost(ipv6_network, 1)`). If `sourceIPAddress` in the real event is neither, add it to `identity_extra_source_ips` in `envs/prod`, or the server alarms on every session.
- For `-assume-role`, check an `AssumeRole` event (`EventName=AssumeRole`) for the same `requestParameters.roleArn`; if Roles Anywhere sessions show another `sourceIPAddress` than `rolesanywhere.amazonaws.com`, add that value to the rule.

## Test (no attacker traffic)
- Pattern: `aws events test-event-pattern --event-pattern file://pattern.json --event file://event.json` with a copy of a real event.
- Delivery to the phone: `aws sns publish --topic-arn <topic_arn> --message '{"AlarmName":"jarvis-watchdog-identity-alarm","NewStateValue":"ALARM"}'`, then look for the notifier's ntfy log line.

## Accepted behaviour
- `-trail-tamper` also fires on Eyal's own legitimate `UpdateTrail` (bootstrap applies). Accepted: one extra phone alert per bootstrap apply.
- Risk, not covered: `-trail-tamper` watches this region only. Global-endpoint calls land in us-east-1 and are not covered.
- `-assume-role` matches the exact known role ARNs (`vps_role_arns` + `other_role_arns`), not a name prefix.
- A `terraform plan` of this PR shows 2 in-place changes on the watchdog Lambda. They are pre-existing drift from `main` (M8 #23 not applied); the same 2 changes appear in PRs #24 and #25. Not caused here.

## Post-apply checklist
1. For each rule, run a sample `CreateSession` event through its pattern (expect `"Result": true` for a source outside the allow-list or a role outside the four, `false` for an allowed one):
   `aws events test-event-pattern --event-pattern "$(aws events describe-rule --name <rule> --query EventPattern --output text)" --event file://event.json`
   Rules: `jarvis-infra-identity-unpinned-source`, `-unknown-role`, `-assume-role`, `-trail-tamper`.
2. `aws cloudtrail lookup-events --region eu-central-1 --lookup-attributes AttributeKey=EventName,AttributeValue=CreateSession --max-results 3`: confirm `requestParameters.roleArn` exists and note the `sourceIPAddress` family (IPv4 or IPv6) the server uses; fix `identity_extra_source_ips` if it is not in the allow-list.
3. `aws events list-rules --name-prefix jarvis-infra-identity`, then the `aws sns publish` test above.
