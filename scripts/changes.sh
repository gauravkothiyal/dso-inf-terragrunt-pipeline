#!/usr/bin/env bash
# changes job: fix the base and head shas every later job works from.
# Env: MODE (pr|deploy|dispatch), ACTION, UNITS, PR_BASE_SHA, EVENT_BEFORE.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
mkdir -p "${OUT}"
HEAD_SHA="$(git rev-parse HEAD)"
ART_REGION="$(cfg '.artifacts.region')"
MARKER_KEY="$(expand "$(cfg '.artifacts.marker_key')" "repository=${GITHUB_REPOSITORY//\//-}" "branch=${GITHUB_REF_NAME:-main}")"

# ── base ─────────────────────────────────────────────────────────────────────
BASE=""
case "${MODE}" in
  pr)
    BASE="${PR_BASE_SHA:?}"
    ;;
  deploy)
    # The marker is the last SHA that fully deployed, so a cancelled or failed run is picked up by the next one.
    if aws s3 cp "s3://$(cfg '.artifacts.bucket')/${MARKER_KEY}" "${OUT}/marker" --region "${ART_REGION}" --only-show-errors 2>/dev/null; then
      BASE="$(tr -d '[:space:]' < "${OUT}/marker")"
      git merge-base --is-ancestor "${BASE}" "${HEAD_SHA}" 2>/dev/null || { log_warn "marker ${BASE} is not an ancestor of HEAD; using the push range"; BASE=""; }
    fi
    if [ -z "${BASE}" ] && [ -s "${OUT}/marker" ]; then
      # Marker exists but was rewritten out of history (force push): fall back to the push range.
      BASE="${EVENT_BEFORE:-}"
      if [ -z "${BASE}" ] || [ "${BASE}" = "0000000000000000000000000000000000000000" ] || ! git cat-file -e "${BASE}^{commit}" 2>/dev/null; then
        BASE="$(git rev-parse -q --verify HEAD~1 || git hash-object -t tree /dev/null)"
      fi
    elif [ -z "${BASE}" ]; then
      # No marker yet: nothing has been deployed by this pipeline, so everything is new (empty tree).
      # Repos that adopt the pipeline with live infra seed the marker first (README, onboarding); max_units fails closed otherwise.
      log_warn "no deploy marker yet; planning every managed unit. Seed the marker if this repo already has deployed infrastructure."
      BASE="$(git hash-object -t tree /dev/null)"
    fi
    ;;
esac
log_info "mode=${MODE} action=${ACTION} base=${BASE:-none} head=${HEAD_SHA}"
set_output head_sha "${HEAD_SHA}"
set_output base_sha "${BASE}"

export BASE_SHA="${BASE}" HEAD_SHA
compute_changes "${OUT}/changes.json"
n_direct="$(jq '.direct_units | length' "${OUT}/changes.json")"
set_output any "$([ "${n_direct}" -gt 0 ] || [ "$(jq '.deleted_units | length' "${OUT}/changes.json")" -gt 0 ] && echo true || echo false)"

{
  echo "### Changes"
  echo ""
  echo "Mode \`${MODE}\` · action \`${ACTION}\` · base \`${BASE:0:12}\` → head \`${HEAD_SHA:0:12}\`"
  echo ""
  echo "${n_direct} unit(s) changed directly; dependents are added by **resolve** after the checks pass."
  jq -r '.direct_units | keys[] | "- `\(.)`"' "${OUT}/changes.json"
  jq -r '.deleted_units[]? | "- deleted: `\(.)`"' "${OUT}/changes.json"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
