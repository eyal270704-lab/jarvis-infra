variable "account_id" {
  description = "AWS account id. Appended to the bucket name, because bucket names are global (same habit as jarvis-tfstate-<account>)."
  type        = string
}

variable "name_prefix" {
  description = "Bucket name prefix; the bucket is <name_prefix>-<account_id>."
  type        = string
  default     = "jarvis-media"
}

variable "ig_expire_days" {
  description = "ig/<post-id>/<n>.jpg: images Instagram fetches once. The poster deletes them after publishing; this is the backstop."
  type        = number
  default     = 1
}

variable "renders_expire_days" {
  description = "renders/<job-id>/<file>: finished PC jobs (videos, PDFs)."
  type        = number
  default     = 14
}

variable "backup_expire_days" {
  description = "backup/vault-YYYY-MM-DD.bundle: the nightly git bundle of the vault."
  type        = number
  default     = 30
}

variable "abort_multipart_days" {
  description = "Incomplete multipart uploads (big videos) are aborted after this many days, so half-written parts don't bill forever."
  type        = number
  default     = 2
}

variable "job_status_expire_days" {
  description = "state/jobs/<job-id>.json: the PC worker's status object per job (started, done, failed). Read by the server while the job is fresh."
  type        = number
  default     = 14
}
