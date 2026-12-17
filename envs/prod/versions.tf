terraform {
  required_version = ">= 1.11" # write-only arguments

  required_providers {
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "~> 1.70"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.29"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.1"
    }
  }
}

# Tokens come from the environment, never from code or tfvars:
#   HCLOUD_TOKEN, CLOUDFLARE_API_TOKEN
# CI: read-only tokens (GitHub secrets) for plan; read-write tokens from SSM
# for apply, fetched inside the approved prod job only.
provider "hcloud" {}
provider "cloudflare" {}

# AWS: OIDC credentials in CI (ci-plan on PRs, ci-apply in prod), SSO locally.
# Nothing in this stack reads an SSM value at plan time: ci-plan is denied that.
provider "aws" {
  region  = var.aws_region
  profile = var.aws_profile

  default_tags {
    tags = local.labels
  }
}
