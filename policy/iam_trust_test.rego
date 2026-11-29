package main

import rego.v1

provider_arn := "arn:aws:iam::111111111111:oidc-provider/token.actions.githubusercontent.com"

boundary := "arn:aws:iam::111111111111:policy/jarvis-infra-ci-workload-boundary"

role(trust) := {"resource_changes": [{
	"address": "aws_iam_role.test",
	"type": "aws_iam_role",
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

test_service_role_passes if {
	trust := {"Statement": [{"Effect": "Allow", "Action": "sts:AssumeRole", "Principal": {"Service": "lambda.amazonaws.com"}}]}
	count(deny) == 0 with input as role(trust)
}

test_unknown_trust_fails if {
	inp := {"resource_changes": [{
		"address": "aws_iam_role.test",
		"type": "aws_iam_role",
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
		"change": {"actions": ["delete"], "after": null, "after_unknown": {}},
	}]}
	count(deny) == 0 with input as inp
}

test_mutable_name_form_fails if {
	# The old names-only form would match a re-created repo of the same name.
	count(deny) == 1 with input as role(github_trust("StringEquals", "repo:eyal270704-lab/jarvis-infra:environment:prod"))
}
