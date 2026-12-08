#!/usr/bin/env bash
# Requests the job's GitHub Actions OIDC token for the AWS STS audience and
# writes it, readable by the runner user only, to the given file.
#
# The token is a bearer credential for any account that trusts this
# repository, so it is masked in the log and never passed on a command line.
# The job needs the id-token: write permission; GitHub issues no token to pull
# requests from forks.
#
# Usage: scripts/github-oidc-token.sh <output-file>

set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <output-file>" >&2; exit 2; }
[ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] && [ -n "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ] \
  || { echo "FAIL: no OIDC token available: the job lacks id-token: write" >&2; exit 1; }

response="$(curl -fsS -H "Authorization: bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
  "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=sts.amazonaws.com")"
token="$(jq -r '.value // empty' <<<"${response}")"
[ -n "${token}" ] || { echo "FAIL: the token response carried no token" >&2; exit 1; }
echo "::add-mask::${token}"
umask 077
printf '%s' "${token}" >"$1"
echo "OIDC token written for audience sts.amazonaws.com"
