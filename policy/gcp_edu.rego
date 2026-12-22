# Google Cloud resources (envs/edu, docs/adr/0009): what must stay true of a stack
# that holds the data of children.
#
#   1. Everything that has a location is in me-west1 (Tel Aviv), backups and
#      secret replicas included.
#   2. The database has no public address, refuses plain connections, keeps
#      backups of at most 7 days (how long a deleted student may linger), and
#      can't be deleted by a plan.
#   3. No secret value and no key can reach Terraform state.
#   4. Nothing is granted to everyone, and nobody gets owner, editor or viewer.
#   5. Only the main branch of one repository, by its numeric id, can deploy.
#
# Same package as the others: `changes` comes from iam_trust.rego. Anything that is
# unknown at plan time fails closed.
package main

import rego.v1

gcp_region := "me-west1"

google_changes contains rc if {
	some rc in changes
	startswith(rc.type, "google_")
}

# ------------------------------------------------------------------ 1. location

deny contains msg if {
	some rc in google_changes
	some key in ["location", "region"]
	value := object.get(rc.change.after, key, null)
	value != null
	value != gcp_region
	msg := sprintf("%s: %s is %q; student data stays in %s", [rc.address, key, value, gcp_region])
}

deny contains msg if {
	some rc in google_changes
	some key in ["location", "region"]
	object.get(object.get(rc.change, "after_unknown", {}), key, false) == true
	msg := sprintf("%s: %s is unknown at plan time; name it (%s)", [rc.address, key, gcp_region])
}

secret_locations(rc) := [r.location | some r in rc.change.after.replication[0].user_managed[0].replicas]

secret_in_region(rc) if {
	locations := secret_locations(rc)
	count(locations) > 0
	every l in locations {
		l == gcp_region
	}
}

deny contains msg if {
	some rc in google_changes
	rc.type == "google_secret_manager_secret"
	not secret_in_region(rc)
	msg := sprintf("%s: replicate the secret to %s only (automatic replication may leave Israel)", [rc.address, gcp_region])
}

# ------------------------------------------------------------------ 2. database

databases contains rc if {
	some rc in google_changes
	rc.type == "google_sql_database_instance"
}

db_settings(rc) := object.get(rc.change.after, "settings", [{}])[0]

db_ip(rc) := object.get(db_settings(rc), "ip_configuration", [{}])[0]

db_backup(rc) := object.get(db_settings(rc), "backup_configuration", [{}])[0]

db_retention(rc) := object.get(db_backup(rc), "backup_retention_settings", [{}])[0]

# Each default is the unsafe value, so a setting left out counts as wrong.
database_problems contains [rc.address, "ipv4_enabled must be false (no public address)"] if {
	some rc in databases
	object.get(db_ip(rc), "ipv4_enabled", true) != false
}

database_problems contains [rc.address, "ssl_mode must refuse unencrypted connections"] if {
	some rc in databases
	not object.get(db_ip(rc), "ssl_mode", "") in {"ENCRYPTED_ONLY", "TRUSTED_CLIENT_CERTIFICATE_REQUIRED"}
}

database_problems contains [rc.address, "data_api_access must stay off (it reaches a private database from the internet)"] if {
	some rc in databases
	object.get(db_settings(rc), "data_api_access", "") == "ALLOW_DATA_API"
}

database_problems contains [rc.address, "backups must be enabled"] if {
	some rc in databases
	object.get(db_backup(rc), "enabled", false) != true
}

database_problems contains [rc.address, "backups must stay in me-west1"] if {
	some rc in databases
	object.get(db_backup(rc), "location", "") != gcp_region
}

database_problems contains [rc.address, "point-in-time recovery must be enabled"] if {
	some rc in databases
	object.get(db_backup(rc), "point_in_time_recovery_enabled", false) != true
}

database_problems contains [rc.address, "backups must be kept for 7 days at most"] if {
	some rc in databases
	object.get(db_retention(rc), "retained_backups", 365) > 7
}

database_problems contains [rc.address, "deletion_protection must be true"] if {
	some rc in databases
	object.get(rc.change.after, "deletion_protection", false) != true
}

database_problems contains [rc.address, "deletion_protection_enabled must be true"] if {
	some rc in databases
	object.get(db_settings(rc), "deletion_protection_enabled", false) != true
}

deny contains msg if {
	some [address, problem] in database_problems
	msg := sprintf("%s: %s", [address, problem])
}

deny contains msg if {
	some rc in object.get(input, "resource_changes", [])
	rc.type == "google_sql_database_instance"
	"delete" in rc.change.actions
	msg := sprintf("%s: the plan deletes or replaces the database, and every student's work with it", [rc.address])
}

# ------------------------------------------------------------------- 3. secrets

value_in_state_types := {"google_secret_manager_secret_version", "google_service_account_key"}

deny contains msg if {
	some rc in google_changes
	rc.type in value_in_state_types
	msg := sprintf("%s: %s would put a secret in Terraform state; add it by hand (docs/runbooks/edu-pilot.md)", [rc.address, rc.type])
}

deny contains msg if {
	some rc in google_changes
	rc.type == "google_sql_user"
	object.get(rc.change.after, "password", null) != null
	msg := sprintf("%s: the password would be in Terraform state; make the user by hand", [rc.address])
}

# --------------------------------------------------------------------- 4. grants

google_grants contains rc if {
	some rc in google_changes
	regex.match(`_iam_(member|binding|policy)$`, rc.type)
}

everyone := {"allUsers", "allAuthenticatedUsers"}

grant_members(rc) := {rc.change.after.member} if is_string(object.get(rc.change.after, "member", null))

grant_members(rc) := {m | some m in rc.change.after.members} if is_array(object.get(rc.change.after, "members", null))

deny contains msg if {
	some rc in google_grants
	some m in grant_members(rc)
	m in everyone
	msg := sprintf("%s: grants %s to %s", [rc.address, object.get(rc.change.after, "role", "a role"), m])
}

deny contains msg if {
	some rc in google_grants
	role := object.get(rc.change.after, "role", "")
	role in {"roles/owner", "roles/editor", "roles/viewer"}
	msg := sprintf("%s: %s is far wider than any part of this stack needs", [rc.address, role])
}

# A whole policy replaces every grant there is, and its contents aren't checked above.
deny contains msg if {
	some rc in google_grants
	endswith(rc.type, "_iam_policy")
	msg := sprintf("%s: use _iam_member, one grant at a time", [rc.address])
}

# --------------------------------------------------------------------- 5. deploys

github_pinned(condition) if {
	regex.match(`(^|&& )assertion\.repository_id == "[0-9]+"( &&|$)`, condition)
	regex.match(`(^|&& )assertion\.ref == "refs/heads/main"( &&|$)`, condition)
	regex.match(`(^|&& )assertion\.event_name in \["push", "workflow_dispatch"\]( &&|$)`, condition)
	not contains(condition, "||")
}

deny contains msg if {
	some rc in google_changes
	rc.type == "google_iam_workload_identity_pool_provider"
	condition := object.get(rc.change.after, "attribute_condition", "")
	not github_pinned(condition)
	msg := sprintf("%s: attribute_condition must pin the repository id, refs/heads/main and the push and workflow_dispatch events, joined with && only", [rc.address])
}
