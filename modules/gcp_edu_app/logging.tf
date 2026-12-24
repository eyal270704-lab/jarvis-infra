# Logs hold addresses, browser names and pseudonymous ids (s_...), which is still
# personal data, so they get a bucket in Israel for 30 days and skip the
# project's default bucket, which is "global" and can't be moved.
#
# Request and response bodies are never in them: Cloud Run logs the request line
# and status only, the app doesn't log student text, and Postgres is told not to
# quote statements or rows (database.tf).
#
# What stays outside: Google's own admin audit log (who changed which resource,
# 400 days, global). It names operators and resources, not students.

locals {
  log_filter = "resource.type=(\"cloud_run_revision\" OR \"cloud_run_job\" OR \"cloudsql_database\" OR \"cloud_scheduler_job\")"
}

resource "google_logging_project_bucket_config" "app" {
  project        = var.project_id
  location       = var.region
  bucket_id      = "edu"
  retention_days = 30
  description    = "Education app: 30 days, in Israel"
}

resource "google_logging_project_sink" "app" {
  name                   = "edu-to-israel"
  destination            = "logging.googleapis.com/${google_logging_project_bucket_config.app.id}"
  filter                 = local.log_filter
  unique_writer_identity = true

  exclusions {
    name        = "health-checks"
    description = "Every probe, every few seconds"
    filter      = "httpRequest.requestUrl:\"/api/health\" AND httpRequest.status=200"
  }

  # Debug output is where an application is most likely to print a payload.
  exclusions {
    name        = "debug"
    description = "Debug lines are for a laptop, not for real students"
    filter      = "severity=DEBUG"
  }
}

# Applies to the project's _Default sink: the same entries are not kept there too.
resource "google_logging_project_exclusion" "not_in_global_bucket" {
  name        = "edu-only-in-israel"
  description = "Kept in the edu bucket in Israel instead"
  filter      = local.log_filter

  depends_on = [google_logging_project_sink.app]
}
