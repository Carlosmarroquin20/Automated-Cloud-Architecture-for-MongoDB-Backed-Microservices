# The S3 backend's native lockfile (use_lockfile) is generally available from
# Terraform 1.11; the bootstrap stack shares the application stack's floor so a
# single CLI version serves both.
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.67"
    }
  }
}
