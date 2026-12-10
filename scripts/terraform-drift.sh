#!/usr/bin/env bash
# Proves that changes made outside Terraform are detected, reported, and
# reconciled, with the AWS API emulator enforcing IAM (ADR-0039).
#
#   1. Existing infrastructure. As an administrator: the bootstrap stack, the
#      application stack of the checked-out commit on the S3 backend (what the
#      apply job maintains), and an IAM user standing for an operator with
#      console access.
#   2. Identities. The job's OIDC token, when given, is checked against both
#      trust policies; the token is exchanged for role credentials and the
#      emulator starts enforcing IAM.
#   3. Baseline. As the plan role, the read-only identity a scheduled job on
#      main assumes, the stack must plan with no changes: a detector that
#      reports drift on an untouched stack is noise.
#   4. Drift. As the operator, outside Terraform: SSH is opened to the internet
#      on the application security group, and the instance role's inline policy
#      is widened to every S3 action.
#   5. Detection. As the plan role, the plan must exit 2, report exactly those
#      two resources as changed outside Terraform with exactly the changed
#      attributes, and plan an in-place update of each and nothing else. The
#      plan role must not be able to revert the drift itself.
#   6. Reconciliation. The reviewed plan is applied as the apply role, the AWS
#      CLI must show the rule and the statement gone, and a new plan must be
#      clean.
#
# Only addresses and attribute names enter the report; values appear only in
# Terraform's own rendering of the plan, which masks sensitive ones.
#
# Usage: scripts/terraform-drift.sh
#
# Environment:
#   OIDC_TOKEN_FILE  GitHub OIDC token exchanged for role credentials. Without
#                    it a placeholder is used and the trust check is skipped.
#   OIDC_EXPECT      Trust decisions the token must produce, for example
#                    "plan=admit apply=refuse". Required with OIDC_TOKEN_FILE.
#   DRIFT_REPORT     File the Markdown report is appended to (default: the
#                    job summary when running in GitHub Actions, else none).
#
# Requires the emulator environment from scripts/aws-emulator.sh, terraform,
# the AWS CLI, and jq. Run from the repository root.

set -euo pipefail

REPO="$(pwd)"
BACKEND_CONFIG="${REPO}/terraform/backends/emulator.s3.tfbackend"
PROJECT="mongodb-microservice"
INSTANCE_ROLE="${PROJECT}-dev-instance"
SECURITY_GROUP="${PROJECT}-dev-app"
EXPECTED_DRIFT='{
  "module.security.aws_iam_role_policy.parameters": ["policy"],
  "module.security.aws_security_group.app": ["ingress"]
}'
REPORT="${DRIFT_REPORT:-${GITHUB_STEP_SUMMARY:-}}"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# shellcheck source=scripts/lib/emulated-aws.sh
source "${REPO}/scripts/lib/emulated-aws.sh"

# The application stack with the ambient (administrator) credentials, and with
# a stored identity's.
app() {
  env TF_DATA_DIR="${WORK}/app-data" terraform -chdir="${REPO}/terraform" "$@"
}
app_as() {
  local identity=$1
  shift
  as_role "${identity}" env TF_DATA_DIR="${WORK}/app-data" terraform -chdir="${REPO}/terraform" "$@"
}

# Runs a plan and prints its detailed exit code: 0 clean, 2 changes.
plan_exit_code() {
  local identity=$1 out=$2 code
  shift 2
  set +e
  app_as "${identity}" plan -detailed-exitcode -input=false -no-color "$@" >"${out}" 2>&1
  code=$?
  set -e
  [ "${code}" -ne 1 ] || { cat "${out}" >&2; fail "terraform plan failed as the ${identity} role"; }
  echo "${code}"
}

echo "== Existing infrastructure (administrator)"
bootstrap_identities "${REPO}"
logged "${WORK}/app-init.log" app init -input=false -no-color -backend-config="${BACKEND_CONFIG}"
logged "${WORK}/app-apply.log" app apply -auto-approve -input=false -no-color \
  || fail "the application stack does not apply"
echo "  application: $(grep -m1 '^Apply complete' "${WORK}/app-apply.log")"

# The operator is an emulator-only stand-in for a person with console access;
# it exists in no Terraform stack.
aws iam create-user --user-name drift-operator >/dev/null
aws iam put-user-policy --user-name drift-operator --policy-name console-administrator \
  --policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":"*","Resource":"*"}]}'
aws iam create-access-key --user-name drift-operator --output json \
  | jq -r '.AccessKey | "AWS_ACCESS_KEY_ID=\(.AccessKeyId)", "AWS_SECRET_ACCESS_KEY=\(.SecretAccessKey)"' \
    >"${WORK}/operator.env"
echo "  operator: drift-operator"

echo "== Identities"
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
for role in plan apply; do
  project_role_policy "${role}"
  assume_ci_role "${role}" "${TOKEN_FILE}" "terraform-drift-${role}-${GITHUB_RUN_ID:-local}"
done
scripts/aws-emulator.sh enforce-iam
if aws sts get-caller-identity >/dev/null 2>&1; then
  fail "the administrator credentials still work after enforcement"
fi
echo "  ok  administrator credentials refused"

