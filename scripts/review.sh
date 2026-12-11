#!/usr/bin/env bash
# review job: headless, read-only Claude Code over one group's redacted plan digest, config and policy results.
# Env: GROUP (matrix JSON), MODE, PR_NUMBER. Fails only when assessment.block_on is reached.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
REVIEW="${OUT}/review"
mkdir -p "${REVIEW}"
GID="$(jq -r .id <<<"${GROUP:?}")"

if ! aws s3 cp "$(review_input_uri "${GID}")" "${OUT}/review.tar.gz" --region "$(cfg '.artifacts.region')" --only-show-errors 2>/dev/null; then
  log_info "${GID}: nothing staged for review (no changes, or reviews off for ${MODE})"
  summary "### Claude review — \`${GID}\`"$'\n\n'"_Not needed: no changes to review._"
  exit 0
fi
tar -C "${REVIEW}" -xzf "${OUT}/review.tar.gz"
rm -f "${OUT}/review.tar.gz"
mv "${REVIEW}/report.md" "${OUT}/report.md"

RC=0
group_start "Claude review — ${GID}"
bash "${PIPELINE_ROOT}/scripts/review/claude-review.sh" "${REVIEW}" "${OUT}/assessment.json" "${OUT}/assessment.md" || RC=$?
group_end
[ -f "${OUT}/assessment.md" ] || printf '### Claude review — `%s`\n\n_No output (exit %s)._\n' "${GID}" "${RC}" > "${OUT}/assessment.md"
summary_file "${OUT}/assessment.md"

if [ "${MODE}" = "pr" ] && [ -n "${PR_NUMBER:-}" ]; then
  { cat "${OUT}/report.md"; echo ""; cat "${OUT}/assessment.md"; } > "${OUT}/comment.md"
  bash "${PIPELINE_ROOT}/scripts/pr-comment.sh" "${PR_NUMBER}" "tg-pipeline:${GID}" "${OUT}/comment.md" || log_warn "could not update the PR comment"
fi

[ "${RC}" -ne 3 ] || die "Claude review reached the block_on threshold for ${GID}"
[ "${RC}" -eq 0 ] || log_warn "Claude review errored for ${GID} (exit ${RC}); approve on the plan and policy results"
