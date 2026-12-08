package main

import rego.v1

nova := "arn:aws:bedrock:eu-central-1::foundation-model/amazon.nova-micro-v1:0"

role_policy(statement) := {"resource_changes": [{
	"address": "aws_iam_role_policy.test",
	"type": "aws_iam_role_policy",
	"provider_name": "registry.terraform.io/hashicorp/aws",
	"change": {
		"actions": ["create"],
		"after": {"policy": json.marshal({"Version": "2012-10-17", "Statement": [statement]})},
		"after_unknown": {},
	},
}]}

allow(actions, resources) := {"Effect": "Allow", "Action": actions, "Resource": resources}

test_bedrock_named_model_passes if {
	count(deny) == 0 with input as role_policy(allow("bedrock:InvokeModel", [nova]))
}

test_bedrock_star_on_star_fails if {
	count(deny) > 0 with input as role_policy(allow("bedrock:*", "*"))
}

test_bedrock_invoke_on_star_fails if {
	count(deny) == 1 with input as role_policy(allow("bedrock:InvokeModel", "*"))
}

test_bedrock_wildcard_inside_arn_fails if {
	count(deny) == 1 with input as role_policy(allow("bedrock:InvokeModel", "arn:aws:bedrock:*::foundation-model/amazon.nova-micro-v1:0"))
}

test_bedrock_wildcard_action_on_named_model_fails if {
	count(deny) == 1 with input as role_policy(allow("bedrock:Invoke*", [nova]))
}

test_bedrock_star_action_fails if {
	count(deny) > 0 with input as role_policy(allow("*", "*"))
}

test_bedrock_partial_service_name_fails if {
	count(deny) > 0 with input as role_policy(allow("bed*:InvokeModel", "*"))
}

test_bedrock_other_service_on_star_passes if {
	count(deny) == 0 with input as role_policy(allow("s3:GetObject", "*"))
}

test_bedrock_deny_statement_passes if {
	count(deny) == 0 with input as role_policy({"Effect": "Deny", "Action": "*", "Resource": "*"})
}

test_bedrock_not_action_fails if {
	count(deny) == 1 with input as role_policy({"Effect": "Allow", "NotAction": "iam:*", "Resource": "*"})
}

test_bedrock_not_resource_fails if {
	count(deny) == 1 with input as role_policy({"Effect": "Allow", "Action": "bedrock:InvokeModel", "NotResource": nova})
}

test_bedrock_unchanged_policy_is_still_checked if {
	plan := json.patch(role_policy(allow("bedrock:InvokeModel", "*")), [{"op": "replace", "path": "/resource_changes/0/change/actions", "value": ["no-op"]}])
	count(deny) == 1 with input as plan
}

test_bedrock_inline_role_policy_fails if {
	doc := json.marshal({"Statement": [allow("bedrock:InvokeModel", "*")]})
	count(deny) > 0 with input as {"resource_changes": [{
		"address": "aws_iam_role.test",
		"type": "aws_iam_role",
		"provider_name": "registry.terraform.io/hashicorp/aws",
		"change": {
			"actions": ["no-op"],
			"after": {"inline_policy": [{"name": "x", "policy": doc}]},
			"after_unknown": {},
		},
	}]}
}

attachment(arn) := {"resource_changes": [{
	"address": "aws_iam_role_policy_attachment.test",
	"type": "aws_iam_role_policy_attachment",
	"provider_name": "registry.terraform.io/hashicorp/aws",
	"change": {"actions": ["create"], "after": {"policy_arn": arn}, "after_unknown": {}},
}]}

test_bedrock_aws_bedrock_policy_attachment_fails if {
	count(deny) == 1 with input as attachment("arn:aws:iam::aws:policy/AmazonBedrockFullAccess")
}

test_bedrock_aws_admin_policy_attachment_fails if {
	count(deny) == 1 with input as attachment("arn:aws:iam::aws:policy/AdministratorAccess")
}

test_bedrock_aws_power_user_attachment_fails if {
	count(deny) == 1 with input as attachment("arn:aws:iam::aws:policy/PowerUserAccess")
}

test_bedrock_own_policy_attachment_passes if {
	count(deny) == 0 with input as attachment("arn:aws:iam::111111111111:policy/jarvis-infra-example")
}

test_bedrock_unknown_policy_warns if {
	plan := {"resource_changes": [{
		"address": "aws_iam_role_policy.test",
		"type": "aws_iam_role_policy",
		"provider_name": "registry.terraform.io/hashicorp/aws",
		"change": {"actions": ["create"], "after": {}, "after_unknown": {"policy": true}},
	}]}
	count(warn) == 1 with input as plan
	count(deny) == 0 with input as plan
}
