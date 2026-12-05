#!/usr/bin/env bash
# Proves the remote state backend end to end against the AWS API emulator.
#
#   1. The bootstrap stack creates the state bucket, the GitHub OIDC provider,
#      the CI roles, and the workload boundary; each is read back with the AWS
#      CLI and the stack re-plans with no changes.
#   2. The application stack initializes the S3 backend, applies, and leaves a
#      versioned, encrypted state object.
#   3. A real Terraform process holds the lock (an apply waiting for approval);
#      a concurrent plan must be refused, and the lock must disappear once the
#      holder exits.
#
# Requires the emulator environment from scripts/aws-emulator.sh, terraform,
# and the AWS CLI. Run from the repository root.

set -euo pipefail

APP=terraform
BUCKET="mongodb-microservice-tfstate-123456789012-us-east-1"
STATE_KEY="app/terraform.tfstate"
LOCK_KEY="${STATE_KEY}.tflock"
WORK="$(mktemp -d)"
trap 'exec 3>&- 2>/dev/null || true; rm -rf "${WORK}"' EXIT

# Nothing in the checkout is touched: the bootstrap stack runs from a copy, so a
# real local bootstrap state can never be refreshed against the emulator, and
# the application stack keeps its backend settings in a throwaway data
# directory instead of terraform/.terraform.
BOOTSTRAP="${WORK}/bootstrap"
mkdir -p "${BOOTSTRAP}"
cp terraform/bootstrap/*.tf terraform/bootstrap/.terraform.lock.hcl "${BOOTSTRAP}/"

app() {
  TF_DATA_DIR="${WORK}/app-data" terraform -chdir="${APP}" "$@"
}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

expect() {
  local description=$1 actual=$2 expected=$3
  [ "${actual}" = "${expected}" ] || fail "${description}: expected '${expected}', got '${actual}'"
  echo "  ok  ${description}: ${actual}"
}

aws_text() {
  aws "$@" --output text | tr -d '\r'
}

echo "== Bootstrap stack"
terraform -chdir="${BOOTSTRAP}" init -input=false -no-color >/dev/null
terraform -chdir="${BOOTSTRAP}" apply -auto-approve -input=false -no-color \
  -var aws_emulator=true >"${WORK}/bootstrap-apply.log" \
  || { cat "${WORK}/bootstrap-apply.log"; fail "bootstrap apply failed"; }
tail -n 1 "${WORK}/bootstrap-apply.log" | sed 's/^/  /'

expect "bucket versioning" \
  "$(aws_text s3api get-bucket-versioning --bucket "${BUCKET}" --query Status)" "Enabled"
expect "default encryption" \
  "$(aws_text s3api get-bucket-encryption --bucket "${BUCKET}" \
    --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm')" "AES256"
expect "public access blocks on" \
  "$(aws_text s3api get-public-access-block --bucket "${BUCKET}" \
    --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,BlockPublicPolicy,IgnorePublicAcls,RestrictPublicBuckets]')" \
  "True	True	True	True"
expect "object ownership" \
  "$(aws_text s3api get-bucket-ownership-controls --bucket "${BUCKET}" \
    --query 'OwnershipControls.Rules[0].ObjectOwnership')" "BucketOwnerEnforced"
expect "noncurrent state expiry (days)" \
  "$(aws_text s3api get-bucket-lifecycle-configuration --bucket "${BUCKET}" \
    --query 'Rules[0].NoncurrentVersionExpiration.NoncurrentDays')" "90"
# The emulator ignores policy conditions, which would turn the TLS-only denies
# into a blanket deny; the bootstrap stack omits the policy there, and the
# offline tests verify its content.
if aws s3api get-bucket-policy --bucket "${BUCKET}" >/dev/null 2>&1; then
  fail "a bucket policy was applied to the emulator, which would evaluate its denies unconditionally"
fi
echo "  ok  TLS-only bucket policy omitted on the emulator (verified by terraform test)"

expect "GitHub OIDC provider audience" \
  "$(aws_text iam get-open-id-connect-provider \
    --open-id-connect-provider-arn arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com \
    --query 'ClientIDList[0]')" "sts.amazonaws.com"
for role in plan apply; do
  expect "${role} role path" \
    "$(aws_text iam get-role --role-name "mongodb-microservice-ci-${role}" --query Role.Path)" "/ci/"
done
expect "workload boundary" \
  "$(aws_text iam get-policy \
    --policy-arn arn:aws:iam::123456789012:policy/mongodb-microservice-workload-boundary \
    --query Policy.PolicyName)" "mongodb-microservice-workload-boundary"

bootstrap_plan() {
  set +e
  terraform -chdir="${BOOTSTRAP}" plan -detailed-exitcode -input=false -no-color \
    -var aws_emulator=true -out=reconcile.tfplan >"${WORK}/bootstrap-plan.log" 2>&1
  code=$?
  set -e
}

# Lists each pending change as <address>:<changed attributes>.
pending_changes() {
  terraform -chdir="${BOOTSTRAP}" show -json reconcile.tfplan | jq -r '
    .resource_changes[]
    | select(.change.actions != ["no-op"])
    | .change.before as $b | .change.after as $a
    | "\(.address):\([$a | keys[] | select($a[.] != $b[.])] | join(","))"'
}

bootstrap_plan
if [ "${code}" -eq 2 ]; then
  # Known emulator gap: the provider sends tags inside CreateBucket
  # (CreateBucketConfiguration.Tags) and Moto ignores them, so the first
  # re-plan wants to add the bucket's tags. Exactly that diff is reconciled;
  # any other one fails.
  changes="$(pending_changes)"
  [ "${changes}" = "aws_s3_bucket.state:tags_all" ] \
    || { cat "${WORK}/bootstrap-plan.log"; fail "bootstrap does not converge: ${changes}"; }
  echo "  ..  emulator gap: bucket tags sent with CreateBucket were dropped; reconciling"
  terraform -chdir="${BOOTSTRAP}" apply -input=false -no-color reconcile.tfplan >/dev/null
  bootstrap_plan
fi
rm -f "${BOOTSTRAP}/reconcile.tfplan"
[ "${code}" -eq 0 ] || { cat "${WORK}/bootstrap-plan.log"; fail "bootstrap does not converge (plan exit ${code})"; }
echo "  ok  bootstrap re-plans with no changes"

echo "== Application stack on the S3 backend"
app init -input=false -no-color -reconfigure \
  -backend-config=backends/emulator.s3.tfbackend >/dev/null
app apply -auto-approve -input=false -no-color >"${WORK}/app-apply.log" \
  || { cat "${WORK}/app-apply.log"; fail "application apply failed"; }
grep '^Apply complete' "${WORK}/app-apply.log" | sed 's/^/  /'

expect "state object encryption" \
  "$(aws_text s3api head-object --bucket "${BUCKET}" --key "${STATE_KEY}" --query ServerSideEncryption)" "AES256"
version="$(aws_text s3api head-object --bucket "${BUCKET}" --key "${STATE_KEY}" --query VersionId)"
[ -n "${version}" ] && [ "${version}" != "None" ] && [ "${version}" != "null" ] \
  || fail "state object has no version identifier"
echo "  ok  state object is versioned (${version})"

echo "== State locking"
# An apply that is waiting for approval holds the lock for as long as it waits.
mkfifo "${WORK}/answer"
app apply -replace=aws_ssm_parameter.mongodb_uri -input=true -no-color \
  <"${WORK}/answer" >"${WORK}/holder.log" 2>&1 &
holder=$!
exec 3>"${WORK}/answer"

held=""
for _ in $(seq 1 60); do
  if aws s3api head-object --bucket "${BUCKET}" --key "${LOCK_KEY}" >/dev/null 2>&1; then
    held=yes
    break
  fi
  sleep 1
done
[ -n "${held}" ] || { cat "${WORK}/holder.log"; fail "the holder never acquired the lock"; }
aws s3 cp "s3://${BUCKET}/${LOCK_KEY}" - | tr -d '\r' | grep -q '"Operation":"OperationTypeApply"' \
  || fail "lock object does not describe the holding apply"
echo "  ok  lock object written by the waiting apply"

set +e
app plan -lock-timeout=0s -input=false -no-color >"${WORK}/contender.log" 2>&1
code=$?
set -e
[ "${code}" -ne 0 ] || fail "a concurrent plan ran while the lock was held"
grep -q 'Error acquiring the state lock' "${WORK}/contender.log" \
  || { cat "${WORK}/contender.log"; fail "the concurrent plan failed for another reason"; }
echo "  ok  concurrent plan refused: $(grep -m1 -o 'StatusCode: [0-9]*' "${WORK}/contender.log" || echo 'lock held')"

echo no >&3
exec 3>&-
set +e
wait "${holder}"
set -e
grep -q 'Apply cancelled' "${WORK}/holder.log" || { cat "${WORK}/holder.log"; fail "the holder did not cancel"; }
if aws s3api head-object --bucket "${BUCKET}" --key "${LOCK_KEY}" >/dev/null 2>&1; then
  fail "the lock outlived its holder"
fi
echo "  ok  lock released when the holder exited"

set +e
app plan -detailed-exitcode -input=false -no-color >"${WORK}/app-plan.log" 2>&1
code=$?
set -e
[ "${code}" -eq 0 ] || { cat "${WORK}/app-plan.log"; fail "application stack does not converge (plan exit ${code})"; }
echo "  ok  application stack re-plans with no changes"
echo "Remote state verified."
