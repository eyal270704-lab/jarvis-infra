# The service and the jobs run one image as one identity. A separate identity for
# the jobs would hold the same three secrets, so it would protect nothing.
#
# It has no project role at all: reading its own secrets is everything it may do
# in Google Cloud.
resource "google_service_account" "app" {
  account_id   = "edu-app"
  display_name = "Education app: service and jobs"
}

resource "google_cloud_run_v2_service" "app" {
  count = local.deployed ? 1 : 0

  name                = local.service_name
  location            = var.region
  deletion_protection = false # holds no data; the database is what is protected

  # Public on purpose: students open it from home, and the app does the sign-in.
  # The check is turned off instead of granting allUsers, which organisations
  # with domain-restricted sharing refuse.
  ingress              = "INGRESS_TRAFFIC_ALL"
  invoker_iam_disabled = true

  # Across old and new revisions together, so a deploy can't double the connections.
  scaling {
    max_instance_count = var.max_instances
  }

  template {
    service_account                  = google_service_account.app.email
    timeout                          = "60s"
    max_instance_request_concurrency = 40

    scaling {
      min_instance_count = var.min_instances
      max_instance_count = var.max_instances
    }

    vpc_access {
      egress = "ALL_TRAFFIC"
      network_interfaces {
        network    = google_compute_network.this.id
        subnetwork = google_compute_subnetwork.run.id
      }
    }

    containers {
      image = var.image

      ports {
        container_port = 8000
      }

      resources {
        limits = {
          cpu    = "1"
          memory = "1Gi"
        }
        cpu_idle          = true # billed only while a request is open
        startup_cpu_boost = true
      }

      dynamic "env" {
        for_each = local.env
        content {
          name  = env.key
          value = env.value
        }
      }

      # "latest" is read when an instance starts: after adding a version, deploy a
      # new revision (runbook, key rotation).
      dynamic "env" {
        for_each = google_secret_manager_secret.app
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = env.value.secret_id
              version = "latest"
            }
          }
        }
      }

      # Three minutes: a new instance's private network can take over a minute to
      # connect (Cloud Run docs, Direct VPC egress). A revision that never passes
      # gets no traffic, so a broken deploy leaves the old one serving.
      startup_probe {
        period_seconds    = 5
        timeout_seconds   = 4
        failure_threshold = 36
        http_get {
          path = "/api/health"
          port = 8000
        }
      }

      # Slow to act (5 minutes): /api/health asks the database, and restarting the
      # container doesn't help while the database is in maintenance.
      liveness_probe {
        period_seconds    = 30
        timeout_seconds   = 5
        failure_threshold = 10
        http_get {
          path = "/api/health"
          port = 8000
        }
      }
    }
  }

  # The app's deploy sets the image, a rollback moves the traffic, and a restart
  # is a new label (runbook). None of them is Terraform's to undo.
  lifecycle {
    ignore_changes = [client, client_version, template[0].containers[0].image, template[0].labels, traffic]
  }

  # The jobs first: the app refuses to start on a database that isn't migrated, and
  # creating the migrate job runs it.
  depends_on = [google_secret_manager_secret_iam_member.app, google_cloud_run_v2_job.this]
}

resource "google_cloud_run_v2_job" "this" {
  for_each = local.deployed ? local.jobs : {}

  name                = "edu-${each.key}"
  location            = var.region
  deletion_protection = false

  # Run once when created, and done only when that run succeeded.
  run_execution_token = each.key == "migrate" ? "first" : null

  template {
    template {
      service_account = google_service_account.app.email
      timeout         = "900s"
      max_retries     = each.key == "admin" ? 0 : 1 # the private network can be slow to connect; the other three are safe to repeat

      vpc_access {
        egress = "ALL_TRAFFIC"
        network_interfaces {
          network    = google_compute_network.this.id
          subnetwork = google_compute_subnetwork.run.id
        }
      }

      containers {
        image   = var.image
        command = ["eduagent"]
        args    = each.value.args

        resources {
          limits = {
            cpu    = "1"
            memory = "1Gi"
          }
        }

        dynamic "env" {
          for_each = local.env
          content {
            name  = env.key
            value = env.value
          }
        }

        dynamic "env" {
          for_each = google_secret_manager_secret.app
          content {
            name = env.key
            value_source {
              secret_key_ref {
                secret  = env.value.secret_id
                version = "latest"
              }
            }
          }
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [client, client_version, template[0].template[0].containers[0].image]
  }

  depends_on = [google_secret_manager_secret_iam_member.app]
}

# The scheduler's identity may start those jobs and nothing else.
resource "google_service_account" "scheduler" {
  account_id   = "edu-scheduler"
  display_name = "Education app: starts the scheduled jobs"
}

resource "google_cloud_run_v2_job_iam_member" "scheduler" {
  for_each = local.scheduled_jobs

  name     = google_cloud_run_v2_job.this[each.key].name
  location = var.region
  role     = "roles/run.invoker"
  member   = google_service_account.scheduler.member
}

resource "google_cloud_scheduler_job" "this" {
  for_each = local.scheduled_jobs

  name             = "edu-${each.key}"
  region           = var.region
  schedule         = each.value.schedule
  time_zone        = "Asia/Jerusalem"
  attempt_deadline = "60s"

  retry_config {
    retry_count = 3
  }

  http_target {
    http_method = "POST"
    uri         = "https://run.googleapis.com/v2/${google_cloud_run_v2_job.this[each.key].id}:run"

    oauth_token {
      service_account_email = google_service_account.scheduler.email
    }
  }

  depends_on = [google_cloud_run_v2_job_iam_member.scheduler]
}
