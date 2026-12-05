# The endpoint and credentials come from the environment (AWS_ENDPOINT_URL,
# OIDC or static keys), so the same configuration targets AWS or the emulator.
# A few settings cannot come from the environment and are switched together by
# var.aws_emulator, off for AWS:
#   - path-style S3 addressing, because the emulator has no per-bucket DNS names;
#   - no account lookup at configure time, neither directly nor through the
#     credential check that returns it. With the account known, the provider
#     reads bucket tags through S3 Control at <account>.<endpoint host>, a name
#     that resolves in AWS and nowhere locally; without it, the provider uses
#     the bucket's own tagging API. Data sources still read the account.
provider "aws" {
  region                      = var.aws_region
  s3_use_path_style           = var.aws_emulator
  skip_requesting_account_id  = var.aws_emulator
  skip_credentials_validation = var.aws_emulator

  default_tags {
    tags = {
      Project   = var.project_name
      Stack     = "bootstrap"
      ManagedBy = "terraform"
    }
  }
}
