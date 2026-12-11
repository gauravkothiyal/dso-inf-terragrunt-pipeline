#!/usr/bin/env bash
# checkov job: checkov's terraform_plan checks on each unit's plan in one group.
# Audit-only (warnings) unless checkov.enforce is true. Env: GROUP (matrix JSON).
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
WORK="${OUT}/work"
RES="${OUT}/checkov-out"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${RES}"
GID="$(jq -r .id <<<"${GROUP:?}")"

if [ "$(cfg '.checkov.enabled')" != "true" ]; then
  log_info "checkov disabled in the platform config"; exit 0
fi
command -v checkov >/dev/null || die "checkov is not in this image"
get_work "${GID}" work "${WORK}" || die "${GID}: plan hand-off missing; did the plan job finish?"

SKIP="$(cfg '.checkov.skip_checks | join(",")')"
echo '[]' > "${RES}/checkov.json"
for input in "${WORK}"/inputs/*.json; do
  [ -f "${input}" ] || continue
  unit="$(jq -r .unit.path "${input}")"
  jq '.plan' "${input}" > "${WORK}/tfplan.json"
  ARGS=(-f "${WORK}/tfplan.json" --framework terraform_plan --output json --quiet --compact --soft-fail)
  [ -n "${SKIP}" ] && ARGS+=(--skip-check "${SKIP}")
  checkov "${ARGS[@]}" > "${WORK}/result.json" 2> "${WORK}/checkov.err" || { tail -5 "${WORK}/checkov.err"; die "checkov failed on ${unit}"; }
  # One framework gives an object, several give a list; no findings can give an empty result.
  jq --arg u "${unit}" '[ (if type == "array" then .[] else . end) | .results.failed_checks[]?
      | {unit: $u, id: .check_id, name: .check_name, resource: .resource, guideline: (.guideline // "")} ]' \
    "${WORK}/result.json" > "${WORK}/failed.json" 2>/dev/null || echo '[]' > "${WORK}/failed.json"
  jq -s 'add' "${RES}/checkov.json" "${WORK}/failed.json" > "${WORK}/merged.json" && mv "${WORK}/merged.json" "${RES}/checkov.json"
done
rm -rf "${WORK}"

N="$(jq length "${RES}/checkov.json")"
ENFORCE="$(cfg '.checkov.enforce')"
{
  echo "### checkov — \`${GID}\`"
  echo ""
  if [ "${N}" -eq 0 ]; then
    echo "✅ No failed checks."
  else
    echo "$([ "${ENFORCE}" = "true" ] && echo "❌ **${N} failed check(s), blocking:**" || echo "⚠ ${N} failed check(s) (audit only):")"
    echo ""
    echo "<details><summary>Failed checks</summary>"; echo ""
    jq -r '.[] | "- `\(.id)` \(.name) — `\(.resource)` in `\(.unit)`"' "${RES}/checkov.json" | head -100
    echo ""; echo "</details>"
  fi
  echo ""
} > "${RES}/checkov.md"
summary_file "${RES}/checkov.md"
put_work "${RES}" "${GID}" checkov
cp "${RES}/checkov.json" "${OUT}/checkov.json"
bash "${PIPELINE_ROOT}/scripts/evidence.sh" checkov "${GID}" || log_warn "checkov evidence upload failed"

[ "${ENFORCE}" = "true" ] && [ "${N}" -gt 0 ] && die "${N} checkov finding(s) in ${GID} (checkov.enforce is on)"
exit 0
