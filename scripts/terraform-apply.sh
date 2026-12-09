#!/usr/bin/env bash
# Applies the application stack as the CI apply role, with the AWS API emulator
# enforcing IAM, and proves the result (ADR-0037).
#
#   1. Identities. The bootstrap stack is applied as an administrator, as it is
#      in a real account (ADR-0005). When a GitHub OIDC token is given, its
#      claims are checked against each CI role's trust policy the way AWS
#      checks them: the emulator issues credentials for any token (ADR-0034),
#      so this check is the only place the issuer, audience, and subject are
#      enforced.
#   2. Enforcement. Each CI role's policy is replaced by its emulator projection,
#      the token is exchanged for credentials of both roles, and the
#      emulator starts authenticating and authorizing every request. The
#      administrator credentials stop working, and calls outside a role's
#      permissions must be refused.
#   3. Apply. As the apply role: the base commit's application stack is applied
#      on the S3 backend when it used one, then the checked-out commit on top,
#      which takes the update paths a merge takes. The stack must re-plan with
#      no changes, and the security properties are read back with the AWS CLI.
#   4. Teardown. The apply role destroys the stack: removing a resource from the
#      code needs the same permissions.
#
# The emulator projection of the role policies, the trust check, and the
# helpers below live in scripts/lib/emulated-aws.sh, shared with the drift
# check (ADR-0039).
#
# Usage: scripts/terraform-apply.sh [base-ref]
#
# Environment:
#   OIDC_TOKEN_FILE  GitHub OIDC token exchanged for role credentials. Without
#                    it a placeholder is used and the trust check is skipped.
#   OIDC_EXPECT      Trust decisions the token must produce, for example
#                    "apply=admit plan=refuse". Required with OIDC_TOKEN_FILE.
#
# Requires the emulator environment from scripts/aws-emulator.sh, terraform,
# the AWS CLI, git, and jq. Run from the repository root.

set -euo pipefail

BASE_REF="${1:-}"
REPO="$(pwd)"
BACKEND_CONFIG="${REPO}/terraform/backends/emulator.s3.tfbackend"
PROJECT="mongodb-microservice"
INSTANCE_ROLE="${PROJECT}-dev-instance"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# shellcheck source=scripts/lib/emulated-aws.sh
source "${REPO}/scripts/lib/emulated-aws.sh"

if [ -n "${BASE_REF}" ]; then
  base_sha="$(git rev-parse --verify --quiet "${BASE_REF}^{commit}")" \
    || fail "base ref ${BASE_REF} is not a commit in this clone"
  mkdir "${WORK}/base"
  git archive "${base_sha}" terraform | tar -x -C "${WORK}/base"
fi

echo "== Identities (administrator)"
bootstrap_identities "${REPO}"

TOKEN_FILE="${OIDC_TOKEN_FILE:-}"
if [ -n "${TOKEN_FILE}" ]; then
  [ -n "${OIDC_EXPECT:-}" ] || fail "OIDC_EXPECT is required with OIDC_TOKEN_FILE"
  check_token_trust "${TOKEN_FILE}" "${OIDC_EXPECT}"
else
  [ -z "${OIDC_EXPECT:-}" ] || fail "OIDC_EXPECT needs OIDC_TOKEN_FILE"
  TOKEN_FILE="${WORK}/placeholder-token"
  echo "local-placeholder-token" >"${TOKEN_FILE}"
  echo "  no OIDC token: placeholder used, trust check skipped"
fi

echo "== Enforcement"
for role in apply plan; do
  project_role_policy "${role}"
  assume_ci_role "${role}" "${TOKEN_FILE}" "terraform-${role}-${GITHUB_RUN_ID:-local}"
done
scripts/aws-emulator.sh enforce-iam

if aws sts get-caller-identity >/dev/null 2>&1; then
  fail "the administrator credentials still work after enforcement"
fi
echo "  ok  administrator credentials refused"
expect "apply role identity" \
  "$(as_role apply aws sts get-caller-identity --query Arn --output text | tr -d '\r')" \
  "arn:aws:sts::123456789012:assumed-role/${ROLE_ARN[apply]##*/}/terraform-apply-${GITHUB_RUN_ID:-local}"

printf 'probe\n' >"${WORK}/probe"
expect_denied "apply: create an IAM user" apply aws iam create-user --user-name ci-probe
expect_denied "apply: remove the workload boundary" apply \
  aws iam delete-role-permissions-boundary --role-name "${INSTANCE_ROLE}"
expect_denied "apply: suspend state versioning" apply \
  aws s3api put-bucket-versioning --bucket "${BUCKET}" --versioning-configuration Status=Suspended
expect_denied "apply: delete the state bucket" apply aws s3api delete-bucket --bucket "${BUCKET}"
expect_denied "apply: write state outside its prefix" apply \
  aws s3api put-object --bucket "${BUCKET}" --key bootstrap/terraform.tfstate --body "${WORK}/probe"
expect_denied "apply: peer the VPC with another" apply \
  aws ec2 create-vpc-peering-connection --vpc-id vpc-00000000 --peer-vpc-id vpc-11111111
