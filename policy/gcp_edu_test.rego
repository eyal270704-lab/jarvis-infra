package main

import rego.v1

google_provider := "registry.terraform.io/hashicorp/google"

gcp(type, after) := {
	"address": sprintf("module.app.%s.this", [type]),
	"module_address": "module.app",
	"type": type,
	"provider_name": google_provider,
	"change": {"actions": ["create"], "after": after, "after_unknown": {}},
}

good_ip := {"ipv4_enabled": false, "ssl_mode": "ENCRYPTED_ONLY"}

good_backup := {
	"enabled": true,
	"location": "me-west1",
	"point_in_time_recovery_enabled": true,
	"backup_retention_settings": [{"retained_backups": 7}],
}

db(ip, backup, protected) := gcp("google_sql_database_instance", {
	"region": "me-west1",
	"deletion_protection": protected,
	"settings": [{
		"ip_configuration": [ip],
		"backup_configuration": [backup],
		"deletion_protection_enabled": protected,
	}],
})

good_condition := `assertion.repository_id == "1" && assertion.ref == "refs/heads/main" && assertion.event_name in ["push", "workflow_dispatch"]`

wif(condition) := gcp("google_iam_workload_identity_pool_provider", {"attribute_condition": condition})

secret(replication) := gcp("google_secret_manager_secret", {"replication": [replication]})

test_good_stack_passes if {
	count(deny) == 0 with input as plan([
		db(good_ip, good_backup, true),
		wif(good_condition),
		secret({"user_managed": [{"replicas": [{"location": "me-west1"}]}]}),
		gcp("google_cloud_run_v2_service", {"location": "me-west1"}),
		gcp("google_project_iam_member", {"role": "roles/run.viewer", "member": "serviceAccount:x@y"}),
	])
}

test_other_region_fails if {
	some msg in deny with input as plan([gcp("google_cloud_run_v2_service", {"location": "europe-west1"})])
	contains(msg, "stays in me-west1")
}

test_global_log_bucket_fails if {
	some msg in deny with input as plan([gcp("google_logging_project_bucket_config", {"location": "global"})])
	contains(msg, "stays in me-west1")
}

test_unknown_region_fails if {
	rc := object.union(
		gcp("google_compute_subnetwork", {}),
		{"change": {"actions": ["create"], "after": {}, "after_unknown": {"region": true}}},
	)
	some msg in deny with input as plan([rc])
	contains(msg, "unknown at plan time")
}

test_automatic_secret_replication_fails if {
	some msg in deny with input as plan([secret({"auto": [{}], "user_managed": []})])
	contains(msg, "replicate the secret")
}

test_second_secret_replica_abroad_fails if {
	some msg in deny with input as plan([secret({"user_managed": [{"replicas": [{"location": "me-west1"}, {"location": "europe-west1"}]}]})])
	contains(msg, "replicate the secret")
}

test_public_database_fails if {
	some msg in deny with input as plan([db({"ipv4_enabled": true, "ssl_mode": "ENCRYPTED_ONLY"}, good_backup, true)])
	contains(msg, "no public address")
}

test_unset_public_address_fails if {
	some msg in deny with input as plan([db({"ssl_mode": "ENCRYPTED_ONLY"}, good_backup, true)])
	contains(msg, "no public address")
}

test_plain_connections_fail if {
	some msg in deny with input as plan([db({"ipv4_enabled": false, "ssl_mode": "ALLOW_UNENCRYPTED_AND_ENCRYPTED"}, good_backup, true)])
	contains(msg, "unencrypted")
}

test_backup_without_location_fails if {
	some msg in deny with input as plan([db(good_ip, object.remove(good_backup, ["location"]), true)])
	contains(msg, "must stay in me-west1")
}

test_long_backup_retention_fails if {
	backup := object.union(good_backup, {"backup_retention_settings": [{"retained_backups": 30}]})
	some msg in deny with input as plan([db(good_ip, backup, true)])
	contains(msg, "7 days at most")
}

test_unprotected_database_fails if {
	some msg in deny with input as plan([db(good_ip, good_backup, false)])
	contains(msg, "deletion_protection")
}

test_replacing_the_database_fails if {
	rc := object.union(db(good_ip, good_backup, true), {"change": {"actions": ["delete", "create"]}})
	some msg in deny with input as plan([rc])
	contains(msg, "deletes or replaces the database")
}

test_secret_value_fails if {
	some msg in deny with input as plan([gcp("google_secret_manager_secret_version", {"secret": "x"})])
	contains(msg, "secret in Terraform state")
}

test_service_account_key_fails if {
	some msg in deny with input as plan([gcp("google_service_account_key", {})])
	contains(msg, "secret in Terraform state")
}

test_database_password_fails if {
	some msg in deny with input as plan([gcp("google_sql_user", {"name": "edu", "password": "x"})])
	contains(msg, "password would be in Terraform state")
}

test_grant_to_everyone_fails if {
	some msg in deny with input as plan([gcp("google_cloud_run_v2_service_iam_member", {"location": "me-west1", "role": "roles/run.invoker", "member": "allUsers"})])
	contains(msg, "allUsers")
}

test_binding_to_everyone_fails if {
	some msg in deny with input as plan([gcp("google_secret_manager_secret_iam_binding", {"role": "roles/secretmanager.secretAccessor", "members": ["user:a@example.com", "allAuthenticatedUsers"]})])
	contains(msg, "allAuthenticatedUsers")
}

test_editor_fails if {
	some msg in deny with input as plan([gcp("google_project_iam_member", {"role": "roles/editor", "member": "serviceAccount:x@y"})])
	contains(msg, "roles/editor")
}

test_repository_not_pinned_fails if {
	count(deny) > 0 with input as plan([wif(`assertion.ref == "refs/heads/main" && assertion.event_name in ["push", "workflow_dispatch"]`)])
}

test_branch_not_pinned_fails if {
	count(deny) > 0 with input as plan([wif(`assertion.repository_id == "1" && assertion.event_name in ["push", "workflow_dispatch"]`)])
}

test_events_not_pinned_fails if {
	count(deny) > 0 with input as plan([wif(`assertion.repository_id == "1" && assertion.ref == "refs/heads/main"`)])
}

test_or_in_condition_fails if {
	count(deny) > 0 with input as plan([wif(sprintf("%s || true", [good_condition]))])
}

test_missing_condition_fails if {
	count(deny) > 0 with input as plan([gcp("google_iam_workload_identity_pool_provider", {})])
}
