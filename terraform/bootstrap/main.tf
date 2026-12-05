# Bootstrap stack: the resources that must exist before any other stack can run
# in CI. It is applied once per account by an administrator and keeps a local
# state, because the bucket that would hold it does not exist until it runs
# (ADR-0005). That state holds no secret: every resource here is recoverable
# with an import block.

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  # Account and region in the name keep it globally unique without a random
  # suffix, so the backend configuration can be written down in advance.
  state_bucket_name = "${var.project_name}-tfstate-${local.account_id}-${var.aws_region}"

  # ARNs are built from names rather than read from resource attributes, so
  # every policy document is fully known at plan time and reviewable in the PR.
  state_bucket_arn       = "arn:${local.partition}:s3:::${local.state_bucket_name}"
  state_objects_arn      = "${local.state_bucket_arn}/${var.state_key_prefix}*"
  state_lock_objects_arn = "${local.state_bucket_arn}/${var.state_key_prefix}*.tflock"

  managed_role_arn             = "arn:${local.partition}:iam::${local.account_id}:role/${var.project_name}-*"
  managed_instance_profile_arn = "arn:${local.partition}:iam::${local.account_id}:instance-profile/${var.project_name}-*"
  managed_parameter_arn        = "arn:${local.partition}:ssm:${var.aws_region}:${local.account_id}:parameter/${var.project_name}/*"
  workload_boundary_name       = "${var.project_name}-workload-boundary"
  workload_boundary_arn        = "arn:${local.partition}:iam::${local.account_id}:policy/${local.workload_boundary_name}"
  ssm_core_policy_arn          = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"

  # The provider ARN is derived from the issuer host, as IAM derives it, so the
  # trust policies are known at plan time; the roles depend on the provider
  # explicitly to keep the creation order.
  github_oidc_host = "token.actions.githubusercontent.com"
  oidc_provider_arn = (
    var.existing_oidc_provider_arn != ""
    ? var.existing_oidc_provider_arn
    : "arn:${local.partition}:iam::${local.account_id}:oidc-provider/${local.github_oidc_host}"
  )
}
