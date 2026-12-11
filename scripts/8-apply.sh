#!/usr/bin/env bash
# Apply: runs the exact plans saved by the plan job, after the tg-protected approval.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
STAGE="${OUT}/bundle"
mkdir -p "${STAGE}"
tar -xzf .tg-plans.tgz -C "${STAGE}"
rm -f .tg-plans.tgz
# Provider lock files from plan time, so init picks the same provider builds the plans were made with.
(cd "${STAGE}" && find aws -name .terraform.lock.hcl 2>/dev/null) | while read -r l; do cp "${STAGE}/${l}" "${l}"; done

PLANS="${STAGE}/plans"
[ -s "${PLANS}/units.txt" ] || { echo "No unit has changes."; exit 0; }
RC=0
for acct in $(cut -d/ -f2 "${PLANS}/units.txt" | sort -u); do
  INCLUDES=()
  for u in $(grep "^aws/${acct}/" "${PLANS}/units.txt"); do INCLUDES+=(--queue-include-dir "${GITHUB_WORKSPACE}/${u}"); done
  echo "::group::terragrunt apply aws/${acct} (${#INCLUDES[@]} unit(s))"
  terragrunt run --all --working-dir "${GITHUB_WORKSPACE}/aws/${acct}" --queue-strict-include "${INCLUDES[@]}" \
    --out-dir "${PLANS}/${acct}" -- apply -input=false || RC=$?
  echo "::endgroup::"
done

{
  echo "### Apply"
  echo ""
  if [ "${RC}" -eq 0 ]; then echo "✅ Applied:"; else echo "❌ terragrunt exited ${RC}; state may be partly updated. Push a fix or re-run for a fresh plan."; fi
  echo ""
  sed 's/.*/- `&`/' "${PLANS}/units.txt"
} | summary
[ "${RC}" -eq 0 ] || die "apply failed"
echo "Applied $(wc -l < "${PLANS}/units.txt") unit(s)."
