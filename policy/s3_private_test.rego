package main

import rego.v1

aws_provider := "registry.terraform.io/hashicorp/aws"

# A bucket that is created in module.media, with its settings as the plan shows
# them for a new bucket: the blocks refer to the bucket's id, which is unknown.
media_bucket := {
	"address": "module.media.aws_s3_bucket.this",
	"module_address": "module.media",
	"type": "aws_s3_bucket",
	"provider_name": aws_provider,
	"change": {"actions": ["create"], "after": {"bucket": "jarvis-media-111111111111"}, "after_unknown": {}},
}

media_pab(flags) := {
	"address": "module.media.aws_s3_bucket_public_access_block.this",
	"module_address": "module.media",
	"type": "aws_s3_bucket_public_access_block",
	"provider_name": aws_provider,
	"change": {"actions": ["create"], "after": flags, "after_unknown": {"bucket": true}},
}

all_blocked := {
	"block_public_acls": true,
	"block_public_policy": true,
	"ignore_public_acls": true,
	"restrict_public_buckets": true,
}

ownership(mode) := {
	"address": "module.media.aws_s3_bucket_ownership_controls.this",
	"module_address": "module.media",
	"type": "aws_s3_bucket_ownership_controls",
	"provider_name": aws_provider,
	"change": {"actions": ["create"], "after": {"rule": [{"object_ownership": mode}]}, "after_unknown": {"bucket": true}},
}

plan(rcs) := {"resource_changes": rcs}

good := [media_bucket, media_pab(all_blocked), ownership("BucketOwnerEnforced")]

test_private_bucket_passes if {
	count(deny) == 0 with input as plan(good)
}

test_bucket_without_public_access_block_fails if {
	some msg in deny with input as plan([media_bucket, ownership("BucketOwnerEnforced")])
	contains(msg, "public_access_block")
}

test_each_flag_is_required if {
	some flag in pab_flags
	flags := object.union(all_blocked, {flag: false})
	some msg in deny with input as plan([media_bucket, media_pab(flags), ownership("BucketOwnerEnforced")])
	contains(msg, flag)
}

test_missing_flag_fails if {
	flags := object.remove(all_blocked, ["restrict_public_buckets"])
	some msg in deny with input as plan([media_bucket, media_pab(flags), ownership("BucketOwnerEnforced")])
	contains(msg, "restrict_public_buckets")
}

test_unknown_flag_fails_closed if {
	# a flag that is only known after apply is not in `after` at all
	p := {
		"address": "module.media.aws_s3_bucket_public_access_block.this",
		"module_address": "module.media",
		"type": "aws_s3_bucket_public_access_block",
		"provider_name": aws_provider,
		"change": {
			"actions": ["create"],
			"after": object.remove(all_blocked, ["block_public_policy"]),
			"after_unknown": {"bucket": true, "block_public_policy": true},
		},
	}
	some msg in deny with input as plan([media_bucket, p, ownership("BucketOwnerEnforced")])
	contains(msg, "block_public_policy")
}

test_public_access_block_of_another_module_does_not_count if {
	other := object.union(media_pab(all_blocked), {"module_address": "module.other"})
	some msg in deny with input as plan([media_bucket, other, ownership("BucketOwnerEnforced")])
	contains(msg, "public_access_block")
}

test_known_bucket_name_matches_block if {
	# an existing bucket: names are known, so no module match is needed
	b := object.union(media_bucket, {"change": {"actions": ["update"], "after": {"bucket": "b1"}, "after_unknown": {}}})
	p := object.union(media_pab(all_blocked), {"module_address": "module.elsewhere", "change": {"actions": ["update"], "after": object.union(all_blocked, {"bucket": "b1"}), "after_unknown": {}}})
	o := object.union(ownership("BucketOwnerEnforced"), {"module_address": "module.elsewhere", "change": {"actions": ["update"], "after": {"bucket": "b1", "rule": [{"object_ownership": "BucketOwnerEnforced"}]}, "after_unknown": {}}})
	count(deny) == 0 with input as plan([b, p, o])
}

test_bucket_without_ownership_controls_fails if {
	some msg in deny with input as plan([media_bucket, media_pab(all_blocked)])
	contains(msg, "ownership_controls")
}

test_acls_enabled_fails if {
	some msg in deny with input as plan([media_bucket, media_pab(all_blocked), ownership("ObjectWriter")])
	contains(msg, "BucketOwnerEnforced")
}

