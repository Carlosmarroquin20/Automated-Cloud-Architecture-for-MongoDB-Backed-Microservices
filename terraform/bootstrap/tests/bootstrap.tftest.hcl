# Offline tests of the bootstrap stack.
#
# Every run is a plan with static credentials and no API call: the account
# identity is overridden and every policy document is computed locally by the
# provider. These tests cover what the emulator cannot: it evaluates the action
# of a request but ignores the Resource and Condition elements of identity
# policies, and it accepts any web identity token without checking the trust
# policy's subject and audience.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "offline"
  secret_key                  = "offline"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "111122223333"
  }
}

run "trust_policies_pin_exact_subjects" {
  command = plan

  assert {
    condition = toset(flatten([jsondecode(data.aws_iam_policy_document.plan_trust.json).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"]])) == toset([
      "repo:Carlosmarroquin20@60626200/Automated-Cloud-Architecture-for-MongoDB-Backed-Microservices@1327175297:pull_request",
      "repo:Carlosmarroquin20@60626200/Automated-Cloud-Architecture-for-MongoDB-Backed-Microservices@1327175297:ref:refs/heads/main",
    ])
    error_message = "The plan role must trust pull requests and main of this repository only."
  }

  assert {
    condition = toset(flatten([jsondecode(data.aws_iam_policy_document.apply_trust.json).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"]])) == toset([
      "repo:Carlosmarroquin20@60626200/Automated-Cloud-Architecture-for-MongoDB-Backed-Microservices@1327175297:environment:production",
    ])
    error_message = "The apply role must trust the protected environment only."
  }

  assert {
    condition = alltrue([
      for doc in [data.aws_iam_policy_document.plan_trust.json, data.aws_iam_policy_document.apply_trust.json] :
      keys(jsondecode(doc).Statement[0].Condition) == ["StringEquals"]
      && jsondecode(doc).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com"
      && jsondecode(doc).Statement[0].Action == "sts:AssumeRoleWithWebIdentity"
      && jsondecode(doc).Statement[0].Principal.Federated == "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    ])
    error_message = "Trust must use exact matching, the STS audience, and the GitHub provider only."
  }
}

run "role_policies_use_no_wildcard_actions" {
  command = plan

  assert {
    condition = alltrue(flatten([
      for doc in [
        data.aws_iam_policy_document.plan.json,
        data.aws_iam_policy_document.apply.json,
        data.aws_iam_policy_document.workload_boundary.json,
        ] : [
        for s in jsondecode(doc).Statement : [
          for a in flatten([s.Action]) : !strcontains(a, "*")
        ]
      ]
    ]))
    error_message = "Role and boundary policies must name every action explicitly."
  }
}

run "plan_role_only_writes_lock_objects" {
  command = plan

  assert {
    condition = alltrue(flatten([
      for s in jsondecode(data.aws_iam_policy_document.plan.json).Statement : [
        for a in flatten([s.Action]) :
        can(regex("^[a-z0-9]+:(Describe|Get|List)", a))
        || (contains(["s3:PutObject", "s3:DeleteObject"], a) && alltrue([for r in flatten([s.Resource]) : endswith(r, ".tflock")]))
      ]
    ]))
    error_message = "The plan role may read, and may write nothing but state lock objects."
  }

  assert {
    condition     = !strcontains(data.aws_iam_policy_document.plan.json, "\"Deny\"") && length(jsondecode(data.aws_iam_policy_document.plan.json).Statement) == 7
    error_message = "The plan role must hold exactly the shared read statements."
  }
}

run "apply_role_cannot_escalate" {
  command = plan

  # Every action that can grant permissions to a role requires the boundary.
  assert {
    condition = alltrue([
      for s in jsondecode(data.aws_iam_policy_document.apply.json).Statement :
      try(s.Condition.StringEquals["iam:PermissionsBoundary"], "") == "arn:aws:iam::111122223333:policy/mongodb-microservice-workload-boundary"
      if length(setintersection(toset(flatten([s.Action])), toset([
        "iam:AttachRolePolicy", "iam:CreateRole", "iam:PutRolePermissionsBoundary", "iam:PutRolePolicy",
      ]))) > 0
    ])
    error_message = "Role creation and policy changes must require the workload boundary."
  }

  # The guard above holds vacuously if the actions are missing, and the stack
  # could then not be applied at all.
  assert {
    condition = alltrue([
      for action in ["iam:AttachRolePolicy", "iam:CreateRole", "iam:PutRolePolicy"] :
      anytrue([for s in jsondecode(data.aws_iam_policy_document.apply.json).Statement : s.Effect == "Allow" && contains(flatten([s.Action]), action)])
    ])
    error_message = "The apply role must be able to create the workload role and its policies."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(data.aws_iam_policy_document.apply.json).Statement :
      try(s.Condition.StringEquals["iam:PolicyARN"], "") == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
      if contains(flatten([s.Action]), "iam:AttachRolePolicy")
    ])
    error_message = "The apply role may attach only the Session Manager managed policy."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(data.aws_iam_policy_document.apply.json).Statement :
      try(s.Condition.StringEquals["iam:PassedToService"], "") == "ec2.amazonaws.com"
      if contains(flatten([s.Action]), "iam:PassRole")
    ])
    error_message = "Roles may be passed to EC2 only."
  }

  # The CI roles live under /ci/, outside the namespace the apply role manages.
  assert {
    condition = alltrue(flatten([
      for s in jsondecode(data.aws_iam_policy_document.apply.json).Statement : [
        for r in flatten([s.Resource]) : !strcontains(r, ":role/ci/")
      ] if s.Effect == "Allow"
    ])) && aws_iam_role.apply.path == "/ci/" && aws_iam_role.plan.path == "/ci/"
    error_message = "The apply role must not be able to manage the CI roles."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(data.aws_iam_policy_document.apply.json).Statement :
      s.Effect == "Deny" && contains(flatten([s.Action]), "s3:DeleteBucket") && contains(flatten([s.Action]), "s3:DeleteObjectVersion")
    ])
    error_message = "The apply role must be denied deleting the state bucket and its history."
  }
}

