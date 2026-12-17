# The outside watchdog (M8, task 8.1): alarms, one SNS topic and one CloudWatch
# dashboard for the heartbeat the pcbridge container sends once a minute
# (namespace Jarvis/VPS, PutMetricData; the IAM grant is in aws_pc_identity).
#
# No Lambda here (that is 8.3). Two of the six alarms read the Jarvis/Probe
# metrics the prober Lambda will write, so they are created only when
# probe_alarms_enabled is true (8.3 flips it).
#
# Every alarm and OK goes to the SNS topic. The notifier Lambda (8.3) subscribes
# to it and pushes to the phone; the optional email subscription is the backup.
# A heartbeat that stops is the failure this exists for, so beat-missing treats
# missing data as breaching (conftest keeps it that way: policy/watchdog.rego).

locals {
  vps_ns   = "Jarvis/VPS"
  probe_ns = "Jarvis/Probe"
  actions  = [aws_sns_topic.alerts.arn]
}

# --------------------------------------------------------------- alert topic

resource "aws_sns_topic" "alerts" {
  name = "jarvis-watchdog-alerts"
  # Not encrypted with a KMS key on purpose: CloudWatch alarms can't publish to a
  # topic under the AWS-managed key (alias/aws/sns), and a customer key costs $1 a
  # month. The messages carry alarm names only (see .trivyignore).
}

# CloudWatch alarms may publish to this topic, and only this account's alarms.
data "aws_iam_policy_document" "alerts" {
  statement {
    sid       = "AlarmsPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:cloudwatch:${var.region}:${var.account_id}:alarm:jarvis-watchdog-*"]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts.json
}

# The backup channel. Empty address = no subscription (the address is personal
# data, so it comes from a variable and not from this public repo). AWS mails a
# confirmation link the owner clicks once (8.4).
resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ------------------------------------------------------------------- alarms
# Heartbeat alarms (Jarvis/VPS). A quiet VPS stops the data, so for everything
# except beat-missing missing data is "not breaching": the beat alarm already
# says the box is quiet, and these would only repeat it.

