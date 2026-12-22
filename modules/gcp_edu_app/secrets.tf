# Created empty. The values are added by hand with gcloud, so they never reach
# Terraform, its state, git or CI (the same rule as the SSM parameters, ADR 0003).
#
# EDU_DATA_KEY encrypts every student's name: without it the names are gone, and
# no backup brings them back. Hence the protection, and a week to undo a destroy.

resource "google_secret_manager_secret" "app" {
  for_each = local.secrets

  secret_id           = each.value
  deletion_protection = true
  version_destroy_ttl = "604800s"

  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }
}

resource "google_secret_manager_secret_iam_member" "app" {
  for_each = google_secret_manager_secret.app

  secret_id = each.value.id
  role      = "roles/secretmanager.secretAccessor"
  member    = google_service_account.app.member
}
