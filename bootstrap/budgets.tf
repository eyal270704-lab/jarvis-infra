# Cost guardrails. Plain cost budgets are free (only action-enabled budgets beyond
# two are billed). Each budget emails at 80% forecasted and 100% actual spend.

resource "aws_budgets_budget" "monthly" {
  for_each = var.budget_limits_usd

  name         = each.key
  budget_type  = "COST"
  limit_amount = format("%.2f", each.value)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }
}

# M7 (docs/adr/0007): the AWS side of the researcher and semantic search should stay
# under D7's $3 a month. This budget counts the services M7 adds, Bedrock (Nova Lite
# and Titan tokens) and AgentCore (Runtime, Gateway), but a service filter cannot tell
# M7 from the rest: the M6 prompt router's Bedrock calls count too, so the mail can
# fire without M7. S3 Vectors bills under Amazon S3 and is not split out (cents).
# The service names are the ones AWS's own docs use ("Amazon Bedrock AgentCore" is
# the billing service of Runtime compute: AgentCore, observability-per-agent-cost-iam).
# This ONLY WARNS, by mail: AWS Budgets does not stop anything, and its cost data
# lags by up to a day. There is no AWS-side hard cap. The real cap is in the app (runs
# a day, a dollar ledger), and the Runtime's session timeouts are set in Terraform.
resource "aws_budgets_budget" "m7_agent" {
  name         = "jarvis-m7-agent-${var.agent_budget_usd}usd"
  budget_type  = "COST"
  limit_amount = format("%.2f", var.agent_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "Service"
    values = ["Amazon Bedrock", "Amazon Bedrock AgentCore"]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }
}
