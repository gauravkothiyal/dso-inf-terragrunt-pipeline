#!/usr/bin/env bash
# Last job: record the run and, after a successful deploy, advance the deploy marker.
# Env: MODE, ACTION, RESULTS (JSON of needs.*.result), HEAD_SHA, DETECT_JSON.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"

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

[ "${MODE}" = "deploy" ] && [ "${ACTION}" = "apply" ] || { [ -z "${FAILED}" ] || die "failed jobs: ${FAILED}"; exit 0; }
[ -z "${FAILED}" ] || {
  log_warn "not advancing the deploy marker (${FAILED}); the next run on ${GITHUB_REF_NAME:-main} re-plans everything since the last good deploy"
  die "failed jobs: ${FAILED}"
}
SHA="${HEAD_SHA:?}"

# ── advance the marker, never backwards ──────────────────────────────────────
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
