variable "project_id" {
  description = "Google Cloud project that holds only this stack."
  type        = string
}

variable "project_number" {
  description = "Number of that project. An input and not a data source, so CI can plan without credentials."
  type        = string
}

variable "region" {
  description = "Region of everything that has one."
  type        = string
}

variable "image" {
  description = "First image to run (<registry>/edu-agent:<commit>). Empty = no service, jobs, schedules or alerts yet: they need an image and the secret values, and both can only exist after the first apply. Later images are set by the app's own deploy, which Terraform ignores."
  type        = string
  default     = ""
}

variable "public_host" {
  description = "Host name students type when Cloudflare is in front (custom domain). Null = the run.app address."
  type        = string
  default     = null
}

variable "database_instance" {
  description = "Name of the Cloud SQL instance. Changes only after a point-in-time restore, which always makes a new instance (runbook, Restore)."
  type        = string
  default     = "edu-db"
}

variable "database_tier" {
  description = "Cloud SQL machine. db-g1-small (shared CPU, 1.7 GB) is enough for one class but has no SLA; db-custom-1-3840 is the smallest with one."
  type        = string
  default     = "db-g1-small"
}

variable "min_instances" {
  description = "Instances kept warm. 0 = free when idle, and the first visitor waits for a start; 1 costs about $13 a month."
  type        = number
  default     = 0
}

variable "max_instances" {
  description = "Upper limit for all revisions together. The app opens up to 15 database connections per instance and a job as many: keep (max_instances + 1) x 15 under the database's 100."
  type        = number
  default     = 2

  validation {
    condition     = var.max_instances >= 1 && var.max_instances <= 5
    error_message = "max_instances must be 1 to 5: more would run the database out of connections."
  }
}

variable "github_repository_id" {
  description = "Numeric id of the app's GitHub repository. The id and not the name: a deleted or renamed repository's name can be taken by someone else."
  type        = string

  validation {
    condition     = can(regex("^[0-9]+$", var.github_repository_id))
    error_message = "github_repository_id must be the numeric id (gh api repos/<owner>/<repo> --jq .id)."
  }
}

variable "alert_email" {
  description = "Where alerts and budget mails go."
  type        = string
  sensitive   = true
}

variable "billing_account" {
  description = "Billing account the budget is set on (XXXXXX-XXXXXX-XXXXXX)."
  type        = string
  sensitive   = true
}

variable "monthly_budget" {
  description = "Whole units a month, in the billing account's own currency. It warns by mail and stops nothing."
  type        = number
}
