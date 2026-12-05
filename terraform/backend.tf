# Remote state in S3 with native locking (ADR-0005).
#
# The backend is configured partially: bucket, key, region, and locking come
# from a .tfbackend file at init time, so the same configuration targets the
# CI emulator or a real account without edits:
#
#   terraform init -backend-config=backends/emulator.s3.tfbackend
#   terraform init -backend-config=backends/aws.s3.tfbackend
#
# The bucket and its access are created by the bootstrap stack
# (terraform/bootstrap). Validation without any backend remains available with
# `terraform init -backend=false`.
terraform {
  backend "s3" {}
}
