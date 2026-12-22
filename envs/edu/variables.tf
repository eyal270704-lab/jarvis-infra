variable "project_id" {
  description = "Google Cloud project that holds only this stack. Kept out of this public repo: terraform.tfvars."
  type        = string
}

variable "project_number" {
  description = "Its number: gcloud projects describe <id> --format='value(projectNumber)'."
  type        = string

  validation {
    condition     = can(regex("^[0-9]+$", var.project_number))
    error_message = "project_number is the numeric one, not the project id."
  }
}

variable "region" {
  description = "Tel Aviv, and nowhere else: students' data stays in Israel."
  type        = string
  default     = "me-west1"

  validation {
    condition     = var.region == "me-west1"
    error_message = "The pilot's data has to stay in Israel, and me-west1 is Google's only region there (docs/adr/0009)."
  }
}

variable "image" {
  description = "First image to run, by digest. Empty on the first apply (docs/runbooks/edu-pilot.md, step 3); after that the app's deploy sets it and this value no longer matters."
  type        = string
  default     = ""

  validation {
    condition     = var.image == "" || can(regex("@sha256:[0-9a-f]{64}$", var.image))
    error_message = "image must end in @sha256:<digest>: a tag can be moved to other code."
  }
}

variable "database_instance" {
  description = "Cloud SQL instance name. Change it only after a point-in-time restore (runbook, Restore)."
  type        = string
  default     = "edu-db"
}

variable "database_tier" {
  description = "db-g1-small: about $28 a month, no SLA. db-custom-1-3840: about $54, with one."
  type        = string
  default     = "db-g1-small"
}

variable "min_instances" {
  description = "1 keeps the site warm for about $13 a month; 0 lets a first visitor wait for a cold start."
  type        = number
  default     = 0
}

variable "max_instances" {
  description = "Upper limit of app instances. Two serve a class many times over."
  type        = number
  default     = 2
}

variable "github_repository_id" {
  description = "Numeric id of the app's repository, the only one that may deploy: gh api repos/<owner>/<repo> --jq .id"
  type        = string
}

variable "alert_email" {
  description = "Where alerts and budget mails go. Personal data: terraform.tfvars only."
  type        = string
  sensitive   = true
}

variable "billing_account" {
  description = "Billing account id, for the budget: gcloud billing accounts list. terraform.tfvars only."
  type        = string
  sensitive   = true
}

variable "monthly_budget" {
  description = "Mail at 50% and 100% of this, in whole units of the billing account's own currency (dollars or shekels). It warns and stops nothing."
  type        = number
  default     = 50
}

variable "custom_domain" {
  description = "Optional address on Cloudflare. Null = the run.app address. Read modules/cloudflare_edu_domain first: Cloudflare then sees students' answers."
  type = object({
    hostname              = string
    cloudflare_account_id = string
    cloudflare_zone_id    = string
  })
  default = null
}