echo "== Baseline (plan role)"
expect "plan of the untouched stack (detailed exit code)" \
  "$(plan_exit_code plan "${WORK}/baseline.log")" "0"

echo "== Drift (operator, outside Terraform)"
group_id="$(as_role operator aws ec2 describe-security-groups \
  --filters "Name=group-name,Values=${SECURITY_GROUP}" \
  --query 'SecurityGroups[0].GroupId' --output text | tr -d '\r')"
ssh_rule='IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=0.0.0.0/0}]'
as_role operator aws ec2 authorize-security-group-ingress --group-id "${group_id}" \
  --ip-permissions "${ssh_rule}" >/dev/null
echo "  opened tcp/22 to 0.0.0.0/0 on ${SECURITY_GROUP}"
policy_name="$(as_role operator aws iam list-role-policies --role-name "${INSTANCE_ROLE}" \
  --query 'PolicyNames[0]' --output text | tr -d '\r')"
as_role operator aws iam get-role-policy --role-name "${INSTANCE_ROLE}" --policy-name "${policy_name}" \
  --query PolicyDocument --output json \
  | jq '.Statement += [{"Sid": "OutOfBand", "Effect": "Allow", "Action": "s3:*", "Resource": "*"}]' \
    >"${WORK}/widened-policy.json"
as_role operator aws iam put-role-policy --role-name "${INSTANCE_ROLE}" --policy-name "${policy_name}" \
  --policy-document "file://${WORK}/widened-policy.json"
echo "  widened ${policy_name} on ${INSTANCE_ROLE} to s3:*"

echo "== Detection (plan role)"
expect "plan after the out-of-band changes (detailed exit code)" \
  "$(plan_exit_code plan "${WORK}/drift.log" -out="${WORK}/drift.tfplan")" "2"
app_as plan show -json "${WORK}/drift.tfplan" >"${WORK}/drift.json"

# Drift is what a plan must change back. resource_drift alone also lists
# refresh differences that change nothing (tags read back as {} instead of
# null, computed block attributes, a role's read-only view of an inline policy
# managed by its own resource), which would turn every run into an alert. The
# report therefore keeps the drifted resources that have a planned change, with
# their top-level attributes whose refreshed value differs from the recorded
# one; values never leave this file.
jq -S '
  [.resource_changes[] | select(.change.actions != ["no-op"])
    | {key: .address, value: .change.actions}] | from_entries' \
  "${WORK}/drift.json" >"${WORK}/planned.json"
jq -S --slurpfile planned "${WORK}/planned.json" '
  [.resource_drift[]?
    | .address as $address
    | select($planned[0] | has($address))
    | .change as $c
    | {key: .address,
       value: [($c.before // {}) + ($c.after // {}) | keys[]
               | select($c.before[.] != $c.after[.])] | unique}]
  | from_entries' "${WORK}/drift.json" >"${WORK}/drifted.json"
expect "resources changed outside Terraform, with their attributes" \
  "$(jq -c . "${WORK}/drifted.json")" "$(jq -cS . <<<"${EXPECTED_DRIFT}")"
expect "planned changes" "$(jq -c . "${WORK}/planned.json")" \
  "$(jq -cS 'map_values(["update"])' <<<"${EXPECTED_DRIFT}")"
expect_denied "plan: revert the drift itself" plan \
  aws ec2 revoke-security-group-ingress --group-id "${group_id}" --ip-permissions "${ssh_rule}"

if [ -n "${REPORT}" ]; then
  {
    echo "## Infrastructure drift (emulated AWS)"
    echo
    echo "Changed outside Terraform and detected by the plan role:"
    echo
    echo "| Resource | Drifted attributes | Planned action |"
    echo "|----------|--------------------|----------------|"
    jq -r --slurpfile planned "${WORK}/planned.json" '
      to_entries[]
      | "| `\(.key)` | \(.value | join(", ")) | \($planned[0][.key] // ["none"] | join(", ")) |"' \
      "${WORK}/drifted.json"
    echo
    echo "<details><summary>Plan</summary>"
    echo
    echo '```'
    app_as plan show -no-color "${WORK}/drift.tfplan"
    echo '```'
    echo
    echo "</details>"
    echo
  } >>"${REPORT}"
fi

echo "== Reconciliation (apply role)"
logged "${WORK}/reconcile.log" app_as apply apply -input=false -no-color "${WORK}/drift.tfplan" \
  || fail "the apply role cannot apply the reviewed plan"
echo "  $(grep -m1 '^Apply complete' "${WORK}/reconcile.log")"
expect "security group ingress ports" \
  "$(as_role plan aws ec2 describe-security-groups --group-ids "${group_id}" \
    --query 'SecurityGroups[0].IpPermissions[].FromPort' --output text | tr -d '\r')" "8080"
expect "out-of-band statements left in ${policy_name}" \
  "$(as_role plan aws iam get-role-policy --role-name "${INSTANCE_ROLE}" --policy-name "${policy_name}" \
    --query PolicyDocument --output json | jq '[.Statement[] | select(.Sid == "OutOfBand")] | length')" "0"
expect "plan after reconciliation (detailed exit code)" \
  "$(plan_exit_code plan "${WORK}/after.log")" "0"
echo "Drift detection and reconciliation verified."
