#!/usr/bin/env bash
# Step 5: the platform OPA rules on each unit's plan. Records results; verdict.sh fails the job on a deny.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
P="${PIPELINE_ROOT}/policies"

echo '[]' > "${REVIEW}/policy.json"
for input in "${OUT}"/opa-inputs/*.json; do
  u="$(jq -r .unit.path "${input}")"
  if opa eval --format json --data "${P}/platform" --data "${P}/exceptions/exceptions.json" \
       --data "${PIPELINE_ROOT}/config/policy-data.json" --input "${input}" 'data.platform.decision.result' \
       > "${OUT}/opa-raw.json" 2> "${OUT}/opa-err.txt" \
     && jq -e '.result[0].expressions[0].value | has("deny")' "${OUT}/opa-raw.json" >/dev/null; then
    jq --arg u "${u}" '.result[0].expressions[0].value | {unit: $u, deny, warn}' "${OUT}/opa-raw.json" > "${OUT}/opa-unit.json"
  else
    # A policy that can't be evaluated is a deny, never a pass.
    jq -n --arg u "${u}" --arg e "$(cat "${OUT}/opa-err.txt")" \
      '{unit: $u, deny: [{rule: "POLICY_ERROR", severity: "critical", msg: ("OPA could not evaluate: " + $e)}], warn: []}' > "${OUT}/opa-unit.json"
  fi
  jq -r '.deny[] | "::error::[\(.rule)] \(.msg)"' "${OUT}/opa-unit.json"
  jq -r '.warn[] | "::warning::[\(.rule)] \(.msg)"' "${OUT}/opa-unit.json"
  jq -s '.[0] + [.[1]]' "${REVIEW}/policy.json" "${OUT}/opa-unit.json" > "${OUT}/p.json" && mv "${OUT}/p.json" "${REVIEW}/policy.json"
done
rm -f "${OUT}/opa-raw.json"

{
  echo "### 5. OPA"
  echo ""
  D="$(jq '[.[].deny[]] | length' "${REVIEW}/policy.json")"; W="$(jq '[.[].warn[]] | length' "${REVIEW}/policy.json")"
  if [ "${D}" -eq 0 ]; then echo "✅ No denials, ${W} warning(s)."; else echo "❌ ${D} denial(s), ${W} warning(s)."; fi
  echo ""
  jq -r '.[] | .unit as $u | (.deny[] | "- ❌ `\($u)` **\(.rule)** \(.msg)"), (.warn[] | "- ⚠️ `\($u)` \(.rule) \(.msg)")' "${REVIEW}/policy.json"
  echo ""
} > "${OUT}/5-opa.md"
summary < "${OUT}/5-opa.md"
cat "${OUT}/5-opa.md"
