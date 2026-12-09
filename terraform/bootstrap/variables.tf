variable "aws_region" {
  description = "Region of the state bucket and of every resource the CI roles may manage."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]$", var.aws_region))
    error_message = "aws_region must be a valid region identifier, for example us-east-1."
  }
}

variable "project_name" {
  description = "Project identifier. Names the bucket, the roles, and the resources the roles may manage."
  type        = string
  default     = "mongodb-microservice"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.project_name))
    error_message = "project_name must be 3-31 lowercase letters, digits, or hyphens, starting with a letter."
  }
}

variable "github_repository" {
  description = "Repository, as owner/name, whose workflows may assume the CI roles."
  type        = string
  default     = "Carlosmarroquin20/Automated-Cloud-Architecture-for-MongoDB-Backed-Microservices"

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must be owner/name without wildcards."
  }
}

# Repositories created, renamed, or transferred after 2026-07-15 receive OIDC
# subjects that carry the owner's and the repository's immutable IDs
# (repo:owner@123/name@456:...); a name-only subject never matches them. The
# IDs also keep a trust policy from following a name to a different repository
# after a rename or a transfer. Empty IDs produce the name-only form older
# repositories still receive.
variable "github_owner_id" {
  description = "Immutable ID of the repository owner, as GitHub puts it in OIDC subjects. Empty for the name-only form."
  type        = string
  default     = "60626200"
}

variable "github_repository_id" {
  description = "Immutable ID of the repository, as GitHub puts it in OIDC subjects. Empty for the name-only form."
  type        = string
  default     = "1327175297"

  validation {
    condition = (
      (var.github_repository_id == "" && var.github_owner_id == "")
      || (can(regex("^[0-9]+$", var.github_repository_id)) && can(regex("^[0-9]+$", var.github_owner_id)))
    )
    error_message = "github_owner_id and github_repository_id must both be numeric IDs, or both be empty."
  }
}

variable "apply_environment" {
  description = "GitHub environment whose jobs may assume the apply role."
  type        = string
  default     = "production"

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]+$", var.apply_environment))
    error_message = "apply_environment must be a plain environment name without wildcards."
  }
}

variable "state_key_prefix" {
  description = "Key prefix, inside the state bucket, of the stack the CI roles manage."
  type        = string
  default     = "app/"

  validation {
    condition     = can(regex("^[a-z0-9-]+/$", var.state_key_prefix))
    error_message = "state_key_prefix must be a single path segment ending in a slash, for example app/."
  }
}

variable "noncurrent_state_retention_days" {
  description = "Days a superseded state version is kept before it expires."
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_state_retention_days >= 30
    error_message = "Keep superseded state versions for at least 30 days."
  }
}

variable "existing_oidc_provider_arn" {
  description = "ARN of an existing GitHub OIDC provider. Empty creates one; an account holds a single provider per issuer."
  type        = string
  default     = ""
}

variable "aws_emulator" {
  description = "Target the local AWS API emulator. Never set for a real account."
  type        = bool
  default     = false
}
