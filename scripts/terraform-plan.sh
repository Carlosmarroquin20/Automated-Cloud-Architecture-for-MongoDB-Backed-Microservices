#!/usr/bin/env bash
# Plans a change to both Terraform stacks against the AWS API emulator.
#
# A plan against an empty account lists every resource as a create, which says
# nothing about the change under review. The base commit is therefore applied
# to the emulator first and the checked-out tree is planned on top of the
# resulting state, so the plan shows what merging would change.
#
#   1. Bootstrap stack: the base version is applied (local state), the head
#      version is planned against it, and the head plan is then applied so the
#      state bucket matches the configuration under review.
#   2. Application stack: the base version is applied on the S3 backend, and the
#      head version is planned against the same state object.
#
# A stack absent from the base, or an application stack that did not yet use
# the S3 backend, is planned from an empty state; the output records which.
#
# Usage: scripts/terraform-plan.sh <output-dir> [base-ref]
#
# Writes <stack>.json (each change's address and actions), <stack>.txt (the
# human-readable plan, sensitive values redacted), and meta.json to the output
# directory. Requires the emulator environment from scripts/aws-emulator.sh,
# terraform, git, and jq. Run from the repository root.

set -euo pipefail

[ $# -ge 1 ] || { echo "usage: $0 <output-dir> [base-ref]" >&2; exit 2; }
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
BASE_REF="${2:-}"
REPO="$(pwd)"
BACKEND_CONFIG="${REPO}/terraform/backends/emulator.s3.tfbackend"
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

base_has() {
  [ -n "${BASE_REF}" ] && git cat-file -e "${BASE_REF}:$1" 2>/dev/null
}

# Plans a stack into <name>.tfplan with a runner function and extra plan
# arguments, accepting "no changes" (0) and "changes present" (2).
plan_stack() {
  local name=$1 runner=$2
  shift 2
  local code=0
  "${runner}" plan -input=false -no-color -detailed-exitcode -out="${WORK}/${name}.tfplan" "$@" \
    >"${WORK}/${name}-plan.log" 2>&1 || code=$?
  [ "${code}" -eq 0 ] || [ "${code}" -eq 2 ] \
    || { cat "${WORK}/${name}-plan.log" >&2; fail "${name} plan failed (exit ${code})"; }
  # The JSON plan carries sensitive values in clear text (only the text form
  # redacts them), so only each change's address and actions leave the run.
  "${runner}" show -json "${WORK}/${name}.tfplan" \
    | jq '{resource_changes: [.resource_changes[]? | {address, change: {actions: .change.actions}}]}' \
      >"${OUT}/${name}.json"
  "${runner}" show -no-color "${WORK}/${name}.tfplan" >"${OUT}/${name}.txt"
}

base_sha=""
if [ -n "${BASE_REF}" ]; then
  base_sha="$(git rev-parse --verify --quiet "${BASE_REF}^{commit}")" \
    || fail "base ref ${BASE_REF} is not a commit in this clone"
  mkdir "${WORK}/base"
  git archive "${base_sha}" terraform | tar -x -C "${WORK}/base"
fi

echo "== Bootstrap stack"
# One directory holds the local state while the base and then the head
# configuration are placed in it.
STACK="${WORK}/bootstrap"
mkdir "${STACK}"
bootstrap() {
  terraform -chdir="${STACK}" "$@"
}
bootstrap_seeded=false
if base_has terraform/bootstrap/main.tf; then
  cp "${WORK}/base/terraform/bootstrap/"*.tf "${WORK}/base/terraform/bootstrap/.terraform.lock.hcl" "${STACK}/"
  logged "${WORK}/seed-init.log" bootstrap init -input=false -no-color
  # The second apply converges what the emulator drops on create (bucket tags
  # sent inside CreateBucket); a real account converges on the first.
  for _ in 1 2; do
    logged "${WORK}/seed-apply.log" bootstrap apply -auto-approve -input=false -no-color -var aws_emulator=true \
      || fail "the base bootstrap stack does not apply"
  done
  bootstrap_seeded=true
  rm -f "${STACK}/"*.tf "${STACK}/.terraform.lock.hcl"
  echo "  base ${base_sha:0:7} applied"
fi
cp "${REPO}/terraform/bootstrap/"*.tf "${REPO}/terraform/bootstrap/.terraform.lock.hcl" "${STACK}/"
logged "${WORK}/head-init.log" bootstrap init -input=false -no-color
plan_stack bootstrap bootstrap -var aws_emulator=true
logged "${WORK}/head-apply.log" bootstrap apply -input=false -no-color "${WORK}/bootstrap.tfplan" \
  || fail "the bootstrap plan does not apply"
echo "  planned and applied"

echo "== Application stack"
application_seeded=false
# Only an uncommented backend block counts; earlier revisions carried the S3
# block commented out above a local backend.
if base_has terraform/backend.tf \
  && grep -Eq '^[[:space:]]*backend[[:space:]]+"s3"' "${WORK}/base/terraform/backend.tf"; then
  base_app() {
    TF_DATA_DIR="${WORK}/base-data" terraform -chdir="${WORK}/base/terraform" "$@"
  }
  logged "${WORK}/base-app-init.log" base_app init -input=false -no-color -backend-config="${BACKEND_CONFIG}"
  logged "${WORK}/base-app-apply.log" base_app apply -auto-approve -input=false -no-color \
    || fail "the base application stack does not apply"
  # A local state file means the base never reached the shared state object,
  # and the head plan would silently start from empty.
  [ ! -e "${WORK}/base/terraform/terraform.tfstate" ] \
    || fail "the base application stack wrote local state instead of using the S3 backend"
  application_seeded=true
  echo "  base ${base_sha:0:7} applied"
fi
head_app() {
  TF_DATA_DIR="${WORK}/head-data" terraform -chdir="${REPO}/terraform" "$@"
}
logged "${WORK}/head-app-init.log" head_app init -input=false -no-color -reconfigure \
  -backend-config="${BACKEND_CONFIG}"
plan_stack application head_app
echo "  planned"

jq -n \
  --arg head "$(git rev-parse HEAD)" \
  --arg base "${base_sha}" \
  --argjson bootstrap "${bootstrap_seeded}" \
  --argjson application "${application_seeded}" \
  '{head: $head, base: $base, seeded: {bootstrap: $bootstrap, application: $application}}' \
  >"${OUT}/meta.json"
echo "Plans written to ${OUT}"
