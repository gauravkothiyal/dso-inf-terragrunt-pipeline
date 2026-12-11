#!/usr/bin/env bash
# review job: headless, read-only Claude Code over one group's redacted plan digest, config, OPA and checkov
# results; then the final report for the summary and the PR comment. Runs even when opa failed, so denials show.
# Env: GROUP (matrix JSON), MODE, PR_NUMBER. Fails only when assessment.block_on is reached.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
REVIEW="${OUT}/review"
GID="$(jq -r .id <<<"${GROUP:?}")"

get_work "${GID}" review "${REVIEW}" || die "${GID}: review hand-off missing; did the plan job finish?"
mv "${REVIEW}/report.md" "${OUT}/report.md"

# OPA results join the review dir (policy.json, units/<rel>/policy.json) where system.md expects them.
if get_work "${GID}" policy "${OUT}/policy"; then
  cp "${OUT}/policy/policy.json" "${REVIEW}/policy.json"
  (cd "${OUT}/policy/units" && find . -name policy.json -exec cp --parents {} "${REVIEW}/units/" \;)
  POLICY_MD="${OUT}/policy/policy.md"
else
  printf '### OPA policy — `%s`\n\n❌ No result: the opa job did not finish.\n' "${GID}" > "${OUT}/policy.md"
  echo '{"deny":[{"rule":"POLICY_MISSING","msg":"opa job did not finish"}],"warn":[],"exempted":[]}' > "${REVIEW}/policy.json"
  POLICY_MD="${OUT}/policy.md"
fi
if get_work "${GID}" checkov "${OUT}/checkov"; then
  cp "${OUT}/checkov/checkov.json" "${REVIEW}/checkov.json"
  CHECKOV_MD="${OUT}/checkov/checkov.md"
else
  printf '### checkov — `%s`\n\n_No result._\n' "${GID}" > "${OUT}/checkov.md"
  CHECKOV_MD="${OUT}/checkov.md"
fi

RC=0
ANY_CHANGES="$(find "${REVIEW}/units" -name digest.json -exec cat {} + | jq -s 'any(.[]; .no_changes == false)')"
if [ "$(cfg '.assessment.enabled')" = "true" ] && cfg '.assessment.run_on[]' | grep -qx "${MODE}" && [ "${ANY_CHANGES}" = "true" ]; then
  group_start "Claude review — ${GID}"
  bash "${PIPELINE_ROOT}/scripts/review/claude-review.sh" "${REVIEW}" "${OUT}/assessment.json" "${OUT}/assessment.md" || RC=$?
  group_end
  [ -f "${OUT}/assessment.md" ] || printf '### Claude review — `%s`\n\n_No output (exit %s)._\n' "${GID}" "${RC}" > "${OUT}/assessment.md"
else
  printf '### Claude review — `%s`\n\n_Not run: %s._\n' "${GID}" \
    "$([ "${ANY_CHANGES}" = "true" ] && echo "reviews are off for ${MODE} runs" || echo "no changes to review")" > "${OUT}/assessment.md"
fi
summary_file "${OUT}/assessment.md"
# The full review in the job log, and a one-line annotation on the run page where the approver clicks Approve.
cat "${OUT}/assessment.md"
if [ -f "${OUT}/assessment.json" ] && jq -e .risk "${OUT}/assessment.json" >/dev/null 2>&1; then
  line="$(jq -r --arg g "${GID}" '"Claude (\($g)): risk \(.risk), \(.recommendation). \(.summary | gsub("\n"; " ") | .[0:400])\(if (.rerun_after_deploy // []) == [] then "" else " Re-plan after deploy: \([.rerun_after_deploy[].unit] | join(", "))." end)"' "${OUT}/assessment.json")"
  if jq -e '.risk == "high" or .risk == "critical" or .recommendation == "do_not_apply"' "${OUT}/assessment.json" >/dev/null; then
    log_warn "${line}"
  else
    log_notice "${line}"
  fi
fi
bash "${PIPELINE_ROOT}/scripts/evidence.sh" review "${GID}" || log_warn "review evidence upload failed"

if [ "${MODE}" = "pr" ] && [ -n "${PR_NUMBER:-}" ]; then
  { cat "${OUT}/report.md"; echo ""; cat "${POLICY_MD}"; echo ""; cat "${CHECKOV_MD}"; echo ""; cat "${OUT}/assessment.md"; } > "${OUT}/comment.md"
  bash "${PIPELINE_ROOT}/scripts/pr-comment.sh" "${PR_NUMBER}" "tg-pipeline:${GID}" "${OUT}/comment.md" || log_warn "could not update the PR comment"
fi

[ "${RC}" -ne 3 ] || die "Claude review reached the block_on threshold for ${GID}"
[ "${RC}" -eq 0 ] || log_warn "Claude review errored for ${GID} (exit ${RC}); approve on the plan and policy results"
