terraform {
  required_version = ">= 1.10" # S3 native locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial config: bucket/key/region come from backend.hcl (git-ignored).
  # First run uses local state; see README "Bootstrap" for the migrate step.
  backend "s3" {}
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile

  default_tags {
    tags = {
      project    = "jarvis"
      managed-by = "terraform"
      stack      = "bootstrap"
    }
  }
}
