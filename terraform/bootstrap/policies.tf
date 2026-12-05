# Permissions of the CI roles.
#
# The action lists were derived from the provider's own debug log
# (rpc.method) while planning, applying, re-planning, and destroying the
# application stack against the emulator, then completed with actions AWS
# authorizes without a separate API call (tag-on-create, PassRole, and the
# update paths a later change or a drift remediation takes). No action is a
# wildcard. Resources are scoped wherever the action supports resource-level
# permissions: IAM and SSM by name prefix, S3 by key. EC2 actions are bounded
# to the stack's region instead, because most of them accept no resource ARN
# that is known before the resource exists.

locals {
  # Observed during a refresh-only plan, plus the network-interface and
  # instance-profile reads that apply and destroy perform.
  ec2_read_actions = [
    "ec2:DescribeAvailabilityZones",
    "ec2:DescribeImages",
    "ec2:DescribeInstanceAttribute",
    "ec2:DescribeInstanceCreditSpecifications",
    "ec2:DescribeInstanceTypes",
    "ec2:DescribeInstances",
    "ec2:DescribeInternetGateways",
    "ec2:DescribeNetworkAcls",
    "ec2:DescribeNetworkInterfaces",
    "ec2:DescribeRouteTables",
    "ec2:DescribeSecurityGroups",
    "ec2:DescribeSubnets",
    "ec2:DescribeTags",
    "ec2:DescribeVolumes",
    "ec2:DescribeVpcAttribute",
    "ec2:DescribeVpcs",
    "ec2:GetInstanceUefiData",
  ]

  iam_read_actions = [
    "iam:GetInstanceProfile",
    "iam:GetRole",
    "iam:GetRolePolicy",
    "iam:ListAttachedRolePolicies",
    "iam:ListInstanceProfilesForRole",
    "iam:ListRolePolicies",
  ]

  ssm_read_actions = [
    "ssm:GetParameter",
    "ssm:ListTagsForResource",
  ]

  # Observed during apply and destroy, followed by the update paths.
  ec2_write_actions = [
    "ec2:AssociateRouteTable",
    "ec2:AttachInternetGateway",
    "ec2:AuthorizeSecurityGroupEgress",
    "ec2:AuthorizeSecurityGroupIngress",
    "ec2:CreateInternetGateway",
    "ec2:CreateRoute",
    "ec2:CreateRouteTable",
    "ec2:CreateSecurityGroup",
    "ec2:CreateSubnet",
    "ec2:CreateVpc",
    "ec2:DeleteInternetGateway",
    "ec2:DeleteRouteTable",
    "ec2:DeleteSecurityGroup",
    "ec2:DeleteSubnet",
    "ec2:DeleteVpc",
    "ec2:DetachInternetGateway",
    "ec2:DisassociateRouteTable",
    "ec2:ModifySubnetAttribute",
    "ec2:ModifyVpcAttribute",
    "ec2:RevokeSecurityGroupEgress",
    "ec2:RunInstances",
    "ec2:TerminateInstances",
    # Tag-on-create and tag updates are authorized as CreateTags/DeleteTags.
    "ec2:CreateTags",
    "ec2:DeleteTags",
    # Update and remediation paths: a removed rule, a replaced route, and
    # instance changes that require a stop and start.
    "ec2:DeleteRoute",
    "ec2:ModifyInstanceAttribute",
    "ec2:ModifyInstanceMetadataOptions",
    "ec2:ReplaceRoute",
    "ec2:RevokeSecurityGroupIngress",
    "ec2:StartInstances",
    "ec2:StopInstances",
  ]

  # Role changes that could grant permissions are allowed only on roles that
  # carry the workload boundary, which caps what any such role can do.
  iam_bounded_role_actions = [
    "iam:CreateRole",
    "iam:DeleteRolePolicy",
    "iam:PutRolePermissionsBoundary",
    "iam:PutRolePolicy",
  ]

  iam_role_actions = [
    "iam:DeleteRole",
    "iam:TagRole",
    "iam:UntagRole",
    "iam:UpdateAssumeRolePolicy",
  ]

  iam_instance_profile_actions = [
    "iam:AddRoleToInstanceProfile",
    "iam:CreateInstanceProfile",
    "iam:DeleteInstanceProfile",
    "iam:RemoveRoleFromInstanceProfile",
    "iam:TagInstanceProfile",
    "iam:UntagInstanceProfile",
  ]

  ssm_write_actions = [
    "ssm:AddTagsToResource",
    "ssm:DeleteParameter",
    "ssm:PutParameter",
    "ssm:RemoveTagsFromResource",
  ]
}

