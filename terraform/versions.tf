# Pins the Terraform CLI and provider versions so plans are reproducible across
# environments and operators. The floor is 1.11, the first release where the S3
# backend's native lockfile is generally available.
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.67"
    }
  }
}
