variable "bucket_name" {
  description = "Vector bucket name (unique per account and region)."
  type        = string
  default     = "jarvis-vault-vectors"
}

variable "index_name" {
  description = "Index name."
  type        = string
  default     = "vault-notes"
}

variable "dimension" {
  description = "Vector size. 1024 is the default of Titan Text Embeddings V2 (it also offers 512 and 256)."
  type        = number
  default     = 1024
}
