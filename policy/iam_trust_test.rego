package main

import rego.v1

provider_arn := "arn:aws:iam::111111111111:oidc-provider/token.actions.githubusercontent.com"

boundary := "arn:aws:iam::111111111111:policy/jarvis-infra-ci-workload-boundary"

aws := "registry.terraform.io/hashicorp/aws"

role(trust) := {"resource_changes": [{
	"address": "aws_iam_role.test",
	"type": "aws_iam_role",
	"provider_name": aws,
	"change": {
		"actions": ["create"],
		"after": {"assume_role_policy": json.marshal(trust), "permissions_boundary": boundary},
		"after_unknown": {},
	},
}]}

github_trust(op, subs) := {"Version": "2012-10-17", "Statement": [{
	"Effect": "Allow",
	"Action": "sts:AssumeRoleWithWebIdentity",
	"Principal": {"Federated": provider_arn},
	# object.union merges the two blocks when op is also StringEquals, the way
	# aws_iam_policy_document emits one StringEquals {aud, sub} block.
	"Condition": object.union(
		{"StringEquals": {"token.actions.githubusercontent.com:aud": "sts.amazonaws.com"}},
		{op: {"token.actions.githubusercontent.com:sub": subs}}, # merged recursively
	),
}]}

test_pinned_environment_passes if {
	count(deny) == 0 with input as role(github_trust("StringEquals", "repo:eyal270704-lab@233341997/jarvis-infra@1475795913:environment:prod"))
}

test_pinned_list_passes if {
	subs := ["repo:eyal270704-lab@233341997/jarvis-infra@1475795913:pull_request", "repo:eyal270704-lab@233341997/jarvis-infra@1475795913:ref:refs/heads/main"]
	count(deny) == 0 with input as role(github_trust("StringEquals", subs))
}

test_other_repo_fails if {
	count(deny) == 1 with input as role(github_trust("StringEquals", "repo:attacker/repo:ref:refs/heads/main"))
}

test_wildcard_sub_fails if {
	count(deny) == 1 with input as role(github_trust("StringLike", "repo:eyal270704-lab@233341997/jarvis-infra@1475795913:*"))
}

test_prefix_trick_fails if {
	# a longer repo id that starts with ours must not match the prefix
	count(deny) == 1 with input as role(github_trust("StringEquals", "repo:eyal270704-lab@233341997/jarvis-infra@14757959130:ref:refs/heads/main"))
}

test_one_bad_value_in_list_fails if {
	subs := ["repo:eyal270704-lab@233341997/jarvis-infra@1475795913:pull_request", "repo:attacker/repo:pull_request"]
	count(deny) == 1 with input as role(github_trust("StringEquals", subs))
}

test_missing_sub_fails if {
	trust := {"Statement": [{
		"Effect": "Allow",
		"Principal": {"Federated": provider_arn},
		"Condition": {"StringEquals": {"token.actions.githubusercontent.com:aud": "sts.amazonaws.com"}},
	}]}
	count(deny) == 1 with input as role(trust)
}

test_missing_aud_fails if {
	trust := {"Statement": {
		"Effect": "Allow",
		"Principal": {"Federated": [provider_arn]},
		"Condition": {"StringEquals": {"token.actions.githubusercontent.com:sub": "repo:eyal270704-lab@233341997/jarvis-infra@1475795913:environment:prod"}},
	}}
	count(deny) == 1 with input as role(trust)
}

test_wildcard_principal_fails if {
	trust := {"Statement": [{"Effect": "Allow", "Action": "sts:AssumeRole", "Principal": {"AWS": "*"}}]}
	count(deny) == 1 with input as role(trust)
}

test_federated_wildcard_fails if {
	trust := {"Statement": [{"Effect": "Allow", "Action": "sts:AssumeRoleWithWebIdentity", "Principal": {"Federated": "*"}}]}
	count(deny) == 1 with input as role(trust)
}

# The stack's account, the way `terraform show -json` carries data.aws_caller_identity.
with_account(inp, id) := object.union(inp, {"prior_state": {"values": {"root_module": {"resources": [{
	"address": "data.aws_caller_identity.current",
	"mode": "data",
	"type": "aws_caller_identity",
	"values": {"account_id": id},
}]}}}})

