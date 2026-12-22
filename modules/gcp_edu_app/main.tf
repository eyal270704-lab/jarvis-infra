# The education pilot on Google Cloud (docs/adr/0009): one container on Cloud Run,
# one Postgres, both in Tel Aviv. Everything here is separate from the Jarvis
# stack: its own cloud, project, state and identities.
#
#   browser ── https ── Cloud Run "edu" ── private network ── Cloud SQL "edu-db"
#                       Cloud Run jobs ───┘   (no public address on the database,
#                       (migrate, weekly,      no way out to the internet from
#                        purge, admin)         the containers)
#
# Two steps by design: with image = "" an apply makes the registry, the database,
# the empty secrets and the deploy identity; once an image is pushed and the
# secrets have values, the same apply with the image named migrates the database
# and adds the rest.

locals {
  service_name = "edu"
  deployed     = var.image != ""

  # Cloud Run's address can be computed, so the app can be told its own URL in
  # the same apply that creates it.
  run_host = "${local.service_name}-${var.project_number}.${var.region}.run.app"
  base_url = "https://${coalesce(var.public_host, local.run_host)}"

  # Read by the app's settings.py, and FORWARDED_ALLOW_IPS by uvicorn.
  #
  # Sign-in limits count failures per visitor address, so the address must be real
  # and must not be the visitor's to choose. On run.app: uvicorn takes the last
  # X-Forwarded-For entry that isn't Google's own (link-local) front end, which
  # should be the one Google wrote; Google doesn't document it, so the runbook tests
  # it (step 8). CF-Connecting-IP is trusted only when Cloudflare is in front,
  # because on run.app anyone can send that header.
  env = {
    EDU_MODE            = "pilot"
    EDU_LLM             = "none"
    EDU_BASE_URL        = local.base_url
    EDU_TRUST_PROXY     = var.public_host == null ? "0" : "1"
    FORWARDED_ALLOW_IPS = "169.254.0.0/16"
  }

  # Setting -> secret name. In pilot mode the app and its command line both refuse
  # to start unless all three are set.
  secrets = {
    EDU_DATABASE_URL = "edu-database-url"
    EDU_SECRET_KEY   = "edu-secret-key"
    EDU_DATA_KEY     = "edu-data-key"
  }

  # Israel time. The weekly run comes after the last school day; the purge is daily.
  jobs = {
    migrate = { args = ["migrate"], schedule = null }
    weekly  = { args = ["weekly"], schedule = "7 15 * * 5" }
    purge   = { args = ["purge"], schedule = "17 3 * * *" }
    # Everything done by hand: gcloud run jobs execute edu-admin --args=create-staff,...
    admin = { args = ["--help"], schedule = null }
  }
  scheduled_jobs = { for name, job in local.jobs : name => job if job.schedule != null && local.deployed }
}

resource "google_artifact_registry_repository" "images" {
  repository_id = "edu"
  location      = var.region
  format        = "DOCKER"
  description   = "Images of the education app, tagged by commit and deployed by digest"

  # Tags can move, so deploys and rollbacks name the digest. (Immutable tags would
  # do the same, but then the clean-up below can delete nothing.)

  # Billed per image; the app's CI is the place to scan.
  vulnerability_scanning_config {
    enablement_config = "DISABLED"
  }

  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 10
    }
  }
  cleanup_policies {
    id     = "delete-old"
    action = "DELETE"
    condition {
      older_than = "2592000s" # 30 days
    }
  }
}
