# Partial config, as in envs/prod: bucket, key and region come from backend.hcl.
# Same bucket, its own key. This state holds names and addresses of resources, no
# secret values and nothing about students, so it may live in Frankfurt.
terraform {
  backend "s3" {}
}