# Read access shared by both roles.
data "aws_iam_policy_document" "read" {
  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }

  statement {
    sid       = "StateRead"
    actions   = ["s3:GetObject"]
    resources = [local.state_objects_arn]
  }

  # Planning acquires the lock, so even the read-only role writes and removes
  # lock objects, and nothing else.
  statement {
    sid       = "StateLock"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = [local.state_lock_objects_arn]
  }

  statement {
    sid       = "Ec2Read"
    actions   = local.ec2_read_actions
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.aws_region]
    }
  }

  statement {
    sid       = "IamRead"
    actions   = local.iam_read_actions
    resources = [local.managed_role_arn, local.managed_instance_profile_arn]
  }

  # DescribeParameters accepts no resource ARN.
  statement {
    sid       = "SsmDescribe"
    actions   = ["ssm:DescribeParameters"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.aws_region]
    }
  }

  statement {
    sid       = "SsmRead"
    actions   = local.ssm_read_actions
    resources = [local.managed_parameter_arn]
  }
}

data "aws_iam_policy_document" "plan" {
  source_policy_documents = [data.aws_iam_policy_document.read.json]
}

data "aws_iam_policy_document" "apply" {
  source_policy_documents = [data.aws_iam_policy_document.read.json]

  statement {
    sid       = "StateWrite"
    actions   = ["s3:PutObject"]
    resources = [local.state_objects_arn]
  }

  statement {
    sid       = "Ec2Write"
    actions   = local.ec2_write_actions
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.aws_region]
    }
  }

  statement {
    sid       = "IamBoundedRoles"
    actions   = local.iam_bounded_role_actions
    resources = [local.managed_role_arn]

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.workload_boundary_arn]
    }
  }

  # The single managed policy the workload role uses, and only on bounded roles.
  statement {
    sid       = "IamAttachSsmCore"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = [local.managed_role_arn]

    condition {
      test     = "StringEquals"
      variable = "iam:PolicyARN"
      values   = [local.ssm_core_policy_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.workload_boundary_arn]
    }
  }

  statement {
    sid       = "IamRoles"
    actions   = local.iam_role_actions
    resources = [local.managed_role_arn]
  }

  statement {
    sid       = "IamInstanceProfiles"
    actions   = local.iam_instance_profile_actions
    resources = [local.managed_instance_profile_arn]
  }

  statement {
    sid       = "PassRoleToEc2"
    actions   = ["iam:PassRole"]
    resources = [local.managed_role_arn]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }

  statement {
    sid       = "SsmWrite"
    actions   = local.ssm_write_actions
    resources = [local.managed_parameter_arn]
  }

  # Explicit denies hold even if a broader policy is attached to the role later:
  # the state bucket's protections and history cannot be altered from CI, and a
  # managed role cannot shed its boundary.
  statement {
    sid    = "ProtectStateBucket"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:DeleteObjectVersion",
      "s3:PutBucketOwnershipControls",
      "s3:PutBucketPolicy",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketVersioning",
      "s3:PutEncryptionConfiguration",
      "s3:PutLifecycleConfiguration",
    ]
    resources = [local.state_bucket_arn, "${local.state_bucket_arn}/*"]
  }

  statement {
    sid       = "KeepWorkloadBoundary"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary"]
    resources = ["*"]
  }
}

# Permissions boundary for every role the apply role creates. Without it, the
# apply role could create a role with any inline policy and pass it to an
# instance, escalating beyond its own permissions. The boundary is the ceiling:
# Session Manager connectivity and the stack's own parameters, nothing else.
data "aws_iam_policy_document" "workload_boundary" {
  statement {
    sid = "SessionManagerCore"
    actions = [
      "ec2messages:AcknowledgeMessage",
      "ec2messages:DeleteMessage",
      "ec2messages:FailMessage",
      "ec2messages:GetEndpoint",
      "ec2messages:GetMessages",
      "ec2messages:SendReply",
      "ssm:DescribeAssociation",
      "ssm:DescribeDocument",
      "ssm:GetDeployablePatchSnapshotForInstance",
      "ssm:GetDocument",
      "ssm:GetManifest",
      "ssm:ListAssociations",
      "ssm:ListInstanceAssociations",
      "ssm:PutComplianceItems",
      "ssm:PutConfigurePackageResult",
      "ssm:PutInventory",
      "ssm:UpdateAssociationStatus",
      "ssm:UpdateInstanceAssociationStatus",
      "ssm:UpdateInstanceInformation",
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "OwnParameters"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = [local.managed_parameter_arn]
  }
}

resource "aws_iam_policy" "workload_boundary" {
  name        = local.workload_boundary_name
  description = "Ceiling for every role the Terraform apply role creates."
  policy      = data.aws_iam_policy_document.workload_boundary.json
}
