# Policy check on `terraform show -json` plan output (conftest).
#
# Why: Bedrock is billed per call, so a role that may invoke "any model" is an
# open tab. An identity policy that allows Bedrock must name its actions and its
# resources in full: no wildcard in either (bedrock:* on * above all).
#
# Covers role policies, managed policies defined here, inline role policies and
# attachments of AWS's own policies (all refused). A policy document that is unknown at
# plan time can't be read: that is a warning, not a failure, because on a first
# apply many ordinary policies are unknown (they name resources not yet created).
package main

import rego.v1

policy_types := {"aws_iam_role_policy", "aws_iam_policy"}

managed_resources contains rc if {
	some rc in input.resource_changes
	object.get(rc, "mode", "managed") == "managed"
	is_object(rc.change.after)
}

identity_policies contains [rc.address, rc.change.after.policy] if {
	some rc in managed_resources
	rc.type in policy_types
	is_string(rc.change.after.policy)
}

identity_policies contains [rc.address, block.policy] if {
	some rc in managed_resources
	rc.type == "aws_iam_role"
	some block in rc.change.after.inline_policy
	is_string(block.policy)
	block.policy != ""
}

allow_statements contains [address, st] if {
	some [address, doc] in identity_policies
	some st in as_array(json.unmarshal(doc).Statement)
	st.Effect == "Allow"
}

# The service part of an action pattern may itself be a wildcard ("*", "bed*").
bedrock_action(action) if startswith(lower(action), "bedrock")

bedrock_action(action) if glob.match(split(lower(action), ":")[0], [], "bedrock")

bedrock_action(action) if glob.match(split(lower(action), ":")[0], [], "bedrock-mantle")

has_wildcard(s) if contains(s, "*")

has_wildcard(s) if contains(s, "?")

deny contains msg if {
	some [address, st] in allow_statements
	some action in as_array(object.get(st, "Action", []))
	bedrock_action(action)
	some resource in as_array(object.get(st, "Resource", []))
	has_wildcard(resource)
	msg := sprintf("%s: allows %s on %s; Bedrock resources must be full ARNs (no wildcards)", [address, action, resource])
}

deny contains msg if {
	some [address, st] in allow_statements
	some action in as_array(object.get(st, "Action", []))
	bedrock_action(action)
	has_wildcard(action)
	msg := sprintf("%s: allows the wildcard action %s, which reaches Bedrock; name the actions", [address, action])
}

# Allow + NotAction / NotResource grants everything that isn't listed.
deny contains msg if {
	some [address, st] in allow_statements
	st.NotAction
	msg := sprintf("%s: Allow with NotAction can grant Bedrock without naming it; list the actions", [address])
}

deny contains msg if {
	some [address, st] in allow_statements
	st.NotResource
	some action in as_array(object.get(st, "Action", []))
	bedrock_action(action)
	msg := sprintf("%s: allows %s with NotResource; Bedrock resources must be listed as full ARNs", [address, action])
}

# AWS's own policies can grant Bedrock without saying so (AdministratorAccess,
# PowerUserAccess, the SageMaker and Bedrock ones), so none is attached from this
# stack. One that is really needed is a reviewed change to this list.
allowed_aws_policies := set()

attached_policy_arns contains [rc.address, rc.change.after.policy_arn] if {
	some rc in managed_resources
	rc.type == "aws_iam_role_policy_attachment"
	is_string(rc.change.after.policy_arn)
}

attached_policy_arns contains [rc.address, arn] if {
	some rc in managed_resources
	rc.type == "aws_iam_role"
	some arn in rc.change.after.managed_policy_arns
}

deny contains msg if {
	some [address, arn] in attached_policy_arns
	startswith(arn, "arn:aws:iam::aws:policy/")
	not arn in allowed_aws_policies
	msg := sprintf("%s: attaches the AWS policy %s, which this check can't read; write the statements instead, or allow it in policy/bedrock_scope.rego", [address, arn])
}

warn contains msg if {
	some rc in input.resource_changes
	rc.type in policy_types
	rc.change.after_unknown.policy == true
	msg := sprintf("%s: policy is unknown at plan time, so its Bedrock scope was not checked", [rc.address])
}
