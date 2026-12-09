# Infrastructure as Code (Terraform)

Modular Terraform that provisions a free-tier AWS footprint for the containerized
microservice: an isolated network, a least-privilege security posture, and a
single application host.

## Design

- **Cost ceiling zero.** Only free-tier eligible resources are used — a VPC and
  its networking primitives (no charge), a `t3.micro` instance, and a 20 GiB gp3
  root volume. No NAT gateway, load balancer, or managed database is created.
- **Least privilege.** The instance role grants only SSM Session Manager access
  and read access to the service's own parameters. Inbound SSH is closed by
  default; management uses Session Manager.
- **Secret handling.** The MongoDB connection string is stored as an encrypted
  SSM SecureString parameter and injected at boot, never committed.
- **Reproducibility.** Provider and CLI versions are pinned and the dependency
  lock file is tracked.

## Modules

| Module | Responsibility |
|--------|----------------|
| `network` | VPC, public subnet, internet gateway, route table |
| `security` | Application security group and least-privilege IAM role |
| `compute` | EC2 instance, IMDSv2 enforcement, and boot provisioning |

## Usage

```bash
cd terraform
terraform fmt -check -recursive

# Validation and offline tests need no credentials and no backend.
terraform init -backend=false
terraform validate
terraform test

# Against a real account, after the bootstrap stack has run there.
cp backends/aws.s3.tfbackend.example backends/aws.s3.tfbackend   # fill in the account
terraform init -backend-config=backends/aws.s3.tfbackend
export TF_VAR_mongodb_uri="mongodb+srv://<user>:<password>@<cluster-host>/..."
terraform plan
terraform apply
```

Terraform 1.11 or later is required (native S3 state locking). Applying requires
AWS credentials with permission to manage the listed resources; in CI they come
from the apply role through OIDC (ADR-0035). Remove the footprint with
`terraform destroy`.

## State backend

State lives in S3 with native locking (ADR-0005): the backend block is partial,
and a `.tfbackend` file under `backends/` selects the bucket. Two are provided:

| File | Target |
|------|--------|
| `backends/emulator.s3.tfbackend` | The AWS API emulator used in CI (ADR-0034) |
| `backends/aws.s3.tfbackend.example` | A real account; copy and fill in, the copy is git-ignored |

The bucket, the GitHub OIDC provider, the plan and apply roles, and the
permissions boundary the instance role carries are created by the
[bootstrap stack](bootstrap/README.md).

## Proving it without an account

`scripts/aws-emulator.sh up` starts Moto over TLS and prints the environment;
`scripts/verify-remote-state.sh` then applies the bootstrap and application
stacks, checks the bucket's protections with the AWS CLI, and makes a second
Terraform process contend for a lock held by a first one. CI runs both in the
`Terraform remote state (emulated S3)` job; locally:

```bash
make state-verify                              # Linux shell with Docker
AWS_EMULATOR_RUNTIME=process make state-verify # pip install "moto[server]" instead
```

The script works on a copy of the bootstrap stack and a throwaway data
directory, so it never touches a real local state.

## Checks and plans on pull requests

The `Infrastructure` workflow runs on every change to this directory or to the
scripts it uses (ADR-0036):

| Job | What it does |
|-----|--------------|
| Terraform static checks | `fmt`, `validate` and the offline tests for both stacks, TFLint (`.tflint.hcl`: every core rule plus the AWS ruleset), and Trivy as a blocking gate on HIGH and CRITICAL findings |
| Terraform remote state (emulated S3) | The remote state and locking proof above |
| Terraform plan | Applies the pull request's base commit to the emulator, then plans the merge commit on top of it, so the plan shows only what merging would change |
| Plan comment | One comment on the pull request, edited on every run: check results, changes per stack with destroys and replacements first, and the full plan |
| Terraform apply rehearsal (emulated AWS) | The apply below against the pull request's base commit, with the pull request's own OIDC token, which the plan role must admit and the apply role refuse |
| Platform on kind (Terraform) | Creates a kind cluster and deploys the platform with the [kind roots](kind/README.md), smoke tests it, and destroys it (ADR-0038) |

On a push to `main`, the `Terraform apply (apply role, emulated AWS)` job runs in
the `production` environment, one at a time (ADR-0037). `scripts/terraform-apply.sh`
applies the bootstrap stack, checks the job's real OIDC token against both trust
policies, switches the emulator to enforce IAM, requires calls outside each
role's permissions to be refused, then applies the previous `main` and the
merged commit as the apply role, requires a re-plan with no changes, reads the
security properties back with the AWS CLI, and destroys the stack as the same
role.

## Drift detection

The `Drift` workflow runs daily, on demand, and on pull requests that touch the
infrastructure code (ADR-0039). `scripts/terraform-drift.sh` stands up the
stack, then an operator identity opens SSH to the internet on the application
security group and widens the instance role's inline policy, both outside
Terraform. The plan role, which is what the job's token is trusted for, must
first plan the untouched stack clean, then report exactly those two resources
and attributes, plan an update of each and nothing else, and be refused when it
tries to revert the drift. The reviewed plan is applied as the apply role and a
new plan must be clean. The report goes to the job summary: addresses,
attribute names, and Terraform's rendering of the plan, which masks sensitive
values. The same workflow runs the kind platform's drift checks
([kind roots](kind/README.md)).

Accepted Trivy findings carry an inline `#trivy:ignore:<rule>` comment next to
the resource with the reason; every other HIGH or CRITICAL finding fails the
check. Locally:

```bash
make infra-lint                         # tflint and trivy on PATH
make infra-plan                         # plan against origin/main on the emulator
make infra-plan PLAN_BASE=<commit>      # against another base
make infra-apply                        # apply origin/main, then HEAD, as the apply role
make infra-drift                        # drift outside Terraform, detected and reconciled
make platform                           # build the images, deploy on kind, smoke test, destroy
make infra-local                        # every job above, in the order CI runs them
```

These targets run the same scripts as the workflow and need a Linux shell with
Docker, Terraform 1.11 or later, the AWS CLI, `jq`, `kubectl`, TFLint, and
Trivy. Without a token, `infra-apply` and `infra-drift` skip the trust check,
which only a GitHub-issued token can exercise.
