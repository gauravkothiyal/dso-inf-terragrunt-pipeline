#!/usr/bin/env bash
# Step 4: the platform OPA rules on each unit's plan. Writes results; `--verdict` fails the job on any deny.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
P="${PIPELINE_ROOT}/policies"

if [ "${1:-}" = "--verdict" ]; then
  N="$(jq '[.[].deny[]] | length' "${REVIEW}/policy.json")"
  [ "${N}" -eq 0 ] || die "OPA denied ${N} finding(s); see the plan job summary"
  exit 0
fi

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
rm -rf "${OUT}/opa-inputs" "${OUT}/opa-raw.json"   # they hold raw plan JSON

{
  echo "### 4. OPA"
  echo ""
  D="$(jq '[.[].deny[]] | length' "${REVIEW}/policy.json")"; W="$(jq '[.[].warn[]] | length' "${REVIEW}/policy.json")"
  if [ "${D}" -eq 0 ]; then echo "✅ No denials, ${W} warning(s)."; else echo "❌ ${D} denial(s), ${W} warning(s)."; fi
  echo ""
  jq -r '.[] | .unit as $u | (.deny[] | "- ❌ `\($u)` **\(.rule)** \(.msg)"), (.warn[] | "- ⚠️ `\($u)` \(.rule) \(.msg)")' "${REVIEW}/policy.json"
  echo ""
} > "${OUT}/4-opa.md"
summary < "${OUT}/4-opa.md"
cat "${OUT}/4-opa.md"

# Everything the review job needs, redacted: digests, unit configs, OPA results, the step reports.
cp "${OUT}"/1-changed.md "${OUT}"/2-deps.md "${OUT}"/3-plan.md "${OUT}"/4-opa.md "${REVIEW}/"
tar -czf .tg-review.tgz -C "${OUT}" review
