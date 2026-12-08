variable "region" {
  description = "Region the calls are made from."
  type        = string

  validation {
    condition     = var.region == "eu-central-1"
    error_message = "The destination regions in this module are those of the EU profiles called from eu-central-1."
  }
}

variable "account_id" {
  description = "AWS account id (inference profile and prompt router ARNs carry it)."
  type        = string
}

variable "role_names" {
  description = "Existing IAM roles that may invoke the models, keyed by a static label."
  type        = map(string)
}