run "state_bucket_is_protected" {
  command = plan

  assert {
    condition     = aws_s3_bucket.state.bucket == "mongodb-microservice-tfstate-111122223333-us-east-1"
    error_message = "The bucket name must derive from the project, account, and region."
  }

  assert {
    condition     = aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled"
    error_message = "State versioning must be enabled."
  }

  assert {
    condition = alltrue([
      for r in aws_s3_bucket_server_side_encryption_configuration.state.rule :
      r.apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"
    ])
    error_message = "State objects must be encrypted at rest."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.state.block_public_acls,
      aws_s3_bucket_public_access_block.state.block_public_policy,
      aws_s3_bucket_public_access_block.state.ignore_public_acls,
      aws_s3_bucket_public_access_block.state.restrict_public_buckets,
    ])
    error_message = "Every public access block must be on."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(data.aws_iam_policy_document.state_bucket.json).Statement :
      s.Effect == "Deny" && try(s.Condition.Bool["aws:SecureTransport"], "") == "false"
    ])
    error_message = "The bucket policy must refuse requests without TLS."
  }

  assert {
    condition     = length(aws_s3_bucket_policy.state) == 1
    error_message = "The bucket policy must be applied to a real account."
  }
}

run "emulator_mode_changes_only_the_bucket_policy" {
  command = plan

  variables {
    aws_emulator = true
  }

  assert {
    condition     = length(aws_s3_bucket_policy.state) == 0
    error_message = "The emulator cannot evaluate policy conditions, so the policy is omitted there."
  }
}

run "name_only_subjects_without_ids" {
  command = plan

  variables {
    github_owner_id      = ""
    github_repository_id = ""
  }

  assert {
    condition = toset(flatten([jsondecode(data.aws_iam_policy_document.apply_trust.json).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"]])) == toset([
      "repo:Carlosmarroquin20/Automated-Cloud-Architecture-for-MongoDB-Backed-Microservices:environment:production",
    ])
    error_message = "Without IDs the subject must take the name-only form older repositories receive."
  }
}

run "rejects_a_half_specified_identity" {
  command = plan

  variables {
    github_owner_id = ""
  }

  expect_failures = [var.github_repository_id]
}

run "rejects_wildcard_repository" {
  command = plan

  variables {
    github_repository = "Carlosmarroquin20/*"
  }

  expect_failures = [var.github_repository]
}

run "reuses_an_existing_oidc_provider" {
  command = plan

  variables {
    existing_oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.github) == 0
    error_message = "An existing provider must be reused, not duplicated."
  }
}
