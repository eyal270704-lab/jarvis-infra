variable "name" {
  description = "Queue name. The dead-letter queue is <name>-dlq."
  type        = string
  default     = "jarvis-pc-jobs"
}

variable "visibility_timeout_seconds" {
  description = "How long a received message stays hidden. The worker extends it every 5 minutes while a job runs, so this only has to cover the gap after a laptop sleeps."
  type        = number
  default     = 900
}

variable "receive_wait_time_seconds" {
  description = "Long polling: a receive waits up to this long for a message instead of returning empty (fewer requests, free tier)."
  type        = number
  default     = 20
}

variable "message_retention_seconds" {
  description = "How long a job may wait for the PC to wake up."
  type        = number
  default     = 345600 # 4 days
}

variable "dlq_message_retention_seconds" {
  description = "How long a failed job stays in the dead-letter queue for a look."
  type        = number
  default     = 1209600 # 14 days, the SQS maximum
}

variable "max_receive_count" {
  description = "Receives before a message moves to the dead-letter queue."
  type        = number
  default     = 3
}

variable "sender_role_arns" {
  description = "Roles that may send to the queue (the bridge on the server). Empty until the identity module exists."
  type        = list(string)
  default     = []
}

variable "consumer_role_arns" {
  description = "Roles that may receive, delete and extend messages (the PC worker). Empty until the identity module exists."
  type        = list(string)
  default     = []
}
