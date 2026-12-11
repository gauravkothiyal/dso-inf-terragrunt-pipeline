#!/usr/bin/env bash
# Deploy job for one group: fetch the sealed bundle, check it against the plan job's digest, run the saved plans.
# Env: GROUP (matrix JSON), EXPECTED_SHA (needs.plan.outputs.h<idx>).
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
PLANS="${OUT}/plans"
mkdir -p "${PLANS}"
trap 'rm -rf "${PLANS}"' EXIT

printf '%s' "${GROUP:?}" > "${OUT}/group.json"
GID="$(jq -r .id "${OUT}/group.json")"
ACCOUNT="$(jq -r .account "${OUT}/group.json")"
WD="${GITHUB_WORKSPACE}/aws/${ACCOUNT}"
[ -n "${EXPECTED_SHA:-}" ] || die "no sealed-bundle digest from the plan job for ${GID}; refusing to run"

KEY="$(expand "$(cfg '.artifacts.plans_prefix')" "repository=${GITHUB_REPOSITORY//\//-}" "run_id=${GITHUB_RUN_ID}")/${GID}.tar.gz"
BUNDLE="${OUT}/${GID}.tar.gz"
aws s3 cp "s3://$(cfg '.artifacts.bucket')/${KEY}" "${BUNDLE}" --region "$(cfg '.artifacts.region')" --only-show-errors
GOT="$(sha256sum "${BUNDLE}" | awk '{print $1}')"
[ "${GOT}" = "${EXPECTED_SHA}" ] || die "bundle digest ${GOT} does not match the reviewed plan ${EXPECTED_SHA}; refusing to run"
tar -C "${PLANS}" -xzf "${BUNDLE}"
rm -f "${BUNDLE}"

M="${PLANS}/manifest.json"
[ "$(jq -r .group "${M}")" = "${GID}" ] || die "bundle is for $(jq -r .group "${M}"), not ${GID}"
[ "$(jq -r .head_sha "${M}")" = "$(git rev-parse HEAD)" ] || die "bundle was planned at $(jq -r .head_sha "${M}"), checkout is $(git rev-parse HEAD)"
AGE_H=$(( ($(date -u +%s) - $(jq -r .created_epoch "${M}")) / 3600 ))
MAX_H="$(cfg '.limits.max_plan_age_hours')"
[ "${AGE_H}" -le "${MAX_H}" ] || die "plan is ${AGE_H}h old (limit ${MAX_H}h). Re-run the workflow for a fresh plan."

# Every saved plan file must be byte-identical to what was recorded when it was planned.
while IFS=$'\t' read -r f sha; do
  [ "$(sha256sum "${PLANS}/${f}" | awk '{print $1}')" = "${sha}" ] || die "plan file ${f} does not match its recorded digest"
done < <(jq -r '.units[] | [.plan_file, .plan_sha256] | @tsv' "${M}")

# Provider locks from plan time, so init cannot pick a different provider build than the plan used.
if [ -d "${PLANS}/locks" ]; then
  (cd "${PLANS}/locks" && find . -name .terraform.lock.hcl) | while read -r l; do
    cp "${PLANS}/locks/${l}" "${WD}/${l}"
  done
fi

mapfile -t UNITS < <(jq -r '.units[] | select(.has_changes) | .unit' "${M}")
if [ "${#UNITS[@]}" -eq 0 ]; then
  log_notice "${GID}: nothing to change"
  exit 0
fi
INCLUDES=()
for u in "${UNITS[@]}"; do INCLUDES+=(--queue-include-dir "${GITHUB_WORKSPACE}/${u}"); done

group_start "terragrunt — ${GID} (${#UNITS[@]} unit(s))"
RC=0
terragrunt run --all \
  --working-dir "${WD}" \
  --queue-strict-include "${INCLUDES[@]}" \
  --out-dir "${PLANS}" \
  -- apply -input=false || RC=$?
group_end

APPROVERS="$(bash "${PIPELINE_ROOT}/scripts/approvers.sh" 2>/dev/null || echo '[]')"
printf '%s' "${APPROVERS}" > "${OUT}/approvers.json"
cp "${M}" "${OUT}/manifest.json"
bash "${PIPELINE_ROOT}/scripts/evidence.sh" deploy "${GID}" "${RC}" || log_warn "deploy evidence upload failed"

{
  echo "## Deploy — \`${GID}\`"
  echo ""
  if [ "${RC}" -eq 0 ]; then echo "✅ ${#UNITS[@]} unit(s) updated."; else echo "❌ terragrunt exited ${RC}. State may be partly updated; re-run for a fresh plan, never re-use this one."; fi
  echo ""
  echo "Approved by: $(jq -r 'map(.user) | join(", ") | if . == "" then "no reviewer required for this tier" else . end' <<<"${APPROVERS}")"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

[ "${RC}" -eq 0 ] || die "deploy failed for ${GID}"
