#!/usr/bin/env bash
# Last job: record the run outcome, and advance the deploy marker only when every wave succeeded.
# Env: MODE, ACTION, RESULTS (JSON of needs.*.result), HEAD_SHA, DETECT_JSON.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"

OUT="${RUNNER_TEMP:?}/tg"
mkdir -p "${OUT}"
DETECT="${DETECT_JSON:-}"
printf '%s' "${DETECT:-"{}"}" > "${OUT}/detect.json"
printf '%s' "${RESULTS:?}" > "${OUT}/results.json"

FAILED="$(jq -r 'to_entries | map(select(.value == "failure" or .value == "cancelled")) | map(.key) | join(", ")' "${OUT}/results.json")"
"${PIPELINE_ROOT}/scripts/evidence.sh" run "run" "$([ -z "${FAILED}" ] && echo 0 || echo 1)" || log_warn "run evidence upload failed"

{
  echo "## Run result"
  echo ""
  echo "| Job | Result |"
  echo "|---|---|"
  jq -r 'to_entries[] | "| \(.key) | \(.value) |"' "${OUT}/results.json"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

if [ "${MODE}" = "deploy" ] && [ "${ACTION}" = "apply" ]; then
  if [ -z "${FAILED}" ]; then
    KEY="$(expand "$(cfg '.artifacts.marker_key')" "repository=${GITHUB_REPOSITORY//\//-}" "branch=${GITHUB_REF_NAME:-main}")"
    printf '%s\n' "${HEAD_SHA:?}" | aws s3 cp - "s3://$(cfg '.artifacts.bucket')/${KEY}" \
      --region "$(cfg '.artifacts.region')" --sse aws:kms --sse-kms-key-id "$(cfg '.artifacts.kms_key_id')" --only-show-errors
    log_info "deploy marker advanced to ${HEAD_SHA}"
  else
    log_warn "not advancing the deploy marker (${FAILED}); the next run on ${GITHUB_REF_NAME:-main} re-plans everything since the last good deploy"
  fi
fi
[ -z "${FAILED}" ] || die "failed jobs: ${FAILED}"
