# Root module: AWS network for the platform account.
# Validate-only in this repo (no AWS account wired up). In GitLab CI the
# `terraform` component authenticates with OIDC (id_tokens -> AssumeRoleWithWebIdentity),
# so no long-lived AWS keys exist anywhere.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # backend "s3" {
  #   bucket       = "nvimq-platform-tfstate"
  #   key          = "live/aws-network/terraform.tfstate"
  #   region       = "eu-central-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      ManagedBy   = "terraform"
      Repository  = "nvimq/platform-stack"
      Environment = var.environment
    }
  }
}

module "network" {
  source = "../../modules/aws-network"

  name             = "platform-${var.environment}"
  cidr_block       = var.cidr_block
  azs              = var.azs
  nat_mode         = var.environment == "prod" ? "per_az" : "single"
  eks_cluster_name = "platform-${var.environment}"
}

# Example: the VPC module was previously instantiated as module "vpc".
moved {
  from = module.vpc
  to   = module.network
}
