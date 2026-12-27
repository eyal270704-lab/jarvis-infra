# The server's secrets, as SSM SecureString parameters (standard tier: free).
# Terraform creates each name with a placeholder; the real value is set by hand
# and never passes through Terraform:
#
#   aws ssm put-parameter --overwrite --type SecureString \
#     --name /jarvis/app/<name> --value "$(cat <file>)"   # or --value '<token>'
#
# value_wo (write-only, Terraform >= 1.11) instead of value + ignore_changes:
# the provider's refresh reads every parameter WithDecryption, and with a plain
# `value` attribute it stores what it read, i.e. the real secret, in state.
# With value_wo nothing is stored, and the placeholder is written only when
# value_wo_version changes. Never bump it: that would overwrite the real value.
#
# Why here and not in envs/prod: that same refresh needs ssm:GetParameter and
# kms:Decrypt, which the PR plan role is denied (plan logs are public). Bootstrap
# is applied by a human, so a new parameter name is a bootstrap PR plus a
# `terraform apply` here. Layout and owners: docs/app-contract.md.

# Parameters that start with a usable value instead of a placeholder.
locals {
  app_parameter_initial = {
    "env/app/JARVIS_PHONE_ALERTS" = "0"
    "env/wa/WA_PILL_SEND"         = "0"
    "env/claude-rc/JARVIS_RC"     = "0"
    "env/pcbridge/PC_BRIDGE"      = "0"
    "env/pcbridge/PC_DLQ_DRAIN"   = "0"
    "env/agent/AGENT_BRIDGE"      = "0"
    "env/pcbridge/WATCHDOG_BEAT"  = "0"
  }
}

resource "aws_ssm_parameter" "app" {
  for_each = merge(var.app_parameters, var.brain_app_parameters, var.brain_backup_parameters)

  name             = "/jarvis/app/${each.key}"
  description      = each.value
  type             = "SecureString"
  tier             = "Standard"
  value_wo         = lookup(local.app_parameter_initial, each.key, "placeholder: set with aws ssm put-parameter --overwrite")
  value_wo_version = 1
}

# The watchdog Lambdas' parameters (M8, task 8.3). Same rules as above: a
# placeholder here, the real value never passes through Terraform's state. Two are
# written by the envs/prod apply (the Access service token), one by hand
# (ntfy_sh_topic). They live under /jarvis/watchdog, not /jarvis/app, so the
# server's secret sync (which reads /jarvis/app only) never sees them.
resource "aws_ssm_parameter" "watchdog" {
  for_each = var.watchdog_parameters

  name             = "/jarvis/watchdog/${each.key}"
  description      = each.value
  type             = "SecureString"
  tier             = "Standard"
  value_wo         = "placeholder: set with aws ssm put-parameter --overwrite"
  value_wo_version = 1
}

# The brain database, what only the PC reads. Same rules as above.
resource "aws_ssm_parameter" "brain" {
  for_each = var.brain_parameters

  name             = "/jarvis/brain/${each.key}"
  description      = each.value
  type             = "SecureString"
  tier             = "Standard"
  value_wo         = "placeholder: set with aws ssm put-parameter --overwrite"
  value_wo_version = 1
}
