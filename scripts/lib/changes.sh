#!/usr/bin/env bash
# Sourced by the check, preflight and resolve jobs: recompute the change set from the shas the changes job fixed.
# Needs MODE, BASE_SHA, HEAD_SHA, UNITS; git diff is deterministic, so every job sees the same set.

compute_changes() {
  local out="${1:?}"
  python3 "${PIPELINE_ROOT}/scripts/detect.py" changes --mode "${MODE:?}" --base "${BASE_SHA:-}" --head "${HEAD_SHA:?}" \
    --units "${UNITS:-}" --config "${PIPELINE_CONFIG}" --out "${out}" || die "change detection failed"
}

# Files added or modified between BASE_SHA and HEAD_SHA (none for dispatch runs, which have no base).
changed_files() {
  [ -n "${BASE_SHA:-}" ] || return 0
  git diff --name-only --diff-filter=ACMR "${BASE_SHA}" "${HEAD_SHA:?}"
}

# Where the plan job leaves one group's redacted review input for the review job of the same run.
review_input_uri() {
  printf 's3://%s/%s/runs/%s/%s.tar.gz' "$(cfg '.artifacts.bucket')" \
    "$(expand "$(cfg '.artifacts.reviews_prefix')" "repository=${GITHUB_REPOSITORY//\//-}")" "${GITHUB_RUN_ID:?}" "${1:?}"
}
