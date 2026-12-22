# How the app's repository deploys: GitHub Actions swaps its own signed token for
# an hour of this service account. No key exists that could leak.
#
# What it is worth: whoever can put code on that repository's main branch can run
# it as the app, and so read student data. Main needs branch protection.

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github"
  display_name              = "GitHub Actions"
}

resource "google_iam_workload_identity_pool_provider" "app_repo" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "edu-agent"
  display_name                       = "edu-agent, main branch"

  attribute_mapping = {
    "google.subject"          = "assertion.sub"
    "attribute.repository_id" = "assertion.repository_id"
    "attribute.ref"           = "assertion.ref"
  }

  # The event list matters: pull_request_target also reports refs/heads/main, while
  # it can be made to run a stranger's code.
  attribute_condition = join(" && ", [
    "assertion.repository_id == \"${var.github_repository_id}\"",
    "assertion.ref == \"refs/heads/main\"",
    "assertion.event_name in [\"push\", \"workflow_dispatch\"]",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "deploy" {
  account_id   = "edu-deploy"
  display_name = "Education app: deploys from GitHub Actions"
}

resource "google_service_account_iam_member" "deploy_from_github" {
  service_account_id = google_service_account.deploy.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository_id/${var.github_repository_id}"
}

resource "google_artifact_registry_repository_iam_member" "deploy" {
  repository = google_artifact_registry_repository.images.name
  location   = var.region
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.deploy.member
}

# Change this service and these jobs only, not create others.
resource "google_cloud_run_v2_service_iam_member" "deploy" {
  count = local.deployed ? 1 : 0

  name     = google_cloud_run_v2_service.app[0].name
  location = var.region
  role     = "roles/run.developer"
  member   = google_service_account.deploy.member
}

resource "google_cloud_run_v2_job_iam_member" "deploy" {
  for_each = google_cloud_run_v2_job.this

  name     = each.value.name
  location = var.region
  role     = "roles/run.developer"
  member   = google_service_account.deploy.member
}

# Read-only, project-wide: gcloud follows a deploy and a job run through objects
# that take no permissions of their own (operations, executions).
resource "google_project_iam_member" "deploy_viewer" {
  project = var.project_id
  role    = "roles/run.viewer"
  member  = google_service_account.deploy.member
}

# A deploy has to be allowed to hand the app its identity.
resource "google_service_account_iam_member" "deploy_acts_as_app" {
  service_account_id = google_service_account.app.name
  role               = "roles/iam.serviceAccountUser"
  member             = google_service_account.deploy.member
}
