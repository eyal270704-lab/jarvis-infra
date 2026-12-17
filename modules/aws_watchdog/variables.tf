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

variable "lambda_source_dir" {
  description = "Directory with prober.py and notifier.py (the repo's lambda/ folder). The caller passes it because path.module differs per stack."
  type        = string
}

variable "ssm_prefix" {
  description = "SSM path of the watchdog's parameters: access_client_id, access_client_secret (written by the envs/prod apply) and ntfy_sh_topic (set by hand). Created by bootstrap."
  type        = string
  default     = "/jarvis/watchdog"
}

variable "dashboard_url" {
  description = "The health URL the prober calls through Cloudflare Access (service token)."
  type        = string
}

variable "ntfy_url" {
  description = "ntfy's public health URL."
  type        = string
}