# The dead-man's switch: Beat is 1 once a minute. 10 minutes with no 1.
resource "aws_cloudwatch_metric_alarm" "beat_missing" {
  alarm_name          = "jarvis-watchdog-beat-missing"
  alarm_description   = "No heartbeat from the VPS (pcbridge) for 10 minutes: the server, Docker, the tunnel to AWS or pcbridge is down."
  namespace           = local.vps_ns
  metric_name         = "Beat"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 10
  datapoints_to_alarm = 10
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# Claude Remote Control offline for 15 minutes, or the login expires in under
# 3 days. One metric-math alarm, so one message says which.
resource "aws_cloudwatch_metric_alarm" "rc_offline_or_login" {
  alarm_name          = "jarvis-watchdog-rc-offline-or-login"
  alarm_description   = "Remote Control offline for 15 minutes, or the Claude login ends in under ${var.login_days_min} days."
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions

  metric_query {
    id          = "bad"
    expression  = "IF(online < 1 OR login < ${var.login_days_min}, 1, 0)"
    label       = "RC offline or login near its end"
    return_data = true
  }
  metric_query {
    id = "online"
    metric {
      namespace   = local.vps_ns
      metric_name = "RcOnline"
      stat        = "Minimum"
      period      = 300
    }
  }
  metric_query {
    id = "login"
    metric {
      namespace   = local.vps_ns
      metric_name = "LoginDaysLeft"
      stat        = "Minimum"
      period      = 300
    }
  }
}

# The headless job token failing for 15 minutes (background jobs can't run).
resource "aws_cloudwatch_metric_alarm" "token_failing" {
  alarm_name          = "jarvis-watchdog-token-failing"
  alarm_description   = "The background-jobs token has failed for 15 minutes: jobs can't run."
  namespace           = local.vps_ns
  metric_name         = "JobsTokenOk"
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# Disk of the server. The plan said 85%, but the box was at 84% on 2026-12-17
# (task 8.0), so the default here is 90 and the alarm doesn't fire on day one.
resource "aws_cloudwatch_metric_alarm" "disk_high" {
  alarm_name          = "jarvis-watchdog-disk-high"
  alarm_description   = "The server's disk is over ${var.disk_high_pct}% full."
  namespace           = local.vps_ns
  metric_name         = "DiskUsedPct"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.disk_high_pct
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# Probe alarms (Jarvis/Probe, written by the prober Lambda in 8.3). The prober
# runs every 5 minutes; two misses in a row (10 minutes) is an incident, so a
# restart or a deploy is not. Missing data is breaching: a dead prober must not
# look like a healthy site.
resource "aws_cloudwatch_metric_alarm" "dashboard_down" {
  count               = var.probe_alarms_enabled ? 1 : 0
  alarm_name          = "jarvis-watchdog-dashboard-down"
  alarm_description   = "The dashboard failed its outside probe twice in a row (DNS, tunnel, Access or the container)."
  namespace           = local.probe_ns
  metric_name         = "DashboardOk"
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "ntfy_down" {
  count               = var.probe_alarms_enabled ? 1 : 0
  alarm_name          = "jarvis-watchdog-ntfy-down"
  alarm_description   = "ntfy failed its outside probe twice in a row: Jarvis pushes are not arriving."
  namespace           = local.probe_ns
  metric_name         = "NtfyOk"
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---------------------------------------------------------------- dashboard
# jarvis-ops. Phone first: the alarm list and big numbers on top, graphs below.
# Widgets are 24 columns wide.

locals {
  alarm_arns = concat(
    [
      aws_cloudwatch_metric_alarm.beat_missing.arn,
      aws_cloudwatch_metric_alarm.rc_offline_or_login.arn,
      aws_cloudwatch_metric_alarm.token_failing.arn,
      aws_cloudwatch_metric_alarm.disk_high.arn,
    ],
    aws_cloudwatch_metric_alarm.dashboard_down[*].arn,
    aws_cloudwatch_metric_alarm.ntfy_down[*].arn,
  )

  number_defs = [
    { title = "Heartbeat", metric = "Beat", stat = "Sum" },
    { title = "Remote Control", metric = "RcOnline", stat = "Minimum" },
    { title = "Login days left", metric = "LoginDaysLeft", stat = "Minimum" },
    { title = "Disk used %", metric = "DiskUsedPct", stat = "Maximum" },
  ]

  number_widgets = [
    for i, m in local.number_defs : {
      type   = "metric"
      x      = (i % 2) * 12
      y      = 3 + floor(i / 2) * 3
      width  = 12
      height = 3
      properties = {
        title   = m.title
        view    = "singleValue"
        region  = var.region
        period  = 300
        stat    = m.stat
        metrics = [[local.vps_ns, m.metric]]
      }
    }
  ]

  graph_defs = [
    {
      title   = "Heartbeat (1 a minute)"
      stat    = "Sum"
      period  = 60
      metrics = [[local.vps_ns, "Beat"]]
    },
    {
      title   = "Remote Control, job token, login days"
      stat    = "Minimum"
      period  = 300
      metrics = [[local.vps_ns, "RcOnline"], [local.vps_ns, "JobsTokenOk"], [local.vps_ns, "LoginDaysLeft"]]
    },
    {
      title   = "Disk used %"
      stat    = "Maximum"
      period  = 300
      metrics = [[local.vps_ns, "DiskUsedPct"]]
    },
    {
      title   = "Autosave age (min) and PC queue depth"
      stat    = "Maximum"
      period  = 300
      metrics = [[local.vps_ns, "AutosaveAgeMin"], [local.vps_ns, "PcQueueDepth"]]
    },
    {
      title   = "Outside probe: dashboard and ntfy (8.3)"
      stat    = "Minimum"
      period  = 300
      metrics = [[local.probe_ns, "DashboardOk"], [local.probe_ns, "NtfyOk"]]
    },
    {
      title   = "Outside probe latency (ms, 8.3)"
      stat    = "Maximum"
      period  = 300
      metrics = [[local.probe_ns, "ProbeMs"]]
    },
  ]

  graph_widgets = [
    for i, m in local.graph_defs : {
      type   = "metric"
      x      = (i % 2) * 12
      y      = 9 + floor(i / 2) * 6
      width  = 12
      height = 6
      properties = {
        title   = m.title
        view    = "timeSeries"
        region  = var.region
        period  = m.period
        stat    = m.stat
        metrics = m.metrics
      }
    }
  ]
}

resource "aws_cloudwatch_dashboard" "ops" {
  dashboard_name = "jarvis-ops"
  dashboard_body = jsonencode({
    widgets = concat(
      [{
        type   = "alarm"
        x      = 0
        y      = 0
        width  = 24
        height = 3
        properties = {
          title  = "Watchdog alarms"
          alarms = local.alarm_arns
        }
      }],
      local.number_widgets,
      local.graph_widgets,
    )
  })
}