aws_trust(principal) := {"Statement": [{"Effect": "Allow", "Action": "sts:AssumeRole", "Principal": {"AWS": principal}}]}

test_own_account_principal_passes if {
	inp := with_account(role(aws_trust(["arn:aws:iam::111111111111:root", "arn:aws:iam::111111111111:role/x", "111111111111"])), "111111111111")
	count(deny) == 0 with input as inp
}

test_foreign_account_arn_fails if {
	inp := with_account(role(aws_trust("arn:aws:iam::222222222222:root")), "111111111111")
	count(deny) == 1 with input as inp
}

test_foreign_bare_account_id_fails if {
	inp := with_account(role(aws_trust("222222222222")), "111111111111")
	count(deny) == 1 with input as inp
}

test_foreign_account_in_list_fails if {
	inp := with_account(role(aws_trust(["arn:aws:iam::111111111111:root", "arn:aws:sts::222222222222:assumed-role/r/s"])), "111111111111")
	count(deny) == 1 with input as inp
}

test_unparseable_aws_principal_fails if {
	inp := with_account(role(aws_trust("AROAEXAMPLEUNIQUEID")), "111111111111")
	count(deny) == 1 with input as inp
}

test_aws_principal_without_known_account_fails if {
	# no aws_caller_identity in the plan: fail closed
	count(deny) == 1 with input as role(aws_trust("arn:aws:iam::111111111111:root"))
}

test_service_role_passes if {
	trust := {"Statement": [{"Effect": "Allow", "Action": "sts:AssumeRole", "Principal": {"Service": "lambda.amazonaws.com"}}]}
	count(deny) == 0 with input as role(trust)
}

test_unknown_trust_fails if {
	inp := {"resource_changes": [{
		"address": "aws_iam_role.test",
		"type": "aws_iam_role",
		"provider_name": aws,
		"change": {
			"actions": ["create"],
			"after": {"permissions_boundary": boundary},
			"after_unknown": {"assume_role_policy": true},
		},
	}]}
	count(deny) == 1 with input as inp
}

test_missing_boundary_fails if {
	inp := {"resource_changes": [{
		"address": "aws_iam_role.test",
		"type": "aws_iam_role",
		"provider_name": aws,
		"change": {
			"actions": ["create"],
			"after": {"assume_role_policy": json.marshal({"Statement": [{"Effect": "Allow", "Principal": {"Service": "lambda.amazonaws.com"}}]})},
			"after_unknown": {},
		},
	}]}
	count(deny) == 1 with input as inp
}

test_deleted_role_ignored if {
	inp := {"resource_changes": [{
		"address": "aws_iam_role.old",
		"type": "aws_iam_role",
		"provider_name": aws,
		"change": {"actions": ["delete"], "after": null, "after_unknown": {}},
	}]}
	count(deny) == 0 with input as inp
}

test_mutable_name_form_fails if {
	# The old names-only form would match a re-created repo of the same name.
	count(deny) == 1 with input as role(github_trust("StringEquals", "repo:eyal270704-lab/jarvis-infra:environment:prod"))
}

# ------------------------------------------------------------ Roles Anywhere

anchors := "arn:aws:rolesanywhere:eu-central-1:111111111111:trust-anchor/11111111-2222-3333-4444-555555555555"

ra_trust(conditions) := {"Version": "2012-10-17", "Statement": [{
	"Effect": "Allow",
	"Action": ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"],
	"Principal": {"Service": "rolesanywhere.amazonaws.com"},
	"Condition": conditions,
}]}

test_rolesanywhere_pinned_passes if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": anchors},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-1", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
	})
	count(deny) == 0 with input as role(trust)
}

test_rolesanywhere_without_cn_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": anchors},
		"StringEquals": {"aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
	})
	count(deny) == 1 with input as role(trust)
}

test_rolesanywhere_wildcard_cn_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": anchors},
		"StringEquals": {"aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
		"StringLike": {"aws:PrincipalTag/x509Subject/CN": "jarvis-*"},
	})
	count(deny) == 1 with input as role(trust)
}

