# CI identities on the AWS API emulator, shared by scripts/terraform-apply.sh
# (ADR-0037) and scripts/terraform-drift.sh (ADR-0039). Sourced, not executed.
# The caller sets WORK to a private working directory and exports the emulator
# environment printed by scripts/aws-emulator.sh.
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

expect() {
  local description=$1 actual=$2 expected=$3
  [ "${actual}" = "${expected}" ] || fail "${description}: expected '${expected}', got '${actual}'"
  echo "  ok  ${description}: ${actual}"
}

# Runs a command with an identity's credentials in place of the ambient ones.
# Identities are the CI roles (apply, plan) and any IAM user a caller stores
# the same way.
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

# Applies the bootstrap stack as an administrator, as it is applied in a real
# account (ADR-0005), and sets ROLE_ARN, PROVIDER_ARN, BOUNDARY_ARN, and BUCKET.
# The second apply converges what the emulator drops on create (bucket tags
# sent inside CreateBucket); a real account converges on the first.
bootstrap_identities() {
  local repo=$1 dir="${WORK}/bootstrap"
  mkdir "${dir}"
  cp "${repo}"/terraform/bootstrap/*.tf "${repo}/terraform/bootstrap/.terraform.lock.hcl" "${dir}/"
  logged "${WORK}/bootstrap-init.log" terraform -chdir="${dir}" init -input=false -no-color
  for _ in 1 2; do
    logged "${WORK}/bootstrap-apply.log" terraform -chdir="${dir}" apply -auto-approve -input=false \
      -no-color -var aws_emulator=true || fail "the bootstrap stack does not apply"
  done
  declare -gA ROLE_ARN=(
    [apply]="$(terraform -chdir="${dir}" output -raw apply_role_arn)"
    [plan]="$(terraform -chdir="${dir}" output -raw plan_role_arn)"
  )
  PROVIDER_ARN="$(terraform -chdir="${dir}" output -raw oidc_provider_arn)"
  BOUNDARY_ARN="$(terraform -chdir="${dir}" output -raw workload_boundary_arn)"
  BUCKET="$(terraform -chdir="${dir}" output -raw state_bucket)"
  echo "  bootstrap applied: state bucket ${BUCKET}"
}

# check_token_trust TOKEN_FILE "role=admit|refuse ...". The emulator issues
# credentials for any token (ADR-0034), so the token's claims are checked here
# against each role's trust policy the way AWS checks them.
check_token_trust() {
  local token_file=$1 expectations=$2 token payload claims pair role expected decision
  token="$(tr -d '\r\n' <"${token_file}")"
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
  for pair in ${expectations}; do
    role="${pair%%=*}"
    expected="${pair#*=}"
    [ -n "${ROLE_ARN[${role}]:-}" ] || fail "the trust expectations name an unknown role: ${role}"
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
}

# Replaces a CI role's policy with its emulator projection (see above).
project_role_policy() {
  local role=$1 name="${ROLE_ARN[${role}]##*/}"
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
}

# Exchanges the token for a CI role's credentials, stored for as_role.
assume_ci_role() {
  local role=$1 token_file=$2 session=$3 creds
  creds="$(aws sts assume-role-with-web-identity --role-arn "${ROLE_ARN[${role}]}" \
    --role-session-name "${session}" --web-identity-token "file://${token_file}" --output json)"
  jq -r '.Credentials | "AWS_ACCESS_KEY_ID=\(.AccessKeyId)", "AWS_SECRET_ACCESS_KEY=\(.SecretAccessKey)",
    "AWS_SESSION_TOKEN=\(.SessionToken)"' <<<"${creds}" >"${WORK}/${role}.env"
}
