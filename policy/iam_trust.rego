# Policy check on `terraform show -json` plan output (conftest).
#
# Why: ci-apply may create roles (with the workload boundary), and IAM can't
# tell a good trust policy from a bad one. A new role that trusts the GitHub
# OIDC provider with a loose `sub` would hand AWS credentials to any repo or
# branch that matches. This check fails the plan before that can be applied.
#
# Fails closed: a trust policy that is unknown at plan time is rejected.
package main

import rego.v1

github_issuer := "token.actions.githubusercontent.com"

sub_key := "token.actions.githubusercontent.com:sub"

aud_key := "token.actions.githubusercontent.com:aud"

# Immutable subject format (owner@id/repo@id), the format this repo's tokens carry.
allowed_sub_prefix := "repo:eyal270704-lab@233341997/jarvis-infra@1475795913:"

boundary_suffix := ":policy/jarvis-infra-ci-workload-boundary"

as_array(x) := x if is_array(x)

as_array(x) := [x] if not is_array(x)

roles contains rc if {
	some rc in input.resource_changes
	rc.type == "aws_iam_role"
	some action in rc.change.actions
	action in {"create", "update"}
}

statements(rc) := as_array(json.unmarshal(rc.change.after.assume_role_policy).Statement)

trusts_github(st) if {
	st.Effect == "Allow"
	some f in as_array(object.get(st.Principal, "Federated", []))
	endswith(f, concat("", ["oidc-provider/", github_issuer]))
}

cond_values(st, key) := [v |
	some op in ["StringEquals", "StringLike"]
	some v in as_array(object.get(object.get(st, "Condition", {}), op, {})[key])
]

good_sub(v) if {
	startswith(v, allowed_sub_prefix)
	not contains(v, "*")
	not contains(v, "?")
}

sub_pinned(st) if {
	subs := cond_values(st, sub_key)
	count(subs) > 0
	every v in subs {
		good_sub(v)
	}
}

aud_pinned(st) if {
	auds := cond_values(st, aud_key)
	count(auds) > 0
	every v in auds {
		v == "sts.amazonaws.com"
	}
}

wildcard_principal(st) if st.Principal == "*"

wildcard_principal(st) if {
	some p in as_array(object.get(st.Principal, "AWS", []))
	p == "*"
}

deny contains msg if {
	some rc in roles
	rc.change.after_unknown.assume_role_policy
	msg := sprintf("%s: trust policy is unknown at plan time, so it can't be checked; make it static", [rc.address])
}

deny contains msg if {
	some rc in roles
	some st in statements(rc)
	trusts_github(st)
	not sub_pinned(st)
	msg := sprintf("%s: trusts GitHub OIDC but sub is not pinned to exact %s<context> values (no wildcards)", [rc.address, allowed_sub_prefix])
}

deny contains msg if {
	some rc in roles
	some st in statements(rc)
	trusts_github(st)
	not aud_pinned(st)
	msg := sprintf("%s: trusts GitHub OIDC but aud is not pinned to sts.amazonaws.com", [rc.address])
}

deny contains msg if {
	some rc in roles
	some st in statements(rc)
	st.Effect == "Allow"
	wildcard_principal(st)
	msg := sprintf("%s: trust policy allows any principal (*)", [rc.address])
}

# IAM enforces this too (RequireBoundary guardrail); failing at plan time is faster.
deny contains msg if {
	some rc in roles
	not endswith(object.get(rc.change.after, "permissions_boundary", ""), boundary_suffix)
	not rc.change.after_unknown.permissions_boundary
	msg := sprintf("%s: role must set permissions_boundary to the jarvis-infra-ci-workload-boundary policy", [rc.address])
}
