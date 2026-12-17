# The prober and notifier Lambdas, their schedules and roles (M8, task 8.3).
#
#   Scheduler (5 min) -> prober -> CloudWatch Jarvis/Probe -> alarms -> SNS -> notifier -> ntfy.sh
#   Scheduler (3 h)   -> notifier (reminder: repeats what is still in ALARM)
#
# Two small Python functions (stdlib + the boto3 in the runtime, no layers), 128 MB,
# arm64. Code and tests live in lambda/ at the repo root. Cost: all inside the
# always-free tiers (see the M8 plan, "AWS cost").

locals {
  ssm_arn_prefix = "arn:aws:ssm:${var.region}:${var.account_id}:parameter${var.ssm_prefix}"
  boundary       = "arn:aws:iam::${var.account_id}:policy/jarvis-infra-ci-workload-boundary"
  prober_name    = "jarvis-watchdog-prober"
  notifier_name  = "jarvis-watchdog-notifier"
}

data "archive_file" "prober" {
  type        = "zip"
  source_file = "${var.lambda_source_dir}/prober.py"
  output_path = "${path.module}/.build/prober.zip"
}

data "archive_file" "notifier" {
  type        = "zip"
  source_file = "${var.lambda_source_dir}/notifier.py"
  output_path = "${path.module}/.build/notifier.zip"
}

# -------------------------------------------------------------- log groups
# Created here so the retention is set (the default is "never expire").

resource "aws_cloudwatch_log_group" "prober" {
  name              = "/aws/lambda/${local.prober_name}"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "notifier" {
  name              = "/aws/lambda/${local.notifier_name}"
  retention_in_days = 14
}

# ------------------------------------------------------------------- roles

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }
}

# The prober: read its two Access-token parameters, write the three probe metrics
# (namespace Jarvis/Probe only: conftest policy/watchdog.rego), write its own logs.
resource "aws_iam_role" "prober" {
  name                 = local.prober_name
  description          = "Watchdog prober Lambda: reads the Access service token, writes Jarvis/Probe metrics."
  assume_role_policy   = data.aws_iam_policy_document.lambda_trust.json
  permissions_boundary = local.boundary
}

data "aws_iam_policy_document" "prober" {
  statement {
    sid     = "ReadAccessToken"
    actions = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = [
      "${local.ssm_arn_prefix}/access_client_id",
      "${local.ssm_arn_prefix}/access_client_secret",
    ]
  }
  statement {
    sid       = "DecryptThroughSsmOnly"
    actions   = ["kms:Decrypt"]
    resources = ["arn:aws:kms:${var.region}:${var.account_id}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
  }
  # PutMetricData has no resource ARN: the namespace condition is the whole scope.
  statement {
    sid       = "WriteProbeMetrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = [local.probe_ns]
    }
  }
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:aws:logs:${var.region}:${var.account_id}:log-group:/aws/lambda/${local.prober_name}:*"]
  }
}

resource "aws_iam_role_policy" "prober" {
  name   = "prober"
  role   = aws_iam_role.prober.id
  policy = data.aws_iam_policy_document.prober.json
}

# The notifier: read the ntfy.sh topic, read alarm states (the triage needs both
# alarms; DescribeAlarms has no resource scope), write its own logs.
resource "aws_iam_role" "notifier" {
  name                 = local.notifier_name
  description          = "Watchdog notifier Lambda: turns alarm changes into one plain line on a secret ntfy.sh topic."
  assume_role_policy   = data.aws_iam_policy_document.lambda_trust.json
  permissions_boundary = local.boundary
}

data "aws_iam_policy_document" "notifier" {
  statement {
    sid       = "ReadNtfyTopic"
    actions   = ["ssm:GetParameter"]
    resources = ["${local.ssm_arn_prefix}/ntfy_sh_topic"]
  }
  statement {
    sid       = "DecryptThroughSsmOnly"
    actions   = ["kms:Decrypt"]
    resources = ["arn:aws:kms:${var.region}:${var.account_id}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
  }
  statement {
    sid       = "ReadAlarmStates"
    actions   = ["cloudwatch:DescribeAlarms"]
    resources = ["*"]
  }
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:aws:logs:${var.region}:${var.account_id}:log-group:/aws/lambda/${local.notifier_name}:*"]
  }
}

