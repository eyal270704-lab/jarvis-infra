# Alarm on role use from an unknown source (M9, task 9.6).
#
#   CloudTrail management event -> EventBridge rule (default bus) -> SNS topic
#   -> the M8 notifier Lambda -> ntfy.sh -> the phone
#
# Three rules, all on the default event bus (management events are free):
#   unpinned_source  Roles Anywhere CreateSession for a role that is pinned to the
#                    VPS, from an IP that is not on the allow-list.
#   unknown_role     CreateSession for any role that is not one of the four known.
#   assume_role      STS AssumeRole of one of the known roles (local.all_roles) from anything other than
#                    Roles Anywhere itself or the allow-list (the roles' trust should
#                    only allow Roles Anywhere, so a hit means a trust change or misuse).
#   trail_tamper     CloudTrail StopLogging / DeleteTrail / UpdateTrail, plus the alarm
#                    pipeline's own tamper calls (DisableRule, DeleteRule, RemoveTargets,
#                    Unsubscribe, RemovePermission). Regional endpoints only: global-endpoint
#                    calls land in us-east-1 and are not covered.
#
# The PC role roams (no IP pin), so it is not in vps_role_arns; it is covered by
# unknown_role only if somebody uses a different role.
#
# Plan-only safe: every resource here is new. The M8 topic and its policy are not
# touched (a topic has one policy, and it only lets CloudWatch publish), so this
# module has its own topic and subscribes the existing notifier Lambda to it.
#
# The notifier only understands CloudWatch alarm messages, so the target rewrites
# each event into one with a fixed AlarmName. Nothing from the event (IP, role,
# user) is copied into the message: ntfy.sh can read what it carries. The
# notifier says its generic line for a name it does not know; a specific line
# is a follow-up change to lambda/notifier.py.

locals {
  alarm_name = "jarvis-watchdog-identity-alarm"
  all_roles  = concat(var.vps_role_arns, var.other_role_arns)

  rules = {
    unpinned_source = {
      description = "Roles Anywhere CreateSession for a VPS-pinned role from an IP outside the allow-list."
      pattern = {
        source        = ["aws.rolesanywhere"]
        "detail-type" = ["AWS API Call via CloudTrail"]
        detail = {
          eventSource       = ["rolesanywhere.amazonaws.com"]
          eventName         = ["CreateSession"]
          requestParameters = { roleArn = var.vps_role_arns }
          sourceIPAddress   = [{ "anything-but" = var.allowed_source_ips }]
        }
      }
    }
    unknown_role = {
      description = "Roles Anywhere CreateSession for a role that is not one of the known identities."
      pattern = {
        source        = ["aws.rolesanywhere"]
        "detail-type" = ["AWS API Call via CloudTrail"]
        detail = {
          eventSource       = ["rolesanywhere.amazonaws.com"]
          eventName         = ["CreateSession"]
          requestParameters = { roleArn = [{ "anything-but" = local.all_roles }] }
        }
      }
    }
    assume_role = {
      description = "STS AssumeRole of one of the known roles from a source other than Roles Anywhere or the allow-list."
      pattern = {
        source        = ["aws.sts"]
        "detail-type" = ["AWS API Call via CloudTrail"]
        detail = {
          eventSource       = ["sts.amazonaws.com"]
          eventName         = ["AssumeRole"]
          requestParameters = { roleArn = local.all_roles }
          sourceIPAddress   = [{ "anything-but" = concat(["rolesanywhere.amazonaws.com"], var.allowed_source_ips) }]
        }
      }
    }
    trail_tamper = {
      description = "CloudTrail logging stopped, the trail deleted or changed, or the alarm pipeline itself (rules, targets, subscription, permission) disabled or removed."
      pattern = {
        source        = ["aws.cloudtrail", "aws.events", "aws.sns", "aws.lambda"]
        "detail-type" = ["AWS API Call via CloudTrail"]
        detail = {
          eventSource = ["cloudtrail.amazonaws.com", "events.amazonaws.com", "sns.amazonaws.com", "lambda.amazonaws.com"]
          eventName = [
            "StopLogging", "DeleteTrail", "UpdateTrail",
            "DisableRule", "DeleteRule", "RemoveTargets",
            "Unsubscribe", "RemovePermission", "RemovePermission20150331v2",
          ]
        }
      }
    }
  }
}

resource "aws_sns_topic" "identity" {
  name = "jarvis-identity-alarms"
  # Unencrypted for the same reason as the M8 topic (see .trivyignore): the
  # messages are fixed text.
}

data "aws_iam_policy_document" "identity_topic" {
  statement {
    sid       = "RulesPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.identity.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:events:${var.region}:${var.account_id}:rule/jarvis-infra-identity-*"]
    }
  }
}

resource "aws_sns_topic_policy" "identity" {
  arn    = aws_sns_topic.identity.arn
  policy = data.aws_iam_policy_document.identity_topic.json
}

resource "aws_cloudwatch_event_rule" "this" {
  for_each      = local.rules
  name          = "jarvis-infra-identity-${replace(each.key, "_", "-")}"
  description   = each.value.description
  event_pattern = jsonencode(each.value.pattern)
}

resource "aws_cloudwatch_event_target" "sns" {
  for_each = local.rules
  rule     = aws_cloudwatch_event_rule.this[each.key].name
  arn      = aws_sns_topic.identity.arn

  input_transformer {
    input_template = jsonencode(jsonencode({
      AlarmName     = local.alarm_name
      NewStateValue = "ALARM"
    }))
  }
}

# The M8 notifier Lambda reads this topic too.
resource "aws_lambda_permission" "notifier" {
  statement_id  = "AllowIdentityTopic"
  action        = "lambda:InvokeFunction"
  function_name = var.notifier_function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.identity.arn
}

resource "aws_sns_topic_subscription" "notifier" {
  topic_arn = aws_sns_topic.identity.arn
  protocol  = "lambda"
  endpoint  = var.notifier_function_arn
}
