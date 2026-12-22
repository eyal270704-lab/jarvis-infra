# Policy check on `terraform show -json` plan output (conftest).
#
# Why: ci-apply may create roles (with the workload boundary), and IAM can't
# tell a good trust policy from a bad one. A new role that trusts the GitHub
# OIDC provider with a loose `sub` would hand AWS credentials to any repo or
# branch that matches. This check fails the plan before that can be applied.
#
# Fails closed: a trust policy that is unknown at plan time is rejected.
#
# The trust checks only see aws_iam_role. So a role (or any other principal)
# created any other way would slip past them: aws_cloudformation_stack with an
# AWS::IAM::Role in it, awscc_iam_role, aws_cloudcontrolapi_resource, a new
# provider. Those are rejected outright (resource rules at the end of this file).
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

trusts_rolesanywhere(st) if {
	st.Effect == "Allow"
	some svc in as_array(object.get(st.Principal, "Service", []))
	svc == "rolesanywhere.amazonaws.com"
}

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

wildcard_principal(st) if {
	some f in as_array(object.get(st.Principal, "Federated", []))
	f == "*"
}

# This stack's own account, from data.aws_caller_identity, which the plan reads
# (prior_state holds data sources read at plan time). If the plan has none,
# the set is empty and every AWS account principal counts as foreign: fails closed.
own_account_ids contains id if {
	walk(object.get(input, "prior_state", {}), [_, node])
	is_object(node)
	node.type == "aws_caller_identity"
	id := node.values.account_id
}

# The account of an AWS principal: a bare id, or an iam/sts ARN in any partition.
# Anything else (unique ids like AROA..., malformed values) has none: foreign.
principal_account(p) := p if regex.match(`^[0-9]{12}$`, p)

principal_account(p) := parts[4] if {
	regex.match(`^arn:aws[a-z-]*:(iam|sts)::[0-9]{12}:`, p)
	parts := split(p, ":")
}

# A rule of its own, so `not own_principal(p)` is true when principal_account(p)
# is undefined (inline, OPA hoists the call out of the negation).
own_principal(p) if principal_account(p) in own_account_ids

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

deny contains msg if {
	some rc in roles
	some st in statements(rc)
	st.Effect == "Allow"
	some p in as_array(object.get(st.Principal, "AWS", []))
	p != "*" # reported as a wildcard above
	not own_principal(p)
	msg := sprintf("%s: trust policy allows AWS principal %s, which is not in this stack's account", [rc.address, p])
}

# IAM enforces this too (RequireBoundary guardrail); failing at plan time is faster.
deny contains msg if {
	some rc in roles
	not endswith(object.get(rc.change.after, "permissions_boundary", ""), boundary_suffix)
	not rc.change.after_unknown.permissions_boundary
	msg := sprintf("%s: role must set permissions_boundary to the jarvis-infra-ci-workload-boundary policy", [rc.address])
}

# ------------------------------------------------------------ Roles Anywhere

# A role that trusts IAM Roles Anywhere must name exactly which certificate
# (subject CN) and come only through this account's trust anchors. Without
# that, any certificate from any trust anchor in the account could assume it.
x509_cn_key := "aws:PrincipalTag/x509Subject/CN"

all_cond_values(st, ops, key) := [v |
	some op in ops
	some v in as_array(object.get(object.get(st, "Condition", {}), op, {})[key])
]

cn_pinned(st) if {
	cns := all_cond_values(st, ["StringEquals"], x509_cn_key)
	count(cns) > 0
	every v in cns {
		v != ""
		not contains(v, "*")
		not contains(v, "?")
	}
	# and no looser operator on the same key next to it
	count(all_cond_values(st, ["StringLike", "StringNotEquals", "StringNotLike", "ForAnyValue:StringLike"], x509_cn_key)) == 0
}

# The only certificates a role may trust: the server's, the PC's, the PC
# bridge's and the agent bridge's (modules/aws_vps_identity, modules/aws_pc_identity,
# modules/aws_agent_identity), all issued by our own CA. A new identity is a reviewed change to this list, so a trust policy
# with a typo or a lookalike CN can't be applied by CI.
allowed_x509_cns := {"jarvis-1", "jarvis-pc", "jarvis-pcbridge", "jarvis-agent", "jarvis-drill"}

x509_issuer_key := "aws:PrincipalTag/x509Issuer/CN"

allowed_issuer := "jarvis-rolesanywhere-ca"