test_rolesanywhere_loose_operator_next_to_exact_cn_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": anchors},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-1", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
		"StringLike": {"aws:PrincipalTag/x509Subject/CN": "*"},
	})
	count(deny) == 1 with input as role(trust)
}

test_rolesanywhere_without_source_arn_fails if {
	trust := ra_trust({"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-1", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"}})
	count(deny) == 1 with input as role(trust)
}

test_rolesanywhere_any_source_arn_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": "*"},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-1", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
	})
	count(deny) == 1 with input as role(trust)
}

test_rolesanywhere_wildcard_anchor_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": "arn:aws:rolesanywhere:eu-central-1:111111111111:trust-anchor/*"},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-1", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
	})
	count(deny) == 1 with input as role(trust)
}

test_rolesanywhere_exact_arn_equals_passes if {
	trust := ra_trust({
		"ArnEquals": {"aws:SourceArn": anchors},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-1", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
	})
	count(deny) == 0 with input as role(trust)
}

test_rolesanywhere_two_exact_arns_passes if {
	trust := ra_trust({
		"ArnEquals": {"aws:SourceArn": [anchors, "arn:aws:rolesanywhere:eu-central-1:111111111111:trust-anchor/66666666-7777-8888-9999-000000000000"]},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-1", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
	})
	count(deny) == 0 with input as role(trust)
}

# One certificate CN per role, from the allowlist; the fixtures are shaped like
# the trust policies modules/aws_pc_identity emits.
ra_cn(cn) := ra_trust({
	"ArnLike": {"aws:SourceArn": anchors},
	"StringEquals": {
		"aws:PrincipalTag/x509Subject/CN": cn,
		"aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca",
	},
})

test_rolesanywhere_pc_cn_passes if {
	count(deny) == 0 with input as role(ra_cn("jarvis-pc"))
}

test_rolesanywhere_bridge_cn_passes if {
	count(deny) == 0 with input as role(ra_cn("jarvis-pcbridge"))
}

test_rolesanywhere_agent_cn_passes if {
	count(deny) == 0 with input as role(ra_cn("jarvis-agent"))
}

test_rolesanywhere_drill_cn_passes if {
	count(deny) == 0 with input as role(ra_cn("jarvis-drill"))
}

# The drill role (drill_enabled): ArnEquals pinned to the one offline anchor.
test_rolesanywhere_drill_pinned_to_offline_anchor_passes if {
	trust := ra_trust({
		"ArnEquals": {"aws:SourceArn": ["arn:aws:rolesanywhere:eu-central-1:111111111111:trust-anchor/66666666-7777-8888-9999-000000000000"]},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-drill", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
	})
	count(deny) == 0 with input as role(trust)
}

test_rolesanywhere_drill_any_anchor_wildcard_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": "arn:aws:rolesanywhere:eu-central-1:111111111111:trust-anchor/*"},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-drill", "aws:PrincipalTag/x509Issuer/CN": "jarvis-rolesanywhere-ca"},
	})
	count(deny) >= 1 with input as role(trust)
}

test_rolesanywhere_agent_lookalike_cn_fails if {
	count(deny) == 1 with input as role(ra_cn("jarvis-agents"))
}

test_rolesanywhere_wrong_cn_fails if {
	# exact and pinned, but not one of ours (a typo, or a stranger's certificate)
	count(deny) == 1 with input as role(ra_cn("jarvis-pcc"))
}

test_rolesanywhere_foreign_cn_fails if {
	count(deny) == 1 with input as role(ra_cn("attacker"))
}

test_rolesanywhere_one_wrong_cn_in_list_fails if {
	count(deny) == 1 with input as role(ra_cn(["jarvis-pc", "jarvis-pcbridgee"]))
}

test_rolesanywhere_without_issuer_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": anchors},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-pc"},
	})
	count(deny) == 1 with input as role(trust)
}

test_rolesanywhere_wrong_issuer_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": anchors},
		"StringEquals": {
			"aws:PrincipalTag/x509Subject/CN": "jarvis-pc",
			"aws:PrincipalTag/x509Issuer/CN": "some-other-ca",
		},
	})
	count(deny) == 1 with input as role(trust)
}

test_rolesanywhere_loose_issuer_fails if {
	trust := ra_trust({
		"ArnLike": {"aws:SourceArn": anchors},
		"StringEquals": {"aws:PrincipalTag/x509Subject/CN": "jarvis-pc"},
		"StringLike": {"aws:PrincipalTag/x509Issuer/CN": "*"},
	})
	count(deny) == 1 with input as role(trust) # no exact issuer, a loose one next to it
}

# ------------------------------------------------------- resource allowlist

change(type, provider, actions) := {"resource_changes": [{
	"address": sprintf("%s.test", [type]),
	"mode": "managed",
	"type": type,
	"provider_name": provider,
	"change": {"actions": actions, "after": {}, "after_unknown": {}},
}]}

test_cloudformation_stack_fails if {
	count(deny) == 1 with input as change("aws_cloudformation_stack", aws, ["create"])
}

test_cloudcontrol_resource_fails if {
	count(deny) == 1 with input as change("aws_cloudcontrolapi_resource", aws, ["create"])
}

test_awscc_iam_role_fails if {
	# both: the provider isn't allowed, and it isn't an aws_iam_role either
	count(deny) == 1 with input as change("awscc_iam_role", "registry.terraform.io/hashicorp/awscc", ["create"])
}

test_unknown_provider_fails if {
	count(deny) == 1 with input as change("null_resource", "registry.terraform.io/hashicorp/null", ["create"])
}

test_iam_user_fails if {
	count(deny) == 1 with input as change("aws_iam_user", aws, ["create"])
}

test_iam_access_key_fails if {
	count(deny) == 1 with input as change("aws_iam_access_key", aws, ["create"])
}

test_iam_oidc_provider_fails if {
	count(deny) == 1 with input as change("aws_iam_openid_connect_provider", aws, ["update"])
}

test_replace_of_forbidden_type_fails if {
	count(deny) == 1 with input as change("aws_cloudformation_stack", aws, ["delete", "create"])
}

test_delete_of_forbidden_type_passes if {
	# removing one is always fine
	count(deny) == 0 with input as change("aws_cloudformation_stack", aws, ["delete"])
}

test_noop_passes if {
	count(deny) == 0 with input as change("aws_iam_user", aws, ["no-op"])
}

test_data_source_ignored if {
	inp := {"resource_changes": [{
		"address": "data.http.x",
		"mode": "data",
		"type": "http",
		"provider_name": "registry.terraform.io/hashicorp/http",
		"change": {"actions": ["read"], "after": {}, "after_unknown": {}},
	}]}
	count(deny) == 0 with input as inp
}

test_allowed_resources_pass if {
	inp := {"resource_changes": [
		{"address": "a", "mode": "managed", "type": "aws_iam_role_policy", "provider_name": aws, "change": {"actions": ["create"]}},
		{"address": "b", "mode": "managed", "type": "aws_rolesanywhere_trust_anchor", "provider_name": aws, "change": {"actions": ["create"]}},
		{"address": "c", "mode": "managed", "type": "tls_private_key", "provider_name": "registry.terraform.io/hashicorp/tls", "change": {"actions": ["create"]}},
		{"address": "d", "mode": "managed", "type": "terraform_data", "provider_name": "terraform.io/builtin/terraform", "change": {"actions": ["create"]}},
		{"address": "e", "mode": "managed", "type": "hcloud_server", "provider_name": "registry.terraform.io/hetznercloud/hcloud", "change": {"actions": ["update"]}},
		{"address": "f", "mode": "managed", "type": "cloudflare_dns_record", "provider_name": "registry.terraform.io/cloudflare/cloudflare", "change": {"actions": ["update"]}},
		{"address": "g", "mode": "managed", "type": "random_bytes", "provider_name": "registry.terraform.io/hashicorp/random", "change": {"actions": ["create"]}},
	]}
	count(deny) == 0 with input as inp
}
