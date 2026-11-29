terraform {
  required_version = ">= 1.10"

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
  }
}

# Tokens come from the environment, never from code or tfvars:
#   HCLOUD_TOKEN, CLOUDFLARE_API_TOKEN
# CI: read-only tokens (GitHub secrets) for plan; read-write tokens from SSM
# for apply, fetched inside the approved prod job only.
provider "hcloud" {}
provider "cloudflare" {}
