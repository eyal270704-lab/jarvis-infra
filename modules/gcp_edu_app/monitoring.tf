# Three alerts, one mailbox: the site is down, requests fail, a job failed.

resource "google_monitoring_notification_channel" "email" {
  display_name = "Education app alerts"
  type         = "email"

  labels = {
    email_address = var.alert_email
  }
}

# Asked from Google's checkers around the world, so it sees what a student sees.
# The answer holds no personal data. Every five minutes also happens to keep one
# instance warm most of the time, at no cost.
resource "google_monitoring_uptime_check_config" "health" {
  count = local.deployed ? 1 : 0

  display_name = "edu health"
  period       = "300s"
  timeout      = "60s" # a cold start is slow, not down

  http_check {
    path         = "/api/health"
    port         = 443
    use_ssl      = true
    validate_ssl = true
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = local.run_host
    }
  }

  depends_on = [google_cloud_run_v2_service.app]
}

resource "google_monitoring_alert_policy" "down" {
  count = local.deployed ? 1 : 0

  display_name          = "edu: site is down"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.email.name]

  conditions {
    display_name = "Health check fails from more than one place"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.health[0].uptime_check_id}\" AND resource.type=\"uptime_url\""
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      duration        = "300s"
      aggregations {
        alignment_period     = "1200s"
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.*"]
      }
      trigger {
        count = 1
      }
    }
  }

  documentation {
    content = "docs/runbooks/edu-pilot.md in jarvis-infra: Rollback, then Restore."
  }
}

resource "google_monitoring_alert_policy" "errors" {
  count = local.deployed ? 1 : 0

  display_name          = "edu: requests fail"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.email.name]

  conditions {
    display_name = "More than 5 server errors in 5 minutes"
    condition_threshold {
      filter          = "metric.type=\"run.googleapis.com/request_count\" AND resource.type=\"cloud_run_revision\" AND metric.label.response_code_class=\"5xx\""
      comparison      = "COMPARISON_GT"
      threshold_value = 5
      duration        = "0s"
      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_DELTA"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }
}

# A purge that fails means student data outliving its date, so one failure is enough.
resource "google_monitoring_alert_policy" "job_failed" {
  count = local.deployed ? 1 : 0

  display_name          = "edu: a job failed"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.email.name]

  conditions {
    display_name = "An execution ended in failure"
    condition_threshold {
      filter          = "metric.type=\"run.googleapis.com/job/completed_execution_count\" AND resource.type=\"cloud_run_job\" AND metric.label.result=\"failed\""
      comparison      = "COMPARISON_GT"
      threshold_value = 0
      duration        = "0s"
      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_DELTA"
        cross_series_reducer = "REDUCE_SUM"
        group_by_fields      = ["resource.label.job_name"]
      }
    }
  }
}

# Warns, stops nothing: Google has no spending cap, and its cost data lags by up
# to a day. What bounds the cost is max_instances and the fixed database size.
resource "google_billing_budget" "monthly" {
  billing_account = var.billing_account
  display_name    = "Education pilot"

  budget_filter {
    projects = ["projects/${var.project_number}"]
  }

  # No currency: it must be the billing account's own, which may not be dollars.
  amount {
    specified_amount {
      units = tostring(var.monthly_budget)
    }
  }

  threshold_rules {
    threshold_percent = 0.5
  }
  threshold_rules {
    threshold_percent = 1.0
  }
  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  all_updates_rule {
    monitoring_notification_channels = [google_monitoring_notification_channel.email.id]
  }
}
