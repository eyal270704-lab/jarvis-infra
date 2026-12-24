terraform {
  required_version = ">= 1.11"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.29"
    }
  }
}

# Google: the owner's own login (gcloud auth application-default login). There is
# no key file and CI has no Google credential at all: this stack is applied by hand.
provider "google" {
  project = var.project_id
  region  = var.region

  # The billing budget API wants a project to count its calls against.
  user_project_override = true
  billing_project       = var.project_id

  default_labels = local.labels
}

# Used only with custom_domain. The token comes from CLOUDFLARE_API_TOKEN.
provider "cloudflare" {}
