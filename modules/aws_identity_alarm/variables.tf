variable "region" {
  type = string
}

variable "account_id" {
  type = string
}

variable "vps_role_arns" {
  description = "Roles that only the VPS may use (server and pcbridge). CreateSession for these from an IP outside allowed_source_ips alarms."
  type        = list(string)
}

variable "other_role_arns" {
  description = "The other known roles (PC, agent). Using a role outside vps_role_arns + other_role_arns alarms."
  type        = list(string)
}

variable "allowed_source_ips" {
  description = "Exact source addresses, IPv4 and IPv6, the VPS-pinned roles may be used from (EventBridge cannot negate a CIDR). Must hold every address family the server can reach AWS over; verify with the lookup-events check in the README."
  type        = list(string)

  validation {
    condition     = length(var.allowed_source_ips) > 0
    error_message = "An empty allow-list would alarm on every session."
  }

  validation {
    condition     = length([for a in var.allowed_source_ips : a if !can(regex("^[0-9a-fA-F:.]+$", a))]) == 0
    error_message = "Exact addresses only (IPv4 or IPv6), no CIDR ranges: EventBridge anything-but matches the string."
  }
}

variable "notifier_function_name" {
  description = "The M8 notifier Lambda (module.watchdog.notifier_function_name)."
  type        = string
}

variable "notifier_function_arn" {
  type = string
}
