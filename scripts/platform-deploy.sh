#!/usr/bin/env bash
# Creates a kind cluster and deploys the platform on it with Terraform, proves
# it works, and tears both down (ADR-0038).
#
#   1. terraform/kind/cluster creates the cluster and writes its kubeconfig.
#   2. The service images, built beforehand, are imported into the node.
#   3. The admission policies and the dev overlay are rendered with Kustomize,
#      and terraform/kind/platform applies them together with metrics-server;
#      the apply returns once every Deployment and StatefulSet has rolled out.
#   4. Both roots must re-plan with no changes, metrics-server must serve node
#      metrics, the backend's autoscaler must read CPU utilization, and the
#      end-to-end smoke test must pass through the frontend.
#   5. Drift (ADR-0039): a scale the autoscaler owns must not read as drift,
#      while a ConfigMap edited with kubectl must be planned as an update of
#      exactly that object, and applying the plan must restore it.
#   6. Both roots are destroyed, platform first, and the node must be gone.
#
# Usage: scripts/platform-deploy.sh
#
# Environment:
#   PLATFORM_DIR   working directory for state, kubeconfig, and rendered
#                  manifests (default: a temporary directory)
#   KEEP_PLATFORM  set to 1 to leave the cluster running after verification
#
# Requires docker, terraform, kubectl, curl, and jq, and the images
# mongodb-microservice-{backend,frontend,audit}:latest. Run from the
# repository root.

set -euo pipefail

REPO="$(pwd)"
DIR="${PLATFORM_DIR:-$(mktemp -d)}"
mkdir -p "${DIR}"
DIR="$(cd "${DIR}" && pwd)"
KUBECONFIG_FILE="${DIR}/kubeconfig"
NAMESPACE=microservice
IMAGES=(mongodb-microservice-backend:latest mongodb-microservice-frontend:latest mongodb-microservice-audit:latest)
FORWARD_PID=""

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

logged() {
  local log=$1
  shift
  "$@" >"${log}" 2>&1 || { cat "${log}" >&2; return 1; }
}

cluster() {
  TF_DATA_DIR="${DIR}/cluster-data" terraform -chdir="${REPO}/terraform/kind/cluster" "$@"
}

platform() {
  TF_DATA_DIR="${DIR}/platform-data" terraform -chdir="${REPO}/terraform/kind/platform" "$@"
}

kc() {
  kubectl --kubeconfig "${KUBECONFIG_FILE}" "$@"
}

# Polls a command until it prints a non-empty value; prints that value.
await() {
  local description=$1 seconds=$2 value=""
  shift 2
  for _ in $(seq 1 "$((seconds / 5))"); do
    value="$("$@" 2>/dev/null || true)"
    [ -n "${value}" ] && { printf '%s' "${value}"; return 0; }
    sleep 5
  done
  fail "${description} within ${seconds} seconds"
}

cleanup() {
  [ -z "${FORWARD_PID}" ] || kill "${FORWARD_PID}" 2>/dev/null || true
}
trap cleanup EXIT

for image in "${IMAGES[@]}"; do
  docker image inspect "${image}" >/dev/null 2>&1 || fail "image ${image} is not built"
done

CLUSTER_VARS=(-var "kubeconfig_path=${KUBECONFIG_FILE}")

echo "== Cluster"
logged "${DIR}/cluster-init.log" cluster init -input=false -no-color -backend-config="path=${DIR}/cluster.tfstate"
logged "${DIR}/cluster-apply.log" cluster apply -auto-approve -input=false -no-color "${CLUSTER_VARS[@]}" \
  || fail "the cluster root does not apply"
NODE="$(cluster output -raw node_container)"
CONTEXT="$(cluster output -raw context_name)"
echo "  $(grep -m1 '^Apply complete' "${DIR}/cluster-apply.log") node ${NODE}, context ${CONTEXT}"

# The same import kind's own loader performs: the images never leave this
# machine and no registry is involved.
echo "== Images"
for image in "${IMAGES[@]}"; do
  docker save "${image}" \
    | docker exec -i "${NODE}" ctr --namespace=k8s.io images import --all-platforms --digests - >/dev/null \
    || fail "importing ${image} into ${NODE}"
  echo "  imported ${image}"
done

echo "== Platform"
kubectl kustomize "${REPO}/k8s/policies" >"${DIR}/policies.yaml"
kubectl kustomize "${REPO}/k8s/overlays/dev" >"${DIR}/platform.yaml"
PLATFORM_VARS=(
  -var "kubeconfig_path=${KUBECONFIG_FILE}"
  -var "kube_context=${CONTEXT}"
  -var "policies_manifest_path=${DIR}/policies.yaml"
  -var "platform_manifest_path=${DIR}/platform.yaml"
)
logged "${DIR}/platform-init.log" platform init -input=false -no-color -backend-config="path=${DIR}/platform.tfstate"
if ! logged "${DIR}/platform-apply.log" platform apply -auto-approve -input=false -no-color "${PLATFORM_VARS[@]}"; then
  kc -n "${NAMESPACE}" get pods -o wide >&2 || true
  kc -n "${NAMESPACE}" get events --sort-by=.lastTimestamp >&2 || true
  fail "the platform root does not apply"
fi
echo "  $(grep -m1 '^Apply complete' "${DIR}/platform-apply.log")"
echo "  workloads rolled out: $(platform output -json workloads | jq -r 'join(", ")')"

echo "== Verification"
for root in cluster platform; do
  if [ "${root}" = cluster ]; then vars=("${CLUSTER_VARS[@]}"); else vars=("${PLATFORM_VARS[@]}"); fi
  set +e
  "${root}" plan -detailed-exitcode -input=false -no-color "${vars[@]}" >"${DIR}/${root}-replan.log" 2>&1
  code=$?
  set -e
  [ "${code}" -eq 0 ] || { cat "${DIR}/${root}-replan.log" >&2; fail "the ${root} root does not re-plan cleanly (exit ${code})"; }
  echo "  ok  ${root} re-plan: no changes"
