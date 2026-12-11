#!/usr/bin/env bash
# Step 3: terragrunt plan for the units from step 2, one run --all per account folder.
# Raw plans stay in $OUT/plans*; Claude only ever sees the redacted digest of each.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
PLANS="${OUT}/plans"; JSONS="${OUT}/plans-json"
mkdir -p "${PLANS}" "${JSONS}" "${OUT}/opa-inputs"

if [ ! -s "${OUT}/plan-units.txt" ]; then
  echo "planned=false" >> "${GITHUB_OUTPUT}"
  echo "Nothing to plan."
  exit 0
fi

for acct in $(cut -d/ -f2 "${OUT}/plan-units.txt" | sort -u); do
  INCLUDES=()
  for u in $(grep "^aws/${acct}/" "${OUT}/plan-units.txt"); do INCLUDES+=(--queue-include-dir "${GITHUB_WORKSPACE}/${u}"); done
  echo "::group::terragrunt plan aws/${acct} (${#INCLUDES[@]} unit(s))"
  terragrunt run --all --working-dir "${GITHUB_WORKSPACE}/aws/${acct}" --queue-strict-include "${INCLUDES[@]}" \
    --out-dir "${PLANS}/${acct}" --json-out-dir "${JSONS}/${acct}" \
    -- plan -lock=false -input=false || die "terragrunt plan failed in aws/${acct}"
  echo "::endgroup::"
done

HAS_CHANGES=false
{
  echo "### 3. Plan"
  echo ""
  echo "| Unit | + | ~ | − | replace |"
  echo "|---|---|---|---|---|"
} > "${OUT}/3-plan.md"
for u in $(cat "${OUT}/plan-units.txt"); do
  acct="$(cut -d/ -f2 <<<"${u}")"; rel="${u#aws/${acct}/}"
  pj="${JSONS}/${acct}/${rel}/tfplan.json"
  [ -f "${pj}" ] || die "${u}: no plan output at ${pj}"
  mkdir -p "${REVIEW}/units/${u}"
  python3 "${PIPELINE_ROOT}/scripts/plan_digest.py" "${pj}" --unit "${u}" --out "${REVIEW}/units/${u}/digest.json"

  # Module source, dependency mock settings and tags, for the OPA unit rules; the rest of render can hold secrets.
  terragrunt render --format json --working-dir "${u}" 2>/dev/null \
    | jq '{source: (.terraform.source // null),
           dependencies: ((.dependency // {}) | to_entries | map({name: .key, config_path: .value.config_path,
                          mock_allowed: (.value.mock_outputs_allowed_terraform_commands // [])})),
           tags: (.inputs.tags // null)}' > "${REVIEW}/units/${u}/config.json" \
    || echo '{}' > "${REVIEW}/units/${u}/config.json"

  jq -n --arg path "${u}" --arg tier "$(tier_of "${u}")" --slurpfile cfg "${REVIEW}/units/${u}/config.json" \
        --slurpfile plan "${pj}" \
        '{unit: {path: $path, tier: $tier, config: $cfg[0]}, plan: $plan[0], context: {destroy: false}}' \
    > "${OUT}/opa-inputs/${u//\//_}.json"

  d="${REVIEW}/units/${u}/digest.json"
  jq -e '.no_changes' "${d}" >/dev/null || HAS_CHANGES=true
  printf '| `%s` | %s | %s | %s | %s |\n' "${u}" "$(jq .counts.create "${d}")" "$(jq .counts.update "${d}")" \
    "$(jq .counts.delete "${d}")" "$(jq .counts.replace "${d}")" >> "${OUT}/3-plan.md"
done
{
  echo ""
  echo "<details><summary>Resource changes</summary>"
  echo ""
  for u in $(cat "${OUT}/plan-units.txt"); do
    jq -r --arg u "${u}" '.changes[] | "- `\($u)` **\(.action)** `\(.address)`"
      + (if .replace_paths then " (forced by \(.replace_paths | map(map(tostring) | join(".")) | join(", ")))" else "" end)' \
      "${REVIEW}/units/${u}/digest.json"
  done
  echo ""
  echo "</details>"
  echo ""
} >> "${OUT}/3-plan.md"
summary < "${OUT}/3-plan.md"
cat "${OUT}/3-plan.md"

# Plans for the apply job: the saved plan files plus the provider lock files they were made with.
if [ "${HAS_CHANGES}" = "true" ] && [ "${GITHUB_EVENT_NAME}" = "push" ]; then
  find aws -name .terraform.lock.hcl -not -path '*/.terragrunt-cache/*' > "${OUT}/locks.txt"
  for u in $(cat "${OUT}/plan-units.txt"); do
    jq -e '.no_changes' "${REVIEW}/units/${u}/digest.json" >/dev/null || echo "${u}"
  done > "${PLANS}/units.txt"
  tar -czf .tg-plans.tgz -C "${OUT}" plans -C "${GITHUB_WORKSPACE}" -T "${OUT}/locks.txt"
fi
rm -rf "${JSONS}"
echo "planned=true" >> "${GITHUB_OUTPUT}"
echo "has_changes=${HAS_CHANGES}" >> "${GITHUB_OUTPUT}"
