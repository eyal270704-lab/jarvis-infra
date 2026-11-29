# Partial config: bucket/key/region come from backend.hcl (git-ignored).
# On the very first run this file is renamed away so state starts local;
# see README for the chicken-and-egg steps.
terraform {
  backend "s3" {}
}
