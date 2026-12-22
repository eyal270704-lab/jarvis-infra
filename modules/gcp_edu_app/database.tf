# The only place that holds student data. Private address only, encrypted
# connections only, backups in the same region.
#
# The database user is made by hand (docs/runbooks/edu-pilot.md): its password
# would otherwise sit in Terraform state.

resource "google_sql_database_instance" "this" {
  name             = var.database_instance
  region           = var.region
  database_version = "POSTGRES_16"

  # Guards Terraform; deletion_protection_enabled below guards the console and gcloud.
  deletion_protection = true

  settings {
    tier              = var.database_tier
    edition           = "ENTERPRISE" # Postgres 16 defaults to ENTERPRISE_PLUS, which has no small machines
    availability_type = "ZONAL"

    disk_type             = "PD_SSD"
    disk_size             = 10
    disk_autoresize       = true
    disk_autoresize_limit = 20

    deletion_protection_enabled = true

    ip_configuration {
      ipv4_enabled       = false
      private_network    = google_compute_network.this.id
      allocated_ip_range = google_compute_global_address.sql.name
      ssl_mode           = "ENCRYPTED_ONLY"
    }

    # location matters: left out, backups go to a multi-region outside Israel.
    # The recovery logs always stay in the instance's region.
    #
    # Seven days is also how long a deleted student stays in backups. Longer
    # retention would break the deletion promise in the app's privacy rules.
    backup_configuration {
      enabled                        = true
      location                       = var.region
      start_time                     = "23:00" # UTC: night in Israel
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7

      backup_retention_settings {
        retained_backups = 7
        retention_unit   = "COUNT"
      }
    }

    maintenance_window {
      day          = 6 # Saturday
      hour         = 1 # UTC
      update_track = "stable"
    }

    database_flags {
      name  = "max_connections"
      value = "100"
    }
    database_flags {
      name  = "log_connections"
      value = "on"
    }
    database_flags {
      name  = "log_disconnections"
      value = "on"
    }
    database_flags {
      name  = "log_lock_waits"
      value = "on"
    }

    # Postgres quotes the failing statement, and the row that broke a constraint,
    # in its error log. Those can be a student's data, so neither is logged.
    database_flags {
      name  = "log_min_error_statement"
      value = "panic"
    }
    database_flags {
      name  = "log_error_verbosity"
      value = "terse"
    }
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [settings[0].disk_size] # grows by itself; a smaller value here would mean a rebuild
  }

  depends_on = [google_service_networking_connection.sql]
}

resource "google_sql_database" "edu" {
  name     = "edu"
  instance = google_sql_database_instance.this.name
}
