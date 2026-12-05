output "state_bucket" {
  description = "Name of the remote state bucket."
  value       = aws_s3_bucket.state.bucket
}

output "plan_role_arn" {
  description = "Role assumed by pull request and drift workflows."
  value       = aws_iam_role.plan.arn
}

output "apply_role_arn" {
  description = "Role assumed by jobs in the protected apply environment."
  value       = aws_iam_role.apply.arn
}

output "oidc_provider_arn" {
  description = "GitHub Actions OIDC provider trusted by both roles."
  value       = local.oidc_provider_arn
}

output "workload_boundary_arn" {
  description = "Permissions boundary every role created by the apply role must carry."
  value       = aws_iam_policy.workload_boundary.arn
}

output "backend_config" {
  description = "Backend settings for the application stack, as a .tfbackend file."
  value       = <<-EOT
    bucket       = "${aws_s3_bucket.state.bucket}"
    key          = "${var.state_key_prefix}terraform.tfstate"
    region       = "${var.aws_region}"
    encrypt      = true
    use_lockfile = true
  EOT
}
