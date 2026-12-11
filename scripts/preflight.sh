#!/usr/bin/env bash
# preflight job: policy on file contents and deleted-unit state, before any terragrunt parse can run code.
# `terragrunt dag graph` in resolve evaluates locals, so run_cmd and hooks must be refused here first.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
mkdir -p "${OUT}"
compute_changes "${OUT}/changes.json"

# Deleted units: does their state still hold resources? Unknown counts as yes (fail closed).
DELETED_JSON='[]'
while IFS= read -r unit; do
  [ -n "${unit}" ] || continue
  IFS=/ read -r _ acct region env module <<<"${unit}"
  bucket="$(expand "$(cfg '.state.bucket')" "account=${acct}")"
  if [ "${region}" = "_global" ]; then tpl="$(cfg '.state.key_global')"; else tpl="$(cfg '.state.key_regional')"; fi
  key="$(expand "${tpl}" "region=${region}" "environment=${env}" "module=${module}")"
  has=true
  if aws s3 cp "s3://${bucket}/${key}" "${OUT}/deleted.tfstate" --region "$(cfg '.state.region')" --only-show-errors 2>/dev/null; then
    [ "$(jq '[.resources[]? | select(.mode=="managed")] | length' "${OUT}/deleted.tfstate")" -gt 0 ] || has=false
  elif ! aws s3api head-bucket --bucket "${bucket}" --region "$(cfg '.state.region')" 2>/dev/null; then
    log_warn "cannot read ${bucket}; treating ${unit} as still holding resources"
  else
    has=false
  fi
  rm -f "${OUT}/deleted.tfstate"
  DELETED_JSON="$(jq -c --arg u "${unit}" --arg k "${key}" --argjson h "${has}" '. + [{unit:$u, state_key:$k, state_has_resources:$h}]' <<<"${DELETED_JSON}")"
done < <(jq -r '.deleted_units[]' "${OUT}/changes.json")

jq --argjson deleted "${DELETED_JSON}" --arg mode "${MODE}" --arg action "${ACTION}" --arg actor "${GITHUB_ACTOR:-}" '{
  kind: "change",
  change: {files: .files, deleted_units: $deleted, renamed_units: .renamed_units, platform_files: .platform_files},
  context: {mode: $mode, action: $action, actor: $actor, destroy: ($action == "destroy")}
}' "${OUT}/changes.json" > "${OUT}/preflight-input.json"

bash "${PIPELINE_ROOT}/scripts/policy.sh" "${OUT}/preflight-input.json" "${OUT}/preflight.json" "preflight"
DENY="$(jq '.deny | length' "${OUT}/preflight.json")"
WARN="$(jq '.warn | length' "${OUT}/preflight.json")"
{
  echo "### preflight"
  echo ""
  if [ "${DENY}" -gt 0 ]; then
    echo "❌ ${DENY} denial(s); nothing was parsed or planned:"
    jq -r '.deny[] | "- `\(.rule)` \(.msg)"' "${OUT}/preflight.json"
  else
    echo "✅ No denials."
  fi
  if [ "${WARN}" -gt 0 ]; then
    echo ""; echo "**Warnings**"; echo ""
    jq -r '.warn[] | "- `\(.rule)` \(.msg)"' "${OUT}/preflight.json"
  fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
[ "${DENY}" -eq 0 ] || die "preflight policy denied ${DENY} finding(s)"
