# Policy checks for the outside watchdog (M8), on `terraform show -json` output.
#
# 1. PutMetricData has no resource ARN, so the namespace condition is its whole
#    scope. Any Allow that reaches cloudwatch:PutMetricData (named, or through
#    cloudwatch:* / *) must pin cloudwatch:namespace to Jarvis/VPS or Jarvis/Probe,
#    so a stolen key can't write metrics into other namespaces.
# 2. The watchdog's own roles (anything in module.watchdog, and every role a Lambda
#    can assume) may not carry "*" or "service:*" actions.
# 3. The beat-missing alarm must keep treat_missing_data = "breaching": the heartbeat
#    going quiet is the failure it exists for, and the default (missing = ignore)
#    would turn it silent.
package main

import rego.v1

wd_policy_types := {"aws_iam_role_policy", "aws_iam_policy"}

wd_namespaces := {"Jarvis/VPS", "Jarvis/Probe"}

wd_managed contains rc if {
	some rc in input.resource_changes
	object.get(rc, "mode", "managed") == "managed"
	is_object(rc.change.after)
}

wd_policies contains [rc.address, rc.change.after.policy] if {
	some rc in wd_managed
	rc.type in wd_policy_types
	is_string(rc.change.after.policy)
}

wd_policies contains [rc.address, block.policy] if {
	some rc in wd_managed
	rc.type == "aws_iam_role"
	some block in rc.change.after.inline_policy
	is_string(block.policy)
	block.policy != ""
}

wd_allows contains [address, st] if {
	some [address, doc] in wd_policies
	some st in wd_array(json.unmarshal(doc).Statement)
	st.Effect == "Allow"
}

wd_array(x) := x if is_array(x)

wd_array(x) := [x] if not is_array(x)

# An action pattern covers PutMetricData: named, "cloudwatch:*", "cloudwatch:Put*", "*".
reaches_put_metric(action) if lower(action) == "*"

reaches_put_metric(action) if {
	parts := split(lower(action), ":")
	count(parts) == 2
	glob.match(parts[0], [], "cloudwatch")
	glob.match(parts[1], [], "putmetricdata")
}

# The condition must pin cloudwatch:namespace, with StringEquals (or StringLike
# without a wildcard) and values inside the allowed set.
namespace_pinned(st) if {
	some op in ["StringEquals", "StringLike"]
	values := wd_array(st.Condition[op]["cloudwatch:namespace"])
	count(values) > 0
	every v in values {
		v in wd_namespaces
	}
}

deny contains msg if {
	some [address, st] in wd_allows
	some action in wd_array(object.get(st, "Action", []))
	reaches_put_metric(action)
	not namespace_pinned(st)
	msg := sprintf("%s: allows %s without a cloudwatch:namespace condition of Jarvis/VPS or Jarvis/Probe; PutMetricData has no resource scope", [address, action])
}

# Allow + NotAction can grant PutMetricData without naming it.
deny contains msg if {
	some [address, st] in wd_allows
	st.NotAction
	msg := sprintf("%s: Allow with NotAction can grant PutMetricData without a namespace condition; list the actions", [address])
}

# --- the watchdog's roles: no wildcard actions

watchdog_scoped(address) if contains(address, "module.watchdog")

wd_star(action) if action == "*"

wd_star(action) if endswith(action, ":*")

deny contains msg if {
	some [address, st] in wd_allows
	watchdog_scoped(address)
	some action in wd_array(object.get(st, "Action", []))
	wd_star(action)
	msg := sprintf("%s: the watchdog's roles may not allow the wildcard action %s; name the actions", [address, action])
}

# Lambda execution roles anywhere in the stack: their inline policies and the
# role-policy resources that name them (when the role name is known at plan time).
lambda_role_names contains rc.change.after.name if {
	some rc in wd_managed
	rc.type == "aws_iam_role"
	is_string(rc.change.after.assume_role_policy)
	some st in wd_array(json.unmarshal(rc.change.after.assume_role_policy).Statement)
	some p in wd_array(object.get(st, "Principal", {}))
	"lambda.amazonaws.com" in wd_array(object.get(p, "Service", []))
}

deny contains msg if {
	some rc in wd_managed
	rc.type == "aws_iam_role_policy"
	rc.change.after.role in lambda_role_names
	some st in wd_array(json.unmarshal(rc.change.after.policy).Statement)
	st.Effect == "Allow"
	some action in wd_array(object.get(st, "Action", []))
	wd_star(action)
	msg := sprintf("%s: a Lambda role may not allow the wildcard action %s; name the actions", [rc.address, action])
}

deny contains msg if {
	some rc in wd_managed
	rc.type == "aws_iam_role"
	rc.change.after.name in lambda_role_names
	some block in rc.change.after.inline_policy
	is_string(block.policy)
	block.policy != ""
	some st in wd_array(json.unmarshal(block.policy).Statement)
	st.Effect == "Allow"
	some action in wd_array(object.get(st, "Action", []))
	wd_star(action)
	msg := sprintf("%s: a Lambda role may not allow the wildcard action %s; name the actions", [rc.address, action])
}

# --- the dead-man's switch keeps its meaning

deny contains msg if {
	some rc in wd_managed
	rc.type == "aws_cloudwatch_metric_alarm"
	endswith(rc.change.after.alarm_name, "beat-missing")
	object.get(rc.change.after, "treat_missing_data", "missing") != "breaching"
	msg := sprintf("%s: beat-missing must keep treat_missing_data = \"breaching\" (a silent heartbeat is the failure it watches)", [rc.address])
}