done

nodes="$(await "metrics-server served no node metrics" 180 \
  sh -c "kubectl --kubeconfig '${KUBECONFIG_FILE}' get --raw /apis/metrics.k8s.io/v1beta1/nodes | jq -r '.items | length | select(. > 0)'")"
echo "  ok  metrics-server reports ${nodes} node(s)"
cpu="$(await "the backend autoscaler read no CPU utilization" 180 \
  kc -n "${NAMESPACE}" get hpa backend -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}')"
echo "  ok  backend autoscaler reads ${cpu}% CPU"

kc -n "${NAMESPACE}" port-forward svc/frontend 18080:80 >"${DIR}/port-forward.log" 2>&1 &
FORWARD_PID=$!
await "the port-forward to the frontend did not open" 30 \
  sh -c "curl -fsS -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/" >/dev/null
scripts/smoke-test.sh http://127.0.0.1:18080
kill "${FORWARD_PID}" 2>/dev/null || true
FORWARD_PID=""

# Prints the platform plan's detailed exit code: 0 clean, 2 changes.
platform_plan_code() {
  local log=$1 code
  shift
  set +e
  platform plan -detailed-exitcode -input=false -no-color "${PLATFORM_VARS[@]}" "$@" >"${log}" 2>&1
  code=$?
  set -e
  [ "${code}" -ne 1 ] || { cat "${log}" >&2; fail "the platform root does not plan"; }
  echo "${code}"
}

echo "== Drift (ADR-0039)"
# The autoscaler owns the backend's replica count, so a scale it decides must
# not read as drift. It scales back to its minimum within seconds, so the
# check counts only when the Deployment still has the scaled value after the
# plan, which proves the plan read it.
backend="Deployment/${NAMESPACE}/backend"
scaled=""
for _ in 1 2 3; do
  kc -n "${NAMESPACE}" scale deployment/backend --replicas=4 >/dev/null
  code="$(platform_plan_code "${DIR}/scale-plan.log" -target="kubernetes_manifest.workload[\"${backend}\"]")"
  if [ "$(kc -n "${NAMESPACE}" get deployment/backend -o jsonpath='{.spec.replicas}')" = 4 ]; then
    scaled=yes
    break
  fi
done
[ -n "${scaled}" ] || fail "the autoscaler reverted every scale before the plan could read it"
[ "${code}" -eq 0 ] || { cat "${DIR}/scale-plan.log" >&2; fail "an autoscaler's scale reads as drift"; }
echo "  ok  backend scaled to 4 outside Terraform: no drift (the autoscaler owns replicas)"

# A configuration change made with kubectl is drift: the plan must name exactly
# that object, and applying it must restore the declared value.
config="ConfigMap/${NAMESPACE}/backend-config"
kc -n "${NAMESPACE}" patch configmap backend-config --type merge -p '{"data":{"LOG_LEVEL":"DEBUG"}}' >/dev/null
code="$(platform_plan_code "${DIR}/drift-plan.log" -out="${DIR}/drift.tfplan")"
[ "${code}" -eq 2 ] || { cat "${DIR}/drift-plan.log" >&2; fail "a ConfigMap edited with kubectl was not detected"; }
changes="$(platform show -json "${DIR}/drift.tfplan" \
  | jq -c '[.resource_changes[] | select(.change.actions != ["no-op"]) | {(.address): .change.actions}] | add')"
expect_changes="$(jq -cn --arg address "kubernetes_manifest.object[\"${config}\"]" '{($address): ["update"]}')"
[ "${changes}" = "${expect_changes}" ] || fail "drift plan: expected ${expect_changes}, got ${changes}"
echo "  ok  LOG_LEVEL edited with kubectl: plan updates ${config} and nothing else"
logged "${DIR}/drift-apply.log" platform apply -input=false -no-color "${DIR}/drift.tfplan" \
  || fail "the drift plan does not apply"
level="$(kc -n "${NAMESPACE}" get configmap backend-config -o jsonpath='{.data.LOG_LEVEL}')"
[ "${level}" = INFO ] || fail "LOG_LEVEL is ${level} after reconciliation"
[ "$(platform_plan_code "${DIR}/after-plan.log")" -eq 0 ] \
  || { cat "${DIR}/after-plan.log" >&2; fail "the platform does not plan cleanly after reconciliation"; }
echo "  ok  reconciled: LOG_LEVEL back to INFO, platform plans clean"

if [ "${KEEP_PLATFORM:-0}" = 1 ]; then
  echo "Platform left running: kubectl --kubeconfig ${KUBECONFIG_FILE} -n ${NAMESPACE} get pods"
  exit 0
fi

echo "== Teardown"
logged "${DIR}/platform-destroy.log" platform destroy -auto-approve -input=false -no-color "${PLATFORM_VARS[@]}" \
  || fail "the platform root does not destroy"
echo "  platform: $(grep -m1 '^Destroy complete' "${DIR}/platform-destroy.log")"
logged "${DIR}/cluster-destroy.log" cluster destroy -auto-approve -input=false -no-color "${CLUSTER_VARS[@]}" \
  || fail "the cluster root does not destroy"
echo "  cluster: $(grep -m1 '^Destroy complete' "${DIR}/cluster-destroy.log")"
[ -z "$(docker ps -aq --filter "name=^${NODE}$")" ] || fail "the node container outlived the cluster"
echo "  ok  node container removed"
echo "Platform on kind verified."
