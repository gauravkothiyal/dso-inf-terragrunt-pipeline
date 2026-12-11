#!/usr/bin/env bash
# Step 5: Claude reviews the plan, prints it to the log and the run summary, and posts one PR comment with
# every step's report. Advisory: this job doesn't fail on the review's verdict.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
HERE="${PIPELINE_ROOT}/scripts/claude"
tar -xzf .tg-review.tgz -C "${OUT}"
rm -f .tg-review.tgz

CHANGES="$(find "${REVIEW}/units" -name digest.json -exec cat {} + | jq -s 'any(.[]; .no_changes == false)')"
if [ "${CHANGES}" != "true" ]; then
  printf '### 5. Claude review\n\n_No resource changes; nothing to review._\n' > "${OUT}/5-review.md"
elif bash "${HERE}/run.sh" "${HERE}/review.md" "${HERE}/review-schema.json" \
       "Review this plan. REVIEW is ${REVIEW}. Start with REVIEW/3-plan.md and REVIEW/policy.json, then each unit's digest.json." \
       "${OUT}/review.json"; then
  python3 "${HERE}/render.py" "${OUT}/review.json" > "${OUT}/5-review.md"
  LINE="$(jq -r '"Claude: risk \(.risk), \(.recommendation). \(.summary | gsub("\n"; " ") | .[0:400])"' "${OUT}/review.json")"
  if jq -e '.risk == "high" or .risk == "critical" or .recommendation == "do_not_apply"' "${OUT}/review.json" >/dev/null; then
    echo "::warning::${LINE}"
  else
    echo "::notice::${LINE}"
  fi
else
  warn "Claude review unavailable"
  printf '### 5. Claude review\n\n_Unavailable this run; decide on the plan and OPA results above._\n' > "${OUT}/5-review.md"
fi
summary < "${OUT}/5-review.md"
cat "${OUT}/5-review.md"

if [ -n "${PR_NUMBER:-}" ]; then
  cat "${REVIEW}/1-changed.md" "${REVIEW}/2-deps.md" "${REVIEW}/3-plan.md" "${REVIEW}/4-opa.md" "${OUT}/5-review.md" > "${OUT}/comment.md"
  bash "${PIPELINE_ROOT}/scripts/comment.sh" "${OUT}/comment.md" || warn "could not post the PR comment"
fi
