#!/usr/bin/env bash
# Last job: record the run, then either start the chained run for the next wave or advance the deploy marker.
# Env: MODE, ACTION, RESULTS (JSON of needs.*.result), HEAD_SHA, DETECT_JSON, NEXT_UNITS, CHAIN_SHA, CHAIN_DEPTH.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"

OUT="${RUNNER_TEMP:?}/tg"
mkdir -p "${OUT}"
printf '%s' "${DETECT_JSON:-"{}"}" > "${OUT}/detect.json"
printf '%s' "${RESULTS:?}" > "${OUT}/results.json"
REGION="$(cfg '.artifacts.region')"
SSE=(--sse aws:kms --sse-kms-key-id "$(cfg '.artifacts.kms_key_id')")

FAILED="$(jq -r 'to_entries | map(select(.value == "failure" or .value == "cancelled")) | map(.key) | join(", ")' "${OUT}/results.json")"
bash "${PIPELINE_ROOT}/scripts/evidence.sh" run "run" "$([ -z "${FAILED}" ] && echo 0 || echo 1)" || log_warn "run evidence upload failed"

{
  echo "## Run result"
  echo ""
  echo "| Job | Result |"
  echo "|---|---|"
  jq -r 'to_entries[] | "| \(.key) | \(.value) |"' "${OUT}/results.json"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

# Deploying runs: a push to the default branch, or a chained run continuing one.
DEPLOYING=false
{ [ "${MODE}" = "deploy" ] && [ "${ACTION}" = "apply" ]; } && DEPLOYING=true
[ -n "${CHAIN_SHA:-}" ] && DEPLOYING=true
[ "${DEPLOYING}" = "true" ] || { [ -z "${FAILED}" ] || die "failed jobs: ${FAILED}"; exit 0; }
[ -z "${FAILED}" ] || {
  log_warn "not advancing the deploy marker (${FAILED}); the next run on ${GITHUB_REF_NAME:-main} re-plans everything since the last good deploy"
  die "failed jobs: ${FAILED}"
}

SHA="${CHAIN_SHA:-${HEAD_SHA:?}}"
DEPTH="${CHAIN_DEPTH:-0}"

if [ -n "${NEXT_UNITS:-}" ]; then
  # ── next wave: ticket + chained run of the same commit ─────────────────────
  NEXT_DEPTH=$((DEPTH + 1))
  [ "${NEXT_DEPTH}" -lt "$(cfg '.limits.max_waves')" ] || die "dependency chain is deeper than limits.max_waves; split the change"
  jq -n --arg sha "${SHA}" --arg units "${NEXT_UNITS}" --argjson depth "${NEXT_DEPTH}" --arg run "${GITHUB_RUN_ID}" \
    '{sha:$sha, depth:$depth, units:($units | split(" ")), started_by_run:$run}' \
    | aws s3 cp - "$(chain_ticket_uri "${SHA}")" --region "${REGION}" "${SSE[@]}" --only-show-errors
  # github.workflow_ref is the caller's workflow (owner/repo/.github/workflows/<file>@ref).
  WF_FILE="$(basename "${GITHUB_WORKFLOW_REF%@*}")"
  BODY="$(jq -n --arg ref "${GITHUB_REF_NAME}" --arg units "${NEXT_UNITS}" --arg sha "${SHA}" --arg depth "${NEXT_DEPTH}" \
    '{ref:$ref, inputs:{action:"apply", units:$units, chain_sha:$sha, chain_depth:$depth}}')"
  curl -fsS -X POST -H "Authorization: Bearer ${GITHUB_TOKEN:?}" -H "Accept: application/vnd.github+json" \
    "${GITHUB_API_URL}/repos/${GITHUB_REPOSITORY}/actions/workflows/${WF_FILE}/dispatches" -d "${BODY}" \
    || die "could not start the chained run; dispatch ${WF_FILE} by hand with chain_sha=${SHA} chain_depth=${NEXT_DEPTH} units='${NEXT_UNITS}'"
  log_notice "wave ${NEXT_DEPTH} (${NEXT_UNITS}) continues in a chained run of ${WF_FILE}"
  summary $'\n'"**Next wave** starts in a chained run: \`${NEXT_UNITS}\`"
  exit 0
fi

# ── chain complete: advance the marker, never backwards ──────────────────────
KEY="$(expand "$(cfg '.artifacts.marker_key')" "repository=${GITHUB_REPOSITORY//\//-}" "branch=${GITHUB_REF_NAME:-main}")"
URI="s3://$(cfg '.artifacts.bucket')/${KEY}"
if aws s3 cp "${URI}" "${OUT}/marker" --region "${REGION}" --only-show-errors 2>/dev/null; then
  CURRENT="$(tr -d '[:space:]' < "${OUT}/marker")"
  if [ -n "${CURRENT}" ] && ! git merge-base --is-ancestor "${CURRENT}" "${SHA}" 2>/dev/null; then
    log_info "deploy marker ${CURRENT:0:12} is already past ${SHA:0:12}; leaving it"
    exit 0
  fi
fi
printf '%s\n' "${SHA}" | aws s3 cp - "${URI}" --region "${REGION}" "${SSE[@]}" --only-show-errors
log_info "deploy marker advanced to ${SHA}"
