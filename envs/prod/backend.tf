# Partial config: bucket/key/region come from -backend-config (backend.hcl
# locally, flags in CI), since backend blocks can't read variables.
terraform {
  backend "s3" {}
}
