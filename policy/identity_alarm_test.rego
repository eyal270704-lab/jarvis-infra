package main

import rego.v1

ia_plan(name, pattern) := {"resource_changes": [{
	"address": sprintf("module.identity_alarm.aws_cloudwatch_event_rule.this[\"%s\"]", [name]),
	"type": "aws_cloudwatch_event_rule",
	"mode": "managed",
	"change": {
		"actions": ["create"],
		"after": {"name": sprintf("jarvis-infra-identity-%s", [name]), "event_pattern": json.marshal(pattern)},
		"after_unknown": {},
	},
}]}

ia_tamper(names) := {"detail": {"eventName": names}}

ia_ip(list) := {"detail": {"sourceIPAddress": [{"anything-but": list}]}}

ia_role(list) := {"detail": {"requestParameters": {"roleArn": [{"anything-but": list}]}}}

test_tamper_full_passes if {
	count(deny) == 0 with input as ia_plan("trail-tamper", ia_tamper(["StopLogging", "DeleteTrail", "UpdateTrail", "DisableRule", "DeleteRule", "RemoveTargets", "Unsubscribe", "RemovePermission"]))
}

test_tamper_missing_pipeline_name_denied if {
	count(deny) == 1 with input as ia_plan("trail-tamper", ia_tamper(["StopLogging", "DeleteTrail", "UpdateTrail", "DisableRule", "DeleteRule", "RemoveTargets", "Unsubscribe"]))
}

test_tamper_missing_stoplogging_denied if {
	count(deny) == 6 with input as ia_plan("trail-tamper", ia_tamper(["DeleteTrail", "UpdateTrail"]))
}

test_unpinned_with_ips_passes if {
	count(deny) == 0 with input as ia_plan("unpinned-source", ia_ip(["203.0.113.7"]))
}

test_unpinned_empty_list_denied if {
	count(deny) == 1 with input as ia_plan("unpinned-source", ia_ip([]))
}

test_unknown_role_with_roles_passes if {
	count(deny) == 0 with input as ia_plan("unknown-role", ia_role(["arn:aws:iam::111111111111:role/jarvis-infra-x"]))
}

test_unknown_role_empty_list_denied if {
	count(deny) == 1 with input as ia_plan("unknown-role", ia_role([]))
}

ia_assume(events, list) := {"detail": {"eventName": events, "sourceIPAddress": [{"anything-but": list}], "requestParameters": {"roleArn": ["arn:aws:iam::111111111111:role/jarvis-infra-x"]}}}

test_assume_role_passes if {
	count(deny) == 0 with input as ia_plan("assume-role", ia_assume(["AssumeRole"], ["rolesanywhere.amazonaws.com", "203.0.113.7", "2001:db8::1"]))
}

test_assume_role_empty_list_denied if {
	count(deny) == 1 with input as ia_plan("assume-role", ia_assume(["AssumeRole"], []))
}

test_assume_role_wrong_event_denied if {
	count(deny) == 1 with input as ia_plan("assume-role", ia_assume(["CreateSession"], ["203.0.113.7"]))
}

test_unpinned_with_ipv4_and_ipv6_passes if {
	count(deny) == 0 with input as ia_plan("unpinned-source", ia_ip(["203.0.113.7", "2001:db8::1"]))
}

test_assume_role_prefix_denied if {
	count(deny) == 1 with input as ia_plan("assume-role", {"detail": {"eventName": ["AssumeRole"], "sourceIPAddress": [{"anything-but": ["203.0.113.7"]}], "requestParameters": {"roleArn": [{"prefix": "arn:aws:iam::111111111111:role/jarvis-infra-"}]}}})
}

test_assume_role_no_roles_denied if {
	count(deny) == 1 with input as ia_plan("assume-role", {"detail": {"eventName": ["AssumeRole"], "sourceIPAddress": [{"anything-but": ["203.0.113.7"]}], "requestParameters": {"roleArn": []}}})
}
