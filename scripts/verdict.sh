#!/usr/bin/env bash
# The plan check's result: red on any OPA deny or secret finding. checkov is report-only.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
FAIL=0
S="$(jq length "${REVIEW}/secrets.json" 2>/dev/null || echo 0)"
D="$(jq '[.[].deny[]] | length' "${REVIEW}/policy.json" 2>/dev/null || echo 0)"
[ "${S}" -eq 0 ] || { echo "::error::${S} secret finding(s); see step 2"; FAIL=1; }
[ "${D}" -eq 0 ] || { echo "::error::OPA denied ${D} finding(s); see step 5"; FAIL=1; }
[ "${FAIL}" -eq 0 ] && echo "No secrets, no OPA denials."
exit "${FAIL}"
