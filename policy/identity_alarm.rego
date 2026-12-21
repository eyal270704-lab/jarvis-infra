# Policy checks for the identity alarm (M9 9.6), on `terraform show -json` output.
#
# The three jarvis-infra-identity-* EventBridge rules keep their meaning:
# 1. trail-tamper must still list StopLogging, DeleteTrail, UpdateTrail and the pipeline's own
#    tamper calls (DisableRule, DeleteRule, RemoveTargets, Unsubscribe, RemovePermission).
# 2. unpinned-source must still negate a non-empty IP list (an empty one would
#    alarm on every session, or be dropped and alarm on none).
# 3. unknown-role must still negate a non-empty role list.
# 4. assume-role must match STS AssumeRole, negate a non-empty source list and match a
#    non-empty list of known role ARNs (not a prefix: a new unknown role must not be silent).
# Values unknown at plan time (the IPs and ARNs of new resources) are not judged.
package main

import rego.v1

ia_rules contains rc if {
	some rc in input.resource_changes
	rc.type == "aws_cloudwatch_event_rule"
	object.get(rc, "mode", "managed") == "managed"
	is_string(rc.change.after.event_pattern)
	startswith(rc.change.after.name, "jarvis-infra-identity-")
}

ia_pattern(rc) := json.unmarshal(rc.change.after.event_pattern)

deny contains msg if {
	some rc in ia_rules
	endswith(rc.change.after.name, "-trail-tamper")
	some name in {"StopLogging", "DeleteTrail", "UpdateTrail", "DisableRule", "DeleteRule", "RemoveTargets", "Unsubscribe", "RemovePermission"}
	not name in ia_pattern(rc).detail.eventName
	msg := sprintf("%s: the CloudTrail tamper rule must still match %s", [rc.address, name])
}

deny contains msg if {
	some rc in ia_rules
	endswith(rc.change.after.name, "-unpinned-source")
	not ia_negates(ia_pattern(rc).detail.sourceIPAddress)
	msg := sprintf("%s: the unpinned-source rule must negate a non-empty allow-list of source IPs", [rc.address])
}

deny contains msg if {
	some rc in ia_rules
	endswith(rc.change.after.name, "-unknown-role")
	not ia_negates(ia_pattern(rc).detail.requestParameters.roleArn)
	msg := sprintf("%s: the unknown-role rule must negate a non-empty list of known role ARNs", [rc.address])
}

deny contains msg if {
	some rc in ia_rules
	endswith(rc.change.after.name, "-assume-role")
	ia_pattern(rc).detail.eventName[_] == "AssumeRole"
	not ia_negates(ia_pattern(rc).detail.sourceIPAddress)
	msg := sprintf("%s: the AssumeRole rule must negate a non-empty allow-list of sources", [rc.address])
}

deny contains msg if {
	some rc in ia_rules
	endswith(rc.change.after.name, "-assume-role")
	not "AssumeRole" in ia_pattern(rc).detail.eventName
	msg := sprintf("%s: the assume-role rule must match AssumeRole", [rc.address])
}

deny contains msg if {
	some rc in ia_rules
	endswith(rc.change.after.name, "-assume-role")
	not ia_known_roles(object.get(object.get(ia_pattern(rc).detail, "requestParameters", {}), "roleArn", []))
	msg := sprintf("%s: the AssumeRole rule must match a non-empty list of exact known role ARNs, not a prefix", [rc.address])
}

ia_known_roles(arns) if {
	count(arns) > 0
	every a in arns {
		is_string(a)
	}
}

ia_negates(matchers) if {
	some m in matchers
	count(m["anything-but"]) > 0
}
