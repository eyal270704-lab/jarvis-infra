variable "region" {
  description = "AWS region of the runtime, the gateway and the models' calling side."
  type        = string

  validation {
    condition     = var.region == "eu-central-1"
    error_message = "The model destination regions in this module are those of the EU profiles called from eu-central-1."
  }
}

variable "account_id" {
  description = "AWS account id (ARNs and the package bucket name carry it)."
  type        = string
}

variable "vector_bucket_name" {
  description = "The semantic-search vector bucket (module aws_s3_vectors). The index ARN is built from the names, so the policy is known at plan time and the Bedrock scope check can read it."
  type        = string
}

variable "vector_index_name" {
  description = "The semantic-search index. The runtime may query it, nothing more."
  type        = string
}

variable "runtime_name" {
  description = "AgentCore Runtime name. Letters, digits and underscores only (the API refuses hyphens)."
  type        = string
  default     = "jarvis_researcher"
}

variable "gateway_name" {
  description = "AgentCore Gateway name."
  type        = string
  default     = "jarvis-vault"
}

variable "agent_package_key" {
  description = "Key of the agent's code zip in the package bucket (direct code deployment). Empty until the app has built and uploaded one: the runtime is then not created, everything else is. Repo variable AGENT_PACKAGE_KEY in CI (TF_VAR_agent_package_key)."
  type        = string
  default     = ""
}

variable "agent_package_version_id" {
  description = "S3 version id of that zip (the bucket is versioned). Empty = the latest version at create time."
  type        = string
  default     = ""
}

variable "agent_entry_point" {
  description = "The agent's entry file inside the zip."
  type        = list(string)
  default     = ["main.py"]
}

variable "agent_python_runtime" {
  description = "Python runtime of the zip."
  type        = string
  default     = "PYTHON_3_13"
}

variable "idle_session_timeout_seconds" {
  description = "A session with no request for this long is ended. The default is 900 s; memory is billed until the session ends, so keep it short (docs: minimum 60)."
  type        = number
  default     = 60

  validation {
    condition     = var.idle_session_timeout_seconds >= 60 && var.idle_session_timeout_seconds <= 120
    error_message = "Keep the idle timeout between 60 and 120 s: the AWS default (900 s) bills memory for 15 idle minutes."
  }
}

variable "max_lifetime_seconds" {
  description = "A session never lives longer than this. The default is 8 hours (docs: minimum 60)."
  type        = number
  default     = 600

  validation {
    condition     = var.max_lifetime_seconds >= 60 && var.max_lifetime_seconds <= 900
    error_message = "Keep the max lifetime between 60 and 900 s: the AWS default is 8 hours."
  }
}

variable "model_id" {
  description = "Bedrock inference profile the agent calls (EU geo profile; Nova Lite is not in-region in Frankfurt). Handed to the agent as MODEL_ID. The role policy is written for this model only: changing it means changing the policy."
  type        = string
  default     = "eu.amazon.nova-lite-v1:0"
}
