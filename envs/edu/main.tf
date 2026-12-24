# The education pilot: separate from envs/prod in every way that matters (its own
# cloud, project, state and identities). Applied by hand, never by CI.
# Why: docs/adr/0009. How: docs/runbooks/edu-pilot.md.

locals {
  labels = {
    project    = "edu"
    managed-by = "terraform"
    stack      = "edu"
  }

  # cloudresourcemanager and serviceusage are switched on by hand first (runbook):
  # Terraform needs them to switch on the others.
  apis = [
    "artifactregistry.googleapis.com",
    "billingbudgets.googleapis.com",
    "cloudscheduler.googleapis.com",
    "compute.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "run.googleapis.com",
    "secretmanager.googleapis.com",
    "servicenetworking.googleapis.com",
    "sqladmin.googleapis.com",
    "sts.googleapis.com",
  ]
}

resource "google_project_service" "this" {
  for_each = toset(local.apis)

  service            = each.value
  disable_on_destroy = false
}

module "app" {
  source = "../../modules/gcp_edu_app"

  project_id           = var.project_id
  project_number       = var.project_number
  region               = var.region
  image                = var.image
  public_host          = try(var.custom_domain.hostname, null)
  database_instance    = var.database_instance
  database_tier        = var.database_tier
  min_instances        = var.min_instances
  max_instances        = var.max_instances
  github_repository_id = var.github_repository_id
  alert_email          = var.alert_email
  billing_account      = var.billing_account
  monthly_budget       = var.monthly_budget

  depends_on = [google_project_service.this]
}

module "domain" {
  source = "../../modules/cloudflare_edu_domain"
  count  = var.custom_domain == null ? 0 : 1

  account_id  = var.custom_domain.cloudflare_account_id
  zone_id     = var.custom_domain.cloudflare_zone_id
  hostname    = var.custom_domain.hostname
  origin_host = module.app.run_host
}
