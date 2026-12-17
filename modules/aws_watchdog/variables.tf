variable "region" {
  type = string
}

variable "account_id" {
  type = string
}

variable "alert_email" {
  description = "Backup alert channel: an SNS email subscription (AWS mails a confirmation link). Personal data, so it stays out of this public repo: TF_VAR_alert_email. Empty = no subscription."
  type        = string
  default     = ""
}

variable "disk_high_pct" {
  description = "disk-high fires above this percentage of the server's disk. The plan said 85, but the disk was at 84% on 2026-12-17, so the default is 90; lower it after a cleanup."
  type        = number
  default     = 90
}

variable "login_days_min" {
  description = "rc-offline-or-login fires when the Claude login has fewer days left than this."
  type        = number
  default     = 3
}

variable "probe_alarms_enabled" {
  description = "Create dashboard-down and ntfy-down. They read the Jarvis/Probe metrics the prober Lambda writes (task 8.3); with no prober they would only report missing data."
  type        = bool
  default     = false
}
