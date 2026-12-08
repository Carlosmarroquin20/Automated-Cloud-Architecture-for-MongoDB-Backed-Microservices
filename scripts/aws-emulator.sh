#!/usr/bin/env bash
# Local AWS API emulator (Moto in server mode) served over TLS.
#
# Terraform's AWS provider and S3 backend talk to it exactly as they would to
# AWS: only the endpoint, the CA bundle, and throwaway credentials come from
# the environment, so no Terraform configuration carries emulator settings.
#
# The emulator serves HTTPS only, as AWS does, so state, which holds every
# managed attribute including secrets, never crosses even the loopback in clear
# text, and the custom-CA path a private endpoint would need is exercised on
# every run. A throwaway CA is generated per run and trusted only through
# AWS_CA_BUNDLE, which affects AWS API calls and nothing else (provider
# downloads keep the system roots).
#
# Usage:
#   scripts/aws-emulator.sh up            start the emulator and print the environment
#   scripts/aws-emulator.sh enforce-iam   authenticate and authorize every later request
#   scripts/aws-emulator.sh down          stop and remove it
#
# Environment:
#   AWS_EMULATOR_DIR    working directory for certificates (default: .aws-emulator)
#   AWS_EMULATOR_PORT   host port (default: 4566)
#   AWS_EMULATOR_IMAGE  image reference, pinned by digest
#   AWS_EMULATOR_RUNTIME  docker (default), or process to run a moto_server
#                       already on PATH (pip install "moto[server]") on hosts
#                       without Docker
#
# When GITHUB_ENV is set, the environment is also exported to later steps.

set -euo pipefail

DIR="${AWS_EMULATOR_DIR:-.aws-emulator}"
PORT="${AWS_EMULATOR_PORT:-4566}"
IMAGE="${AWS_EMULATOR_IMAGE:-motoserver/moto:5.2.6@sha256:344e076f31ad1f5ff1ec4492f741e7d42911d1c7a1ef9b1590f56c340b968513}"
RUNTIME="${AWS_EMULATOR_RUNTIME:-docker}"
NAME="aws-emulator"
# An IP literal, not localhost: the SDK prefixes host names with the account
# for S3 Control calls (123456789012.localhost), which do not resolve, while an
# IP endpoint is used as given.
ENDPOINT="https://127.0.0.1:${PORT}"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

generate_certificates() {
  mkdir -p "${DIR}"
  # The CA lives for one day and its key never leaves the working directory;
  # nothing outside this run trusts it.
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
    -subj "/CN=aws-emulator test CA" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -keyout "${DIR}/ca-key.pem" -out "${DIR}/ca.pem" 2>/dev/null
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    -subj "/CN=localhost" \
    -keyout "${DIR}/server-key.pem" -out "${DIR}/server.csr" 2>/dev/null
  openssl x509 -req -in "${DIR}/server.csr" -days 1 \
    -CA "${DIR}/ca.pem" -CAkey "${DIR}/ca-key.pem" -CAcreateserial \
    -extfile <(printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth\n') \
    -out "${DIR}/server.pem" 2>/dev/null
  # The server key is read by the unprivileged container user.
  chmod 0644 "${DIR}/server-key.pem" "${DIR}/server.pem" "${DIR}/ca.pem"
}

emit_environment() {
  local ca
  ca="$(cd "${DIR}" && pwd)/ca.pem"
  # Static credentials are required by the SDK's signer and are meaningless to
  # the emulator; they never identify a real account.
  local lines=(
    "AWS_ENDPOINT_URL=${ENDPOINT}"
    "AWS_CA_BUNDLE=${ca}"
    "AWS_ACCESS_KEY_ID=test"
    "AWS_SECRET_ACCESS_KEY=test"
    "AWS_REGION=us-east-1"
    "AWS_DEFAULT_REGION=us-east-1"
  )
  if [ -n "${GITHUB_ENV:-}" ]; then
    printf '%s\n' "${lines[@]}" >>"${GITHUB_ENV}"
  fi
  printf 'export %s\n' "${lines[@]}"
}

# AWS managed policies are loaded so attachments such as
# AmazonSSMManagedInstanceCore resolve as they do in a real account.
start_docker() {
  command -v docker >/dev/null || fail "docker is required"
  docker rm -f "${NAME}" >/dev/null 2>&1 || true
  docker run -d --name "${NAME}" \
    --user 65534:65534 --read-only --tmpfs /tmp \
    --cap-drop ALL --security-opt no-new-privileges \
    -p "127.0.0.1:${PORT}:5000" \
    -v "$(cd "${DIR}" && pwd):/certs:ro" \
    -e MOTO_IAM_LOAD_MANAGED_POLICIES=true \
    "${IMAGE}" -p 5000 -c /certs/server.pem -k /certs/server-key.pem >/dev/null
}

start_process() {
  command -v moto_server >/dev/null || fail "moto_server is not on PATH"
  stop_process
  MOTO_IAM_LOAD_MANAGED_POLICIES=true nohup moto_server -H 127.0.0.1 -p "${PORT}" \
    -c "${DIR}/server.pem" -k "${DIR}/server-key.pem" >"${DIR}/emulator.log" 2>&1 &
  echo $! >"${DIR}/emulator.pid"
}

stop_process() {
  if [ -f "${DIR}/emulator.pid" ]; then
    kill "$(cat "${DIR}/emulator.pid")" 2>/dev/null || true
    rm -f "${DIR}/emulator.pid"
  fi
}

emulator_logs() {
  case "${RUNTIME}" in
    docker) docker logs "${NAME}" >&2 || true ;;
    process) cat "${DIR}/emulator.log" >&2 || true ;;
  esac
}

up() {
  command -v openssl >/dev/null || fail "openssl is required"
  case "${RUNTIME}" in
    docker | process) ;;
    *) fail "AWS_EMULATOR_RUNTIME must be docker or process" ;;
  esac
  generate_certificates
  "start_${RUNTIME}"

  for _ in $(seq 1 60); do
    if curl -fsS --cacert "${DIR}/ca.pem" "${ENDPOINT}/moto-api/data.json" >/dev/null 2>&1; then
      echo "AWS emulator ready at ${ENDPOINT}" >&2
      emit_environment
      return 0
    fi
    sleep 1
  done
  emulator_logs
  fail "emulator did not become ready at ${ENDPOINT}"
}

# The emulator starts without authentication, so setup can run as an
# administrator. From this call on, every request must be signed with known
# credentials and is checked against the caller's IAM policies; the static
# credentials from "up" belong to no IAM identity and stop working. The body
# must be sent as plain text: a form-encoded body never reaches the handler.
enforce_iam() {
  curl -fsS --cacert "${DIR}/ca.pem" -X POST -H 'Content-Type: text/plain' --data 0 \
    "${ENDPOINT}/moto-api/reset-auth" >/dev/null \
    || fail "the emulator did not accept the IAM enforcement switch"
  echo "AWS emulator now enforces IAM" >&2
}

down() {
  case "${RUNTIME}" in
    docker) docker rm -f "${NAME}" >/dev/null 2>&1 || true ;;
    process) stop_process ;;
  esac
  rm -rf "${DIR}"
}

case "${1:-}" in
  up) up ;;
  enforce-iam) enforce_iam ;;
  down) down ;;
  *) fail "usage: $0 up|enforce-iam|down" ;;
esac
