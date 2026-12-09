# GitHub Actions federation (ADR-0035).
#
# Workflows exchange their short-lived OIDC token for role credentials, so no
# long-lived access key exists anywhere. Two roles split the blast radius: the
# plan role reads infrastructure and may only write lock objects, and the apply
# role, which changes infrastructure, is reachable only from jobs bound to a
# protected GitHub environment. Every subject is matched exactly; a wildcard in
# the subject would admit any branch, tag, or fork workflow of the repository.

resource "aws_iam_openid_connect_provider" "github" {
  count = var.existing_oidc_provider_arn == "" ? 1 : 0

  url            = "https://${local.github_oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  # The repository segment of the subject, in the form GitHub issues for this
  # repository (see github_repository_id).
  github_subject_repository = (
    var.github_repository_id == ""
    ? var.github_repository
    : format("%s@%s/%s@%s",
      split("/", var.github_repository)[0], var.github_owner_id,
      split("/", var.github_repository)[1], var.github_repository_id,
    )
  )

  plan_subjects = [
    "repo:${local.github_subject_repository}:pull_request",
    "repo:${local.github_subject_repository}:ref:refs/heads/main",
  ]
  apply_subjects = [
    "repo:${local.github_subject_repository}:environment:${var.apply_environment}",
  ]
}

data "aws_iam_policy_document" "plan_trust" {
  statement {
    sid     = "GitHubPlanWorkflows"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = local.plan_subjects
    }
  }
}

data "aws_iam_policy_document" "apply_trust" {
  statement {
    sid     = "GitHubApplyEnvironment"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = local.apply_subjects
    }
  }
}

# The /ci/ path keeps both roles outside the role/<project>-* namespace the
# apply role manages, so it can neither edit nor delete itself or its sibling.
resource "aws_iam_role" "plan" {
  name                 = "${var.project_name}-ci-plan"
  path                 = "/ci/"
  description          = "Terraform plan from GitHub Actions: read-only, writes lock objects only."
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = 3600

  depends_on = [aws_iam_openid_connect_provider.github]
}

resource "aws_iam_role_policy" "plan" {
  name   = "terraform-plan"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan.json
}

resource "aws_iam_role" "apply" {
  name                 = "${var.project_name}-ci-apply"
  path                 = "/ci/"
  description          = "Terraform apply from the protected GitHub environment."
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  max_session_duration = 3600

  depends_on = [aws_iam_openid_connect_provider.github]
}

resource "aws_iam_role_policy" "apply" {
  name   = "terraform-apply"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply.json
}
