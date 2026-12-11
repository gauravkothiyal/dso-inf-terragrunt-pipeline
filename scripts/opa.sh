#!/usr/bin/env bash
# opa job: the platform policy bundle against each unit's plan in one group. Any deny fails the job (and the gate).
# Env: GROUP (matrix JSON), MODE.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
WORK="${OUT}/work"
RES="${OUT}/policy-out"
# The inputs carry the raw plan (decrypted SOPS values): wipe them whatever happens.
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${RES}/units"
GID="$(jq -r .id <<<"${GROUP:?}")"

get_work "${GID}" work "${WORK}" || die "${GID}: plan hand-off missing; did the plan job finish?"

for input in "${WORK}"/inputs/*.json; do
  [ -f "${input}" ] || continue
  unit="$(jq -r .unit.path "${input}")"
  # Full unit path, matching the review dir layout (units/aws/<account>/...).
  mkdir -p "${RES}/units/${unit}"
  bash "${PIPELINE_ROOT}/scripts/policy.sh" "${input}" "${RES}/units/${unit}/policy.json" "${unit}"
done
rm -rf "${WORK}"

find "${RES}/units" -name policy.json -exec cat {} + \
  | jq -s '{deny: (map(.deny) | add // []), warn: (map(.warn) | add // []), exempted: (map(.exempted) | add // [])}' > "${RES}/policy.json"
DENY="$(jq '.deny | length' "${RES}/policy.json")"
WARN="$(jq '.warn | length' "${RES}/policy.json")"

{
  echo "### OPA policy — \`${GID}\`"
  echo ""
  if [ "${DENY}" -gt 0 ]; then
    echo "❌ **${DENY} denial(s), blocking:**"; echo ""
    jq -r '.deny[] | "- `\(.rule)` \(.msg)"' "${RES}/policy.json"; echo ""
  else
    echo "✅ No denials."; echo ""
  fi
  if [ "${WARN}" -gt 0 ]; then
    echo "<details><summary>Warnings (${WARN})</summary>"; echo ""
    jq -r '.warn[] | "- `\(.rule)` \(.msg)"' "${RES}/policy.json"; echo ""; echo "</details>"; echo ""
  fi
  if [ "$(jq '.exempted | length' "${RES}/policy.json")" -gt 0 ]; then
    echo "<details><summary>Exempted ($(jq '.exempted | length' "${RES}/policy.json"))</summary>"; echo ""
    jq -r '.exempted[] | "- `\(.rule)` \(.msg)"' "${RES}/policy.json"; echo ""; echo "</details>"; echo ""
  fi
} > "${RES}/policy.md"
summary_file "${RES}/policy.md"

put_work "${RES}" "${GID}" policy
# Evidence reads OUT/policy.json and OUT/units/**/policy.json.
cp "${RES}/policy.json" "${OUT}/policy.json"; cp -R "${RES}/units" "${OUT}/units"
bash "${PIPELINE_ROOT}/scripts/evidence.sh" policy "${GID}" || log_warn "policy evidence upload failed"

[ "${DENY}" -eq 0 ] || die "${DENY} policy denial(s) in ${GID}"
