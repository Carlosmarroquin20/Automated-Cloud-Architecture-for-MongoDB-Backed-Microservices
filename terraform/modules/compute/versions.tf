# Minimum versions only: the calling root pins exact releases, and a module
# that pins them would conflict with any root upgrading within the major line.
terraform {
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }
}
