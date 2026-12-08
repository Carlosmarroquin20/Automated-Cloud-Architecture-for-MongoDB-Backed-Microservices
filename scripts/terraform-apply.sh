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
#   2. Enforcement. Each CI role's policy is replaced by its emulator projection
#      (below), the token is exchanged for credentials of both roles, and the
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
# Emulator projection. Moto evaluates a statement's Resource against the ARN its
# handler supplies: S3 buckets and objects, and IAM calls on an existing role,
# carry theirs, while every other call is evaluated against "*", which a
# resource-scoped Allow never matches. It also names some S3 calls after the API
# operation instead of the IAM action that authorizes it (ListObjectsV2 and
# HeadBucket for s3:ListBucket, HeadObject for s3:GetObject). The projection
# keeps every action and every Deny, keeps S3 statements with their resources
# and adds those operation names, and widens the Resource of the other Allow
# statements to "*". The emulator then proves the action set and the S3 key
# scoping; the remaining resource scoping and the conditions are proven by
# terraform test.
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

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Runs a command with its output in a log, printing the log only on failure.
logged() {
  local log=$1
  shift
  "$@" >"${log}" 2>&1 || { cat "${log}" >&2; return 1; }
}

aws_text() {
  aws "$@" --output text | tr -d '\r'
}

expect() {
  local description=$1 actual=$2 expected=$3
  [ "${actual}" = "${expected}" ] || fail "${description}: expected '${expected}', got '${actual}'"
  echo "  ok  ${description}: ${actual}"
}

# Runs a command with a role's credentials in place of the ambient ones.
as_role() {
  local role=$1
  shift
  local creds=()
  mapfile -t creds <"${WORK}/${role}.env"
  env "${creds[@]}" "$@"
}

# The call must be refused by authorization, not fail for any other reason.
expect_denied() {
  local description=$1 role=$2 out
  shift 2
  if out="$(as_role "${role}" "$@" 2>&1)"; then
    fail "${description}: the ${role} role was allowed"
  fi
  grep -Eq 'AccessDenied|Access Denied|not authorized' <<<"${out}" \
    || fail "${description}: refused for another reason: ${out}"
  echo "  ok  ${description}: refused"
}

if [ -n "${BASE_REF}" ]; then
  base_sha="$(git rev-parse --verify --quiet "${BASE_REF}^{commit}")" \
    || fail "base ref ${BASE_REF} is not a commit in this clone"
  mkdir "${WORK}/base"
  git archive "${base_sha}" terraform | tar -x -C "${WORK}/base"
fi

