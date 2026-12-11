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

# Hand-off objects between jobs of this run: work_uri <group> <kind> (work = plan JSON, review, policy, checkov).
work_uri() {
  printf 's3://%s/%s/%s-%s.tar.gz' "$(cfg '.artifacts.bucket')" \
    "$(expand "$(cfg '.artifacts.work_prefix')" "repository=${GITHUB_REPOSITORY//\//-}" "run_id=${GITHUB_RUN_ID:?}")" "${1:?}" "${2:?}"
}

# put_work <dir> <group> <kind> / get_work <group> <kind> <dir>: tar a directory to or from work_uri, SSE-KMS.
put_work() {
  local tmp; tmp="$(mktemp)"
  tar -C "${1:?}" -czf "${tmp}" .
  aws s3 cp "${tmp}" "$(work_uri "$2" "$3")" --region "$(cfg '.artifacts.region')" \
    --sse aws:kms --sse-kms-key-id "$(cfg '.artifacts.kms_key_id')" --only-show-errors
  rm -f "${tmp}"
}
get_work() {
  local tmp; tmp="$(mktemp)"
  aws s3 cp "$(work_uri "$1" "$2")" "${tmp}" --region "$(cfg '.artifacts.region')" --only-show-errors 2>/dev/null \
    || { rm -f "${tmp}"; return 1; }
  mkdir -p "${3:?}" && tar -C "$3" -xzf "${tmp}"
  rm -f "${tmp}"
}
