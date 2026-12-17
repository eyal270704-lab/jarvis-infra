package main

import rego.v1

wd_aws := "registry.terraform.io/hashicorp/aws"

wd_policy(address, statements) := {"resource_changes": [{
	"address": address,
	"type": "aws_iam_role_policy",
	"mode": "managed",
	"provider_name": wd_aws,
	"change": {
		"actions": ["create"],
		"after": {"role": "x", "policy": json.marshal({"Version": "2012-10-17", "Statement": statements})},
		"after_unknown": {},
	},
}]}

put_ok(ns) := {
	"Effect": "Allow",
	"Action": "cloudwatch:PutMetricData",
	"Resource": "*",
	"Condition": {"StringEquals": {"cloudwatch:namespace": ns}},
}

test_put_with_namespace_passes if {
	count(deny) == 0 with input as wd_policy("module.pc_identity.aws_iam_role_policy.bridge", [put_ok("Jarvis/VPS")])
}

test_put_agentcore_namespace_passes if {
	count(deny) == 0 with input as wd_policy("module.agentcore.aws_iam_role_policy.runtime", [put_ok("bedrock-agentcore")])
}

test_put_without_condition_fails if {
	st := {"Effect": "Allow", "Action": "cloudwatch:PutMetricData", "Resource": "*"}
	count(deny) == 1 with input as wd_policy("module.pc_identity.aws_iam_role_policy.bridge", [st])
}

test_put_other_namespace_fails if {
	count(deny) == 1 with input as wd_policy("module.pc_identity.aws_iam_role_policy.bridge", [put_ok("AWS/EC2")])
}

test_put_through_cloudwatch_star_fails if {
	st := {"Effect": "Allow", "Action": "cloudwatch:*", "Resource": "*"}
	count(deny) == 1 with input as wd_policy("module.pc_identity.aws_iam_role_policy.bridge", [st])
}

test_put_through_star_fails if {
	st := {"Effect": "Allow", "Action": ["sqs:SendMessage", "*"], "Resource": "*"}
	count(deny) >= 1 with input as wd_policy("module.pc_identity.aws_iam_role_policy.bridge", [st])
}

test_other_cloudwatch_action_passes if {
	st := {"Effect": "Allow", "Action": "cloudwatch:GetMetricData", "Resource": "*"}
	count(deny) == 0 with input as wd_policy("module.pc_identity.aws_iam_role_policy.bridge", [st])
}

test_deny_statement_ignored if {
	st := {"Effect": "Deny", "Action": "cloudwatch:*", "Resource": "*"}
	count(deny) == 0 with input as wd_policy("module.pc_identity.aws_iam_role_policy.bridge", [st])
}

test_prober_may_write_probe_namespace if {
	count(deny) == 0 with input as wd_policy("module.watchdog.aws_iam_role_policy.prober", [put_ok("Jarvis/Probe")])
}

test_prober_may_not_write_vps_namespace if {
	count(deny) == 1 with input as wd_policy("module.watchdog.aws_iam_role_policy.prober", [put_ok("Jarvis/VPS")])
}

test_watchdog_role_wildcard_fails if {
	st := {"Effect": "Allow", "Action": "ssm:*", "Resource": "arn:aws:ssm:eu-central-1:111111111111:parameter/x"}
	count(deny) == 1 with input as wd_policy("module.watchdog.aws_iam_role_policy.prober", [st])
}

test_watchdog_role_named_actions_pass if {
	st := {"Effect": "Allow", "Action": ["ssm:GetParameter", "logs:PutLogEvents"], "Resource": "*"}
	count(deny) == 0 with input as wd_policy("module.watchdog.aws_iam_role_policy.prober", [st])
}

lambda_role(name, inline) := {"resource_changes": [
	{
		"address": "module.other.aws_iam_role.fn",
		"type": "aws_iam_role",
		"mode": "managed",
		"provider_name": wd_aws,
		"change": {
			"actions": ["create"],
			"after": {
				"name": name,
				"assume_role_policy": json.marshal({"Version": "2012-10-17", "Statement": [{"Effect": "Allow", "Action": "sts:AssumeRole", "Principal": {"Service": "lambda.amazonaws.com"}}]}),
				"inline_policy": [],
				"permissions_boundary": "arn:aws:iam::111111111111:policy/jarvis-infra-ci-workload-boundary",
			},
			"after_unknown": {},
		},
	},
	{
		"address": "module.other.aws_iam_role_policy.fn",
		"type": "aws_iam_role_policy",
		"mode": "managed",
		"provider_name": wd_aws,
		"change": {
			"actions": ["create"],
			"after": {"role": name, "policy": json.marshal({"Version": "2012-10-17", "Statement": inline})},
			"after_unknown": {},
		},
	},
]}

test_lambda_role_wildcard_fails if {
	st := {"Effect": "Allow", "Action": "logs:*", "Resource": "*"}
	count(deny) == 1 with input as lambda_role("fn", [st])
}

test_lambda_role_named_actions_pass if {
	st := {"Effect": "Allow", "Action": "logs:PutLogEvents", "Resource": "*"}
	count(deny) == 0 with input as lambda_role("fn", [st])
}

alarm(name, missing) := {"resource_changes": [{
	"address": "module.watchdog.aws_cloudwatch_metric_alarm.beat_missing",
	"type": "aws_cloudwatch_metric_alarm",
	"mode": "managed",
	"provider_name": wd_aws,
	"change": {
		"actions": ["create"],
		"after": {"alarm_name": name, "treat_missing_data": missing},
		"after_unknown": {},
	},
}]}

test_beat_alarm_breaching_passes if {
	count(deny) == 0 with input as alarm("jarvis-watchdog-beat-missing", "breaching")
}

test_beat_alarm_not_breaching_fails if {
	count(deny) == 1 with input as alarm("jarvis-watchdog-beat-missing", "notBreaching")
}

test_beat_alarm_default_fails if {
	count(deny) == 1 with input as alarm("jarvis-watchdog-beat-missing", "missing")
}

test_other_alarm_may_ignore_missing if {
	count(deny) == 0 with input as alarm("jarvis-watchdog-disk-high", "notBreaching")
}