echo "== Identities (administrator)"
# The second apply converges what the emulator drops on create (bucket tags
# sent inside CreateBucket); a real account converges on the first.
BOOTSTRAP="${WORK}/bootstrap"
mkdir "${BOOTSTRAP}"
cp terraform/bootstrap/*.tf terraform/bootstrap/.terraform.lock.hcl "${BOOTSTRAP}/"
logged "${WORK}/bootstrap-init.log" terraform -chdir="${BOOTSTRAP}" init -input=false -no-color
for _ in 1 2; do
  logged "${WORK}/bootstrap-apply.log" terraform -chdir="${BOOTSTRAP}" apply -auto-approve -input=false \
    -no-color -var aws_emulator=true || fail "the bootstrap stack does not apply"
done
output() {
  terraform -chdir="${BOOTSTRAP}" output -raw "$1"
}
declare -A ROLE_ARN=([apply]="$(output apply_role_arn)" [plan]="$(output plan_role_arn)")
PROVIDER_ARN="$(output oidc_provider_arn)"
BOUNDARY_ARN="$(output workload_boundary_arn)"
BUCKET="$(output state_bucket)"
echo "  bootstrap applied: state bucket ${BUCKET}"

TOKEN_FILE="${OIDC_TOKEN_FILE:-}"
if [ -n "${TOKEN_FILE}" ]; then
  [ -n "${OIDC_EXPECT:-}" ] || fail "OIDC_EXPECT is required with OIDC_TOKEN_FILE"
  token="$(tr -d '\r\n' <"${TOKEN_FILE}")"
  [ "$(tr -cd '.' <<<"${token}" | wc -c)" -eq 2 ] || fail "the OIDC token is not a JWT"
  payload="$(cut -d. -f2 <<<"${token}" | tr '_-' '/+')"
  while [ $((${#payload} % 4)) -ne 0 ]; do payload="${payload}="; done
  claims="$(base64 -d <<<"${payload}")"
  jq -r '"  token: iss \(.iss)\n         aud \(.aud)\n         sub \(.sub)"' <<<"${claims}"
  jq -e '.exp > now' <<<"${claims}" >/dev/null || fail "the OIDC token has expired"
  [ "${PROVIDER_ARN##*:oidc-provider/}" = "$(jq -r '.iss | ltrimstr("https://")' <<<"${claims}")" ] \
    || fail "the token issuer is not the provider the roles trust"

  # A trust statement admits the token when it allows web identity federation
  # from the provider and every StringEquals value it pins on the issuer's
  # claims contains the token's value. Audience and subject must both be
  # pinned. Any other condition operator, or a key on anything but the issuer's
  # claims, is refused rather than approximated, so a future StringLike or
  # request-context condition cannot pass unexamined.
  for pair in ${OIDC_EXPECT}; do
    role="${pair%%=*}"
    expected="${pair#*=}"
    [ -n "${ROLE_ARN[${role}]:-}" ] || fail "OIDC_EXPECT names an unknown role: ${role}"
    decision="$(aws iam get-role --role-name "${ROLE_ARN[${role}]##*/}" \
      --query Role.AssumeRolePolicyDocument --output json \
      | jq -r --argjson claims "${claims}" --arg provider "${PROVIDER_ARN}" '
        def as_list: if type == "array" then . else [.] end;
        ($provider | sub("^.*:oidc-provider/"; "")) as $host
        | [ .Statement[]
            | select(.Effect == "Allow"
                and ((.Action | as_list) | index("sts:AssumeRoleWithWebIdentity"))
                and ((.Principal.Federated | as_list) | index($provider)))
            | (.Condition // {}) as $condition
            | if ($condition | keys - ["StringEquals"]) != []
              then error("unsupported condition operator: \($condition | keys - ["StringEquals"])")
              else . end
            | ($condition.StringEquals // {}) as $pinned
            | ($pinned | keys | map(select(startswith("\($host):") | not))) as $foreign
            | if $foreign != []
              then error("unsupported condition key: \($foreign)")
              else . end
            | ($pinned | has("\($host):aud") and has("\($host):sub"))
              and all($pinned | to_entries[];
                ($claims[.key | ltrimstr("\($host):")] // null) as $value
                | $value != null and ((.value | as_list) | index($value)) != null)
          ] | if any then "admit" else "refuse" end')"
    expect "trust of the ${role} role for this token" "${decision}" "${expected}"
  done
else
  [ -z "${OIDC_EXPECT:-}" ] || fail "OIDC_EXPECT needs OIDC_TOKEN_FILE"
  TOKEN_FILE="${WORK}/placeholder-token"
  echo "local-placeholder-token" >"${TOKEN_FILE}"
  echo "  no OIDC token: placeholder used, trust check skipped"
fi

echo "== Enforcement"
for role in apply plan; do
  name="${ROLE_ARN[${role}]##*/}"
  aws iam get-role-policy --role-name "${name}" --policy-name "terraform-${role}" \
    --query PolicyDocument --output json >"${WORK}/${role}-policy.json"
  jq '
    def as_list: if type == "array" then . else [.] end;
    {"s3:ListBucket": ["s3:ListObjectsV2", "s3:ListObjects", "s3:HeadBucket"],
     "s3:GetObject": ["s3:HeadObject"]} as $operations
    | .Statement |= map(
        (.Action | as_list) as $actions
        | if all($actions[]; startswith("s3:"))
          then .Action = ($actions + [$actions[] | $operations[.] // [] | .[]] | unique)
          elif .Effect == "Allow" then .Resource = "*"
          else . end)' "${WORK}/${role}-policy.json" >"${WORK}/${role}-projected.json"
  aws iam put-role-policy --role-name "${name}" --policy-name "terraform-${role}" \
    --policy-document "file://${WORK}/${role}-projected.json"
  jq -r --arg role "${role}" --slurpfile original "${WORK}/${role}-policy.json" '
    [range(0; .Statement | length) as $i
      | select(.Statement[$i].Resource == "*" and $original[0].Statement[$i].Resource != "*")
      | .Statement[$i].Sid] as $widened
    | "  \($role): \(.Statement | length) statements projected, Resource widened in \($widened | join(", "))"' \
    "${WORK}/${role}-projected.json"

  creds="$(aws sts assume-role-with-web-identity --role-arn "${ROLE_ARN[${role}]}" \
    --role-session-name "terraform-${role}-${GITHUB_RUN_ID:-local}" \
    --web-identity-token "file://${TOKEN_FILE}" --output json)"
  jq -r '.Credentials | "AWS_ACCESS_KEY_ID=\(.AccessKeyId)", "AWS_SECRET_ACCESS_KEY=\(.SecretAccessKey)",
    "AWS_SESSION_TOKEN=\(.SessionToken)"' <<<"${creds}" >"${WORK}/${role}.env"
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
