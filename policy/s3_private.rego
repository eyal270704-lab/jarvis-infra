# Every S3 bucket a plan creates or changes must be private and ACL-free.
#
# Why: a bucket without a public access block is one bucket policy or one object
# ACL away from serving its contents to the internet, and the media bucket will
# hold renders and vault backups. Same package as the other policies, so the
# `changes` set from iam_trust.rego (managed resources being created or updated)
# is reused and every deny shows up in one conftest run.
#
# What is checked, per aws_s3_bucket being created or updated:
#   1. an aws_s3_bucket_public_access_block exists for it, with all four flags true
#   2. aws_s3_bucket_ownership_controls exists for it with BucketOwnerEnforced
#      (ACLs disabled)
# and, for the whole plan:
#   3. no aws_s3_bucket_acl, and no aws_s3_bucket with a non-private `acl`
#   4. no change that deletes a public access block without replacing it
#
# Matching a block to its bucket: the block's `bucket` is the bucket's id, which
# is unknown at plan time for a new bucket. So the block matches when its
# `bucket` equals the bucket's name (existing bucket), or, when unknown, when it
# sits in the same module (new bucket). Two buckets in one module therefore
# share a match; keep one bucket per module, or give the check a reason to be
# stricter. Anything unknown fails closed.
package main

import rego.v1

pab_flags := ["block_public_acls", "block_public_policy", "ignore_public_acls", "restrict_public_buckets"]

buckets contains rc if {
	some rc in changes
	rc.type == "aws_s3_bucket"
}

# Every managed resource that exists after the plan: created, updated, replaced
# or left alone (no-op). The blocks must come from here and not from `changes`:
# a bucket that only gets a tag update is checked, while its unchanged block is a
# no-op and would otherwise look missing.
live contains rc if {
	some rc in object.get(input, "resource_changes", [])
	object.get(rc, "mode", "managed") == "managed"
	rc.change.after != null
}

pabs contains rc if {
	some rc in live
	rc.type == "aws_s3_bucket_public_access_block"
}

ownership_controls contains rc if {
	some rc in live
	rc.type == "aws_s3_bucket_ownership_controls"
}

same_module(a, b) if object.get(a, "module_address", "") == object.get(b, "module_address", "")

belongs_to(x, b) if x.change.after.bucket == b.change.after.bucket

belongs_to(x, b) if {
	x.change.after_unknown.bucket == true
	same_module(x, b)
}

has_pab(b) if {
	some p in pabs
	belongs_to(p, b)
}

has_ownership(b) if {
	some o in ownership_controls
	belongs_to(o, b)
}

deny contains msg if {
	some b in buckets
	not has_pab(b)
	msg := sprintf("%s: S3 bucket has no aws_s3_bucket_public_access_block in the plan; every bucket must block public access", [b.address])
}

deny contains msg if {
	some b in buckets
	some p in pabs
	belongs_to(p, b)
	some flag in pab_flags
	object.get(p.change.after, flag, false) != true
	msg := sprintf("%s: %s must be true on %s (public access block)", [p.address, flag, b.address])
}

deny contains msg if {
	some b in buckets
	not has_ownership(b)
	msg := sprintf("%s: S3 bucket has no aws_s3_bucket_ownership_controls with BucketOwnerEnforced, so ACLs are not disabled", [b.address])
}

deny contains msg if {
	some b in buckets
	some o in ownership_controls
	belongs_to(o, b)
	object.get(object.get(o.change.after, "rule", [{}])[0], "object_ownership", "") != "BucketOwnerEnforced"
	msg := sprintf("%s: object_ownership must be BucketOwnerEnforced on %s (no ACLs)", [o.address, b.address])
}

deny contains msg if {
	some rc in changes
	rc.type == "aws_s3_bucket_acl"
	msg := sprintf("%s: S3 ACLs are not allowed; access is IAM and bucket policy only", [rc.address])
}

deny contains msg if {
	some b in buckets
	acl := object.get(b.change.after, "acl", null)
	acl != null
	acl != "private"
	msg := sprintf("%s: acl is %q; buckets must be private (and ACLs disabled)", [b.address, acl])
}

deny contains msg if {
	some rc in object.get(input, "resource_changes", [])
	rc.type == "aws_s3_bucket_public_access_block"
	rc.change.actions == ["delete"]
	msg := sprintf("%s: removes a public access block without replacing it", [rc.address])
}