resource "aws_iam_role_policy" "notifier" {
  name   = "notifier"
  role   = aws_iam_role.notifier.id
  policy = data.aws_iam_policy_document.notifier.json
}

# --------------------------------------------------------------- functions

resource "aws_lambda_function" "prober" {
  function_name    = local.prober_name
  description      = "Probes the dashboard (through Access) and ntfy from outside the server; writes Jarvis/Probe."
  role             = aws_iam_role.prober.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "prober.handler"
  filename         = data.archive_file.prober.output_path
  source_code_hash = data.archive_file.prober.output_base64sha256
  memory_size      = 128
  timeout          = 20 # two probes of 5 s at worst, plus SSM and PutMetricData

  environment {
    variables = {
      ACCESS_ID_PARAM     = "${var.ssm_prefix}/access_client_id"
      ACCESS_SECRET_PARAM = "${var.ssm_prefix}/access_client_secret"
      DASHBOARD_URL       = var.dashboard_url
      NTFY_URL            = var.ntfy_url
    }
  }

  depends_on = [aws_cloudwatch_log_group.prober, aws_iam_role_policy.prober]
}

resource "aws_lambda_function" "notifier" {
  function_name    = local.notifier_name
  description      = "Posts one plain line per watchdog alarm change to a secret ntfy.sh topic."
  role             = aws_iam_role.notifier.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "notifier.handler"
  filename         = data.archive_file.notifier.output_path
  source_code_hash = data.archive_file.notifier.output_base64sha256
  memory_size      = 128
  timeout          = 20

  environment {
    variables = {
      NTFY_TOPIC_PARAM = "${var.ssm_prefix}/ntfy_sh_topic"
      NTFY_BASE_URL    = "https://ntfy.sh"
    }
  }

  depends_on = [aws_cloudwatch_log_group.notifier, aws_iam_role_policy.notifier]
}

# ------------------------------------------------------- SNS -> notifier

resource "aws_lambda_permission" "sns_notifier" {
  statement_id  = "AllowAlertsTopic"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.notifier.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alerts.arn
}

resource "aws_sns_topic_subscription" "notifier" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.notifier.arn
}

# ------------------------------------------------------------- scheduler

data "aws_iam_policy_document" "scheduler_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name                 = "jarvis-watchdog-scheduler"
  description          = "EventBridge Scheduler: may invoke the two watchdog Lambdas, nothing else."
  assume_role_policy   = data.aws_iam_policy_document.scheduler_trust.json
  permissions_boundary = local.boundary
}

data "aws_iam_policy_document" "scheduler" {
  statement {
    sid       = "InvokeWatchdogLambdas"
    actions   = ["lambda:InvokeFunction"]
    resources = [
      "arn:aws:lambda:${var.region}:${var.account_id}:function:${local.prober_name}",
      "arn:aws:lambda:${var.region}:${var.account_id}:function:${local.notifier_name}",
    ]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "invoke-watchdog-lambdas"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler.json
}

resource "aws_scheduler_schedule" "probe" {
  name                         = "jarvis-watchdog-probe"
  description                  = "Every 5 minutes: probe the dashboard and ntfy from outside."
  schedule_expression          = "rate(5 minutes)"
  schedule_expression_timezone = "UTC"
  state                        = "ENABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.prober.arn
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ source = "scheduler" })

    retry_policy {
      maximum_retry_attempts       = 0 # the next probe is 5 minutes away
      maximum_event_age_in_seconds = 60
    }
  }

  depends_on = [aws_iam_role_policy.scheduler]
}

resource "aws_scheduler_schedule" "reminder" {
  name                         = "jarvis-watchdog-reminder"
  description                  = "Every 3 hours: the notifier repeats whatever alarm is still on."
  schedule_expression          = "rate(3 hours)"
  schedule_expression_timezone = "UTC"
  state                        = "ENABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.notifier.arn
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ reminder = true })

    retry_policy {
      maximum_retry_attempts       = 1
      maximum_event_age_in_seconds = 600
    }
  }

  depends_on = [aws_iam_role_policy.scheduler]
}
