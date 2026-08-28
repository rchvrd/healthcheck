terraform {
  required_version = ">= 1.15.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.60.0"
    }
  }

  # Single shared state for this directory: the OIDC provider is account-wide, and both
  # environments' deploy roles are managed together via for_each, not per-environment state.
  backend "s3" {
    bucket       = "tfstate-056580203152"
    key          = "iam/terraform.tfstate"
    region       = "eu-north-1"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}
