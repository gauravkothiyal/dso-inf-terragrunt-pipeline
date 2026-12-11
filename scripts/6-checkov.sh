#!/usr/bin/env bash
# Step 6: checkov's terraform_plan checks on each unit's plan. Report-only: findings go to the review and the PR,
# they don't fail the job.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"

echo '[]' > "${REVIEW}/checkov.json"
for input in "${OUT}"/opa-inputs/*.json; do
  u="$(jq -r .unit.path "${input}")"
  jq '.plan' "${input}" > "${OUT}/tfplan.json"
  if checkov -f "${OUT}/tfplan.json" --framework terraform_plan --output json --quiet --compact --soft-fail \
       > "${OUT}/checkov-raw.json" 2> "${OUT}/checkov.err"; then
    # One framework gives an object, several give a list; no findings can give an empty result.
    jq --arg u "${u}" '[ (if type == "array" then .[] else . end) | .results.failed_checks[]?
        | {unit: $u, id: .check_id, name: .check_name, resource: .resource} ]' \
      "${OUT}/checkov-raw.json" > "${OUT}/c.json" 2>/dev/null || echo '[]' > "${OUT}/c.json"
  else
    warn "checkov failed on ${u}: $(tail -c 300 "${OUT}/checkov.err" | tr '\n' ' ')"
    echo '[]' > "${OUT}/c.json"
  fi
  jq -s 'add' "${REVIEW}/checkov.json" "${OUT}/c.json" > "${OUT}/m.json" && mv "${OUT}/m.json" "${REVIEW}/checkov.json"
done
# The OPA inputs and checkov's copy hold raw plan JSON; nothing after this step needs them.
rm -rf "${OUT}/opa-inputs" "${OUT}/tfplan.json" "${OUT}/checkov-raw.json"

{
  echo "### 6. checkov (report only)"
  echo ""
  N="$(jq length "${REVIEW}/checkov.json")"
  if [ "${N}" -eq 0 ]; then
    echo "✅ No failed checks."
  else
    echo "${N} failed check(s):"
    echo ""
    echo "<details><summary>Show</summary>"
    echo ""
    jq -r '.[] | "- `\(.unit | split("/") | .[-2:] | join("/"))` \(.id) \(.name) (`\(.resource)`)"' "${REVIEW}/checkov.json"
    echo ""
    echo "</details>"
  fi
  echo ""
} > "${OUT}/6-checkov.md"
summary < "${OUT}/6-checkov.md"
cat "${OUT}/6-checkov.md"
