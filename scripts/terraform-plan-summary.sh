#!/usr/bin/env bash
# Renders the plans written by scripts/terraform-plan.sh as Markdown for a pull
# request comment and the job summary.
#
# Usage: scripts/terraform-plan-summary.sh <plan-dir>
#
# Optional environment:
#   PLAN_CHECKS  space-separated name=result pairs for the static checks,
#                e.g. "fmt=success tflint=failure" (GitHub step outcomes)
#   PLAN_RESULT  outcome of the plan job when no plans were produced
#   RUN_URL      link to the workflow run holding the full plans
#   HEAD_SHA     commit to name as the change (defaults to the planned HEAD)
#
# The first line is a fixed marker, so a later run edits the same comment
# instead of adding another.

set -euo pipefail

DIR="${1:?usage: $0 <plan-dir>}"
MARKER="<!-- terraform-plan-comment -->"
# A comment holds at most 65536 characters; each stack's full plan is cut well
# below that, and the complete text stays in the run's artifact.
PLAN_TEXT_LIMIT=20000

result_label() {
  case "$1" in
    success) echo "passed" ;;
    failure) echo "**failed**" ;;
    skipped) echo "skipped" ;;
    cancelled) echo "cancelled" ;;
    *) echo "$1" ;;
  esac
}

# Classifies every resource change; reads and no-ops are not changes.
changes() {
  jq -r '
    [.resource_changes[]?
      | .change.actions as $a
      | (if $a == ["create"] then "create"
         elif $a == ["update"] then "update"
         elif $a == ["delete"] then "destroy"
         elif ($a | sort) == ["create", "delete"] then "replace"
         else empty end) as $kind
      | {kind: $kind, address}]' "$1"
}

count() {
  jq --arg kind "$2" '[.[] | select(.kind == $kind)] | length' <<<"$1"
}

echo "${MARKER}"
echo "## Terraform plan"
echo

if [ -n "${PLAN_CHECKS:-}" ]; then
  echo "| Check | Result |"
  echo "|-------|--------|"
  for pair in ${PLAN_CHECKS}; do
    echo "| ${pair%%=*} | $(result_label "${pair#*=}") |"
  done
  echo
fi

if [ ! -f "${DIR}/meta.json" ]; then
  echo "No plan was produced (plan job: $(result_label "${PLAN_RESULT:-unknown}")). The run's log has the error."
  if [ -n "${RUN_URL:-}" ]; then
    echo
    echo "[Workflow run](${RUN_URL})"
  fi
  exit 0
fi

# A pull request is planned from the merge commit GitHub prepares; HEAD_SHA
# names the pull request's own commit instead.
head_sha="${HEAD_SHA:-$(jq -r '.head' "${DIR}/meta.json")}"
head_sha="${head_sha:0:7}"
base_sha="$(jq -r '.base[0:7]' "${DIR}/meta.json")"

if [ -n "${base_sha}" ]; then
  echo "Planned against an emulated AWS account (Moto) holding the infrastructure of the base commit \`${base_sha}\`, so the plan shows what merging \`${head_sha}\` would change."
else
  echo "Planned against an empty emulated AWS account (Moto) for \`${head_sha}\`."
fi
echo

echo "| Stack | Create | Update | Replace | Destroy | Compared with |"
echo "|-------|-------:|-------:|--------:|--------:|---------------|"
for stack in bootstrap application; do
  list="$(changes "${DIR}/${stack}.json")"
  if [ "$(jq -r ".seeded.${stack}" "${DIR}/meta.json")" = true ]; then
    compared="base \`${base_sha}\`"
  else
    compared="empty state"
  fi
  echo "| ${stack} | $(count "${list}" create) | $(count "${list}" update) | $(count "${list}" replace) | $(count "${list}" destroy) | ${compared} |"
done
echo

for stack in bootstrap application; do
  list="$(changes "${DIR}/${stack}.json")"
  echo "### ${stack}"
  echo
  if [ "$(jq length <<<"${list}")" -eq 0 ]; then
    echo "No changes."
  else
    # Destructive actions are listed first and in bold, so they cannot be
    # missed in a long list.
    jq -r '
      sort_by({"destroy": 0, "replace": 1, "update": 2, "create": 3}[.kind])[]
      | if .kind == "destroy" or .kind == "replace"
        then "- **\(.kind)** `\(.address)`"
        else "- \(.kind) `\(.address)`" end' <<<"${list}"
  fi
  echo
  echo "<details><summary>Full plan: ${stack}</summary>"
  echo
  echo '````text'
  if [ "$(wc -c <"${DIR}/${stack}.txt")" -gt "${PLAN_TEXT_LIMIT}" ]; then
    head -c "${PLAN_TEXT_LIMIT}" "${DIR}/${stack}.txt"
    echo
    echo "... truncated; the complete plan is in the run's artifact."
  else
    cat "${DIR}/${stack}.txt"
  fi
  echo '````'
  echo
  echo "</details>"
  echo
done

[ -z "${RUN_URL:-}" ] || echo "[Workflow run and plan artifact](${RUN_URL})"