issuer_pinned(st) if {
	issuers := all_cond_values(st, ["StringEquals"], x509_issuer_key)
	count(issuers) > 0
	every v in issuers {
		v == allowed_issuer
	}
	count(all_cond_values(st, ["StringLike", "StringNotEquals", "StringNotLike", "ForAnyValue:StringLike"], x509_issuer_key)) == 0
}

# One exact trust anchor (id = a UUID), never trust-anchor/* (M9 9.4).
anchor_pinned(st) if {
	arns := all_cond_values(st, ["ArnEquals", "ArnLike", "StringEquals", "StringLike"], "aws:SourceArn")
	count(arns) > 0
	every v in arns {
		regex.match(`^arn:aws:rolesanywhere:[a-z0-9-]+:[0-9]{12}:trust-anchor/[0-9a-f-]{36}$`, v)
	}
}

deny contains msg if {
	some rc in roles
	some st in statements(rc)
	trusts_rolesanywhere(st)
	not cn_pinned(st)
	msg := sprintf("%s: trusts IAM Roles Anywhere but %s is not pinned to an exact value (StringEquals, no wildcards)", [rc.address, x509_cn_key])
}

# Only when the CN is exactly pinned (the rule above reports it otherwise).
deny contains msg if {
	some rc in roles
	some st in statements(rc)
	trusts_rolesanywhere(st)
	cn_pinned(st)
	some cn in all_cond_values(st, ["StringEquals"], x509_cn_key)
	not cn in allowed_x509_cns
	msg := sprintf("%s: trusts IAM Roles Anywhere certificate CN %s, which is not one of %v (add it in policy/iam_trust.rego if it is new)", [rc.address, cn, sort(allowed_x509_cns)])
}

deny contains msg if {
	some rc in roles
	some st in statements(rc)
	trusts_rolesanywhere(st)
	not issuer_pinned(st)
	msg := sprintf("%s: trusts IAM Roles Anywhere but %s is not pinned to %s (StringEquals)", [rc.address, x509_issuer_key, allowed_issuer])
}

deny contains msg if {
	some rc in roles
	some st in statements(rc)
	trusts_rolesanywhere(st)
	not anchor_pinned(st)
	msg := sprintf("%s: trusts IAM Roles Anywhere but aws:SourceArn is not pinned to one exact trust anchor ARN (no wildcard)", [rc.address])
}

# ------------------------------------------------------- resource allowlist

# Providers this repo uses. A new one is a reviewed change to this list.
allowed_providers := {
	"registry.terraform.io/hashicorp/aws",
	"registry.terraform.io/hashicorp/google", # envs/edu only, checked by policy/gcp_edu.rego
	"registry.terraform.io/hashicorp/random",
	"registry.terraform.io/hashicorp/tls",
	"registry.terraform.io/hetznercloud/hcloud",
	"registry.terraform.io/cloudflare/cloudflare",
	"terraform.io/builtin/terraform",
}

# IAM resource types CI may manage. Everything else under aws_iam_ (users,
# access keys, identity providers, groups, login profiles, ...) is out.
allowed_iam_types := {
	"aws_iam_role",
	"aws_iam_role_policy",
	"aws_iam_role_policy_attachment",
	"aws_iam_policy",
	"aws_iam_instance_profile",
	"aws_iam_service_linked_role",
}

# Types that can create IAM roles or other principals without aws_iam_role.
forbidden_types := {
	"aws_cloudformation_stack",
	"aws_cloudformation_stack_set",
	"aws_cloudformation_stack_set_instance",
	"aws_cloudformation_stack_instances",
	"aws_cloudcontrolapi_resource",
	"aws_servicecatalog_provisioned_product",
	"aws_servicecatalogappregistry_application",
	"aws_ssoadmin_account_assignment",
	"aws_ssoadmin_permission_set",
	"aws_identitystore_user",
}

changes contains rc if {
	some rc in input.resource_changes
	object.get(rc, "mode", "managed") == "managed"
	some action in rc.change.actions
	action in {"create", "update"}
}

deny contains msg if {
	some rc in changes
	not rc.provider_name in allowed_providers
	msg := sprintf("%s: provider %s is not on the allowlist in policy/iam_trust.rego", [rc.address, rc.provider_name])
}

deny contains msg if {
	some rc in changes
	startswith(rc.type, "aws_iam_")
	not rc.type in allowed_iam_types
	msg := sprintf("%s: %s is not an allowed IAM resource type (roles and their policies only)", [rc.address, rc.type])
}

deny contains msg if {
	some rc in changes
	rc.type in forbidden_types
	msg := sprintf("%s: %s can create IAM principals outside aws_iam_role, so the trust checks can't see them", [rc.address, rc.type])
}
