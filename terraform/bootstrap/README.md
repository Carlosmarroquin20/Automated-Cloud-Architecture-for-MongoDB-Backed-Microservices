# Bootstrap stack

Resources that must exist before any other stack can run from CI. Applied once
per account by an administrator.

| Resource | Purpose |
|----------|---------|
| S3 bucket `<project>-tfstate-<account>-<region>` | Remote state: versioned (superseded versions kept 90 days), SSE-S3, public access blocked, ACLs disabled, TLS 1.2+ only, `prevent_destroy` |
| GitHub OIDC provider | Lets workflows exchange their OIDC token for role credentials; no access key exists |
| Role `/ci/<project>-ci-plan` | Trusted by pull requests and `main`. Reads infrastructure and state; writes only `.tflock` objects |
| Role `/ci/<project>-ci-apply` | Trusted only by jobs in the `production` environment. Manages the application stack |
| Policy `<project>-workload-boundary` | Permissions boundary every role created by the apply role must carry |

Design and rejected alternatives: ADR-0005 (state), ADR-0034 (emulator),
ADR-0035 (CI identity), ADR-0037 (apply on merge).

## Trust subjects

Both trust policies match the token's audience and subject exactly. GitHub puts
the owner and repository IDs in the subject of repositories created, renamed,
or transferred after 2026-07-15
(`repo:<owner>@<owner_id>/<repo>@<repo_id>:...`), so the subjects are built from
`github_owner_id` and `github_repository_id`, which default to this repository.
A repository re-created under the same name has new IDs and is not trusted. For
an older repository whose tokens still carry name-only subjects, set both
variables to `""`; setting only one is rejected.

The apply role trusts `environment:production`. Any workflow that names that
environment receives the subject, so the environment admits deployments from
`main` only (Settings > Environments > production > Deployment branches). The
setting lives in the repository, not in this code: set it again in any copy of
the repository before using its roles in a real account.

## Least privilege, and how it was derived

The action lists in `policies.tf` come from the provider's debug log while
planning, applying, re-planning, and destroying the application stack against
the emulator, plus actions AWS authorizes without an API call of their own
(tag-on-create, `iam:PassRole`) and update paths. Nothing is a wildcard.

The apply role cannot escalate: role creation and policy changes require the
workload boundary, the only attachable managed policy is
`AmazonSSMManagedInstanceCore`, roles can be passed to EC2 only, and both CI
roles live under `/ci/`, outside the `role/<project>-*` namespace the apply role
manages. Explicit denies protect the state bucket's settings and version history.

## Tests

`terraform test` runs offline (static credentials, overridden account) and
checks what the emulator cannot evaluate: exact trust subjects and audience, no
wildcard actions, a plan role that writes only lock objects, every escalation
path gated by the boundary, and the bucket's protections. Under IAM enforcement,
CI then applies, updates, and destroys the application stack as the apply role
and requires out-of-scope calls to be refused (ADR-0037).

## Applying to a real account

```bash
cd terraform/bootstrap
terraform init
terraform apply   # with administrator credentials, once
terraform output -raw backend_config > ../backends/aws.s3.tfbackend
```

If the account already has a GitHub OIDC provider, pass its ARN in
`existing_oidc_provider_arn`; an account holds one provider per issuer. Keep the
local `terraform.tfstate` somewhere safe; it holds no secret, and any resource can
be recovered with an import block if it is lost.

Never set `aws_emulator` for a real account: it turns on path-style addressing,
skips the account lookup, and omits the bucket policy, which the emulator cannot
evaluate.
