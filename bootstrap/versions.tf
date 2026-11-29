terraform {
  required_version = ">= 1.11" # S3 native locking (use_lockfile), write-only arguments

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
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