test_bucket_owner_preferred_fails if {
	count(deny) > 0 with input as plan([media_bucket, media_pab(all_blocked), ownership("BucketOwnerPreferred")])
}

test_acl_resource_fails if {
	acl := {
		"address": "module.media.aws_s3_bucket_acl.this",
		"module_address": "module.media",
		"type": "aws_s3_bucket_acl",
		"provider_name": aws_provider,
		"change": {"actions": ["create"], "after": {"acl": "private"}, "after_unknown": {}},
	}
	some msg in deny with input as plan(array.concat(good, [acl]))
	contains(msg, "ACLs are not allowed")
}

test_public_read_acl_on_bucket_fails if {
	b := object.union(media_bucket, {"change": {"actions": ["create"], "after": {"bucket": "x", "acl": "public-read"}, "after_unknown": {}}})
	some msg in deny with input as plan([b, media_pab(all_blocked), ownership("BucketOwnerEnforced")])
	contains(msg, "public-read")
}

test_private_acl_attribute_passes if {
	b := object.union(media_bucket, {"change": {"actions": ["create"], "after": {"bucket": "x", "acl": "private"}, "after_unknown": {}}})
	count(deny) == 0 with input as plan([b, media_pab(all_blocked), ownership("BucketOwnerEnforced")])
}

test_removing_the_block_alone_fails if {
	p := object.union(media_pab(all_blocked), {"change": {"actions": ["delete"], "before": all_blocked}})
	some msg in deny with input as plan([p])
	contains(msg, "removes a public access block")
}

test_replacing_the_block_passes if {
	p := object.union(media_pab(all_blocked), {"change": {"actions": ["delete", "create"], "after": all_blocked, "after_unknown": {"bucket": true}}})
	count(deny) == 0 with input as plan([media_bucket, p, ownership("BucketOwnerEnforced")])
}

test_unchanged_bucket_is_not_checked if {
	b := object.union(media_bucket, {"change": {"actions": ["no-op"], "after": {"bucket": "x"}}})
	count(deny) == 0 with input as plan([b])
}

# A bucket that only gets a tag update, next to its unchanged blocks (no-op). The
# blocks are still in the plan JSON, with their `after`.
test_tag_only_update_with_noop_blocks_passes if {
	b := object.union(media_bucket, {"change": {"actions": ["update"], "after": {"bucket": "b1", "tags": {"a": "b"}}, "after_unknown": {}}})
	p := object.union(media_pab(all_blocked), {"change": {"actions": ["no-op"], "after": object.union(all_blocked, {"bucket": "b1"}), "after_unknown": {}}})
	o := object.union(ownership("BucketOwnerEnforced"), {"change": {"actions": ["no-op"], "after": {"bucket": "b1", "rule": [{"object_ownership": "BucketOwnerEnforced"}]}, "after_unknown": {}}})
	count(deny) == 0 with input as plan([b, p, o])
}

test_tag_only_update_with_noop_open_block_still_fails if {
	# an unchanged block that was never fully closed is still caught
	b := object.union(media_bucket, {"change": {"actions": ["update"], "after": {"bucket": "b1"}, "after_unknown": {}}})
	p := object.union(media_pab(all_blocked), {"change": {"actions": ["no-op"], "after": object.union(all_blocked, {"bucket": "b1", "block_public_policy": false}), "after_unknown": {}}})
	o := object.union(ownership("BucketOwnerEnforced"), {"change": {"actions": ["no-op"], "after": {"bucket": "b1", "rule": [{"object_ownership": "BucketOwnerEnforced"}]}, "after_unknown": {}}})
	some msg in deny with input as plan([b, p, o])
	contains(msg, "block_public_policy")
}

test_tag_only_update_with_deleted_block_fails if {
	# a block that is being deleted doesn't count as present
	b := object.union(media_bucket, {"change": {"actions": ["update"], "after": {"bucket": "b1"}, "after_unknown": {}}})
	p := object.union(media_pab(all_blocked), {"change": {"actions": ["delete"], "before": object.union(all_blocked, {"bucket": "b1"}), "after": null, "after_unknown": {}}})
	o := object.union(ownership("BucketOwnerEnforced"), {"change": {"actions": ["no-op"], "after": {"bucket": "b1", "rule": [{"object_ownership": "BucketOwnerEnforced"}]}, "after_unknown": {}}})
	some msg in deny with input as plan([b, p, o])
	contains(msg, "public_access_block")
}