expect_denied "plan: create a VPC" plan aws ec2 create-vpc --cidr-block 10.99.0.0/16
expect_denied "plan: overwrite the state" plan \
  aws s3api put-object --bucket "${BUCKET}" --key app/terraform.tfstate --body "${WORK}/probe"
as_role plan aws s3api put-object --bucket "${BUCKET}" --key app/probe.tflock --body "${WORK}/probe" >/dev/null \
  || fail "the plan role cannot write a lock object"
as_role plan aws s3api delete-object --bucket "${BUCKET}" --key app/probe.tflock >/dev/null \
  || fail "the plan role cannot remove a lock object"
echo "  ok  plan: write and remove a lock object: allowed"

echo "== Application stack as the apply role"
# Only an uncommented backend block counts; earlier revisions carried the S3
# block commented out above a local backend.
if [ -n "${BASE_REF}" ] && [ -f "${WORK}/base/terraform/backend.tf" ] \
  && grep -Eq '^[[:space:]]*backend[[:space:]]+"s3"' "${WORK}/base/terraform/backend.tf"; then
  base_app() {
    as_role apply env TF_DATA_DIR="${WORK}/base-data" terraform -chdir="${WORK}/base/terraform" "$@"
  }
  logged "${WORK}/base-init.log" base_app init -input=false -no-color -backend-config="${BACKEND_CONFIG}"
  logged "${WORK}/base-apply.log" base_app apply -auto-approve -input=false -no-color \
    || fail "the apply role cannot apply the base commit ${base_sha:0:7}"
  [ ! -e "${WORK}/base/terraform/terraform.tfstate" ] \
    || fail "the base application stack wrote local state instead of using the S3 backend"
  echo "  base ${base_sha:0:7}: $(grep -m1 '^Apply complete' "${WORK}/base-apply.log")"
else
  echo "  no base on the S3 backend: applying from empty state"
fi

app() {
  as_role apply env TF_DATA_DIR="${WORK}/head-data" terraform -chdir="${REPO}/terraform" "$@"
}
logged "${WORK}/head-init.log" app init -input=false -no-color -reconfigure -backend-config="${BACKEND_CONFIG}"
logged "${WORK}/head-apply.log" app apply -auto-approve -input=false -no-color \
  || fail "the apply role cannot apply $(git rev-parse --short HEAD)"
echo "  head $(git rev-parse --short HEAD): $(grep -m1 '^Apply complete' "${WORK}/head-apply.log")"

set +e
app plan -detailed-exitcode -input=false -no-color >"${WORK}/replan.log" 2>&1
code=$?
set -e
[ "${code}" -eq 0 ] || { cat "${WORK}/replan.log" >&2; fail "the stack does not re-plan cleanly (exit ${code})"; }
echo "  ok  re-plan: no changes"

echo "== Read back with the AWS CLI (apply role)"
instance="$(app output -raw instance_id)"
vpc="$(app output -raw vpc_id)"
as_aws() {
  as_role apply aws "$@" --output text | tr -d '\r'
}
expect "instance metadata requires IMDSv2" \
  "$(as_aws ec2 describe-instances --instance-ids "${instance}" \
    --query 'Reservations[0].Instances[0].MetadataOptions.HttpTokens')" "required"
expect "instance volumes, encrypted volumes" \
  "$(as_aws ec2 describe-volumes --filters "Name=attachment.instance-id,Values=${instance}" \
    --query '[length(Volumes), length(Volumes[?Encrypted])]')" "1	1"
expect "security group ingress ports" \
  "$(as_aws ec2 describe-security-groups --filters "Name=vpc-id,Values=${vpc}" \
    "Name=group-name,Values=${PROJECT}-dev-app" --query 'SecurityGroups[0].IpPermissions[].FromPort')" "8080"
expect "instance role boundary" \
  "$(as_aws iam get-role --role-name "${INSTANCE_ROLE}" \
    --query Role.PermissionsBoundary.PermissionsBoundaryArn)" "${BOUNDARY_ARN}"
expect "connection string parameter type" \
  "$(as_aws ssm get-parameter --name "/${PROJECT}/dev/mongodb-uri" --query Parameter.Type)" "SecureString"

echo "== Teardown as the apply role"
logged "${WORK}/destroy.log" app destroy -auto-approve -input=false -no-color \
  || fail "the apply role cannot destroy the stack"
echo "  $(grep -m1 '^Destroy complete' "${WORK}/destroy.log")"
expect "VPCs left" \
  "$(as_aws ec2 describe-vpcs --filters "Name=vpc-id,Values=${vpc}" --query 'length(Vpcs)')" "0"
expect "running instances left" \
  "$(as_aws ec2 describe-instances --instance-ids "${instance}" \
    --query 'Reservations[].Instances[?State.Name!=`terminated`] | [] | length(@)')" "0"
expect "resources left in state" "$(app state list | wc -l | tr -d ' ')" "0"
echo "Apply as the CI apply role verified."
