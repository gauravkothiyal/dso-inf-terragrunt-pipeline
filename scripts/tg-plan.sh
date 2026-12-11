#!/usr/bin/env bash
# One plan group (account x tier): plan -> digest -> policy -> sealed bundle in S3; stages the review input.
# Env: GROUP (matrix JSON), DETECT_JSON, MODE, ACTION.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
PLANS="${OUT}/plans"
JSONS="${OUT}/plans-json"
UNITS_OUT="${OUT}/units"
mkdir -p "${PLANS}" "${JSONS}" "${UNITS_OUT}"
# Plan JSON holds decrypted SOPS values: it never leaves this job, and self-hosted runners keep their disk.
trap 'rm -rf "${JSONS}" "${OUT}/render-raw.json"' EXIT

printf '%s' "${GROUP:?}" > "${OUT}/group.json"
printf '%s' "${DETECT_JSON:?}" > "${OUT}/detect.json"
if [ -n "${BASE_SHA:-}" ]; then
  git log --format='%h %an: %s%n%b' "${BASE_SHA}..HEAD" 2>/dev/null | head -c 20000 > "${OUT}/commits.txt" || : > "${OUT}/commits.txt"
else
  : > "${OUT}/commits.txt"
fi
GID="$(jq -r .id "${OUT}/group.json")"
IDX="$(jq -r .idx "${OUT}/group.json")"
ACCOUNT="$(jq -r .account "${OUT}/group.json")"
TIER="$(jq -r .tier "${OUT}/group.json")"
WD="${GITHUB_WORKSPACE}/aws/${ACCOUNT}"
mapfile -t UNITS < <(jq -r '.units[]' "${OUT}/group.json")

INCLUDES=()
for u in "${UNITS[@]}"; do INCLUDES+=(--queue-include-dir "${GITHUB_WORKSPACE}/${u}"); done
PLAN_ARGS=(-lock=false -input=false)
[ "${ACTION}" = "destroy" ] && PLAN_ARGS+=(-destroy)

# ── plan ─────────────────────────────────────────────────────────────────────
group_start "terragrunt plan — ${GID} (${#UNITS[@]} unit(s))"
PLAN_RC=0
terragrunt run --all \
  --working-dir "${WD}" \
  --queue-strict-include "${INCLUDES[@]}" \
  --out-dir "${PLANS}" \
  --json-out-dir "${JSONS}" \
  -- plan "${PLAN_ARGS[@]}" || PLAN_RC=$?
group_end
[ "${PLAN_RC}" -eq 0 ] || die "terragrunt plan failed for ${GID} (exit ${PLAN_RC})"

find_one() { find "$1" -type f -name "$2" 2>/dev/null | head -1; }

# ── per unit: digest, rendered config, policy ────────────────────────────────
MANIFEST_UNITS='[]'
ANY_CHANGES=false
for u in "${UNITS[@]}"; do
  rel="${u#aws/${ACCOUNT}/}"
  udir="${UNITS_OUT}/${rel}"
  mkdir -p "${udir}"
  # Verified layout on 1.1.2: <dir>/<path relative to --working-dir>/tfplan.{tfplan,json}.
  pj="${JSONS}/${rel}/tfplan.json"; [ -f "${pj}" ] || pj="$(find_one "${JSONS}/${rel}" 'tfplan.json')"
  pf="${PLANS}/${rel}/tfplan.tfplan"; [ -f "${pf}" ] || pf="$(find_one "${PLANS}/${rel}" 'tfplan.tfplan')"
  [ -n "${pj}" ] && [ -n "${pf}" ] || die "${u}: plan output missing under the out dirs"

  python3 "${PIPELINE_ROOT}/scripts/plan_digest.py" "${pj}" --unit "${u}" --out "${udir}/digest.json"

  # Only source, dependency mock settings and tags survive; render output also carries decrypted inputs.
  if terragrunt render --format json --working-dir "${GITHUB_WORKSPACE}/${u}" > "${OUT}/render-raw.json" 2>/dev/null; then
    jq '{source: (.terraform.source // null),
         dependencies: ((.dependency // {}) | to_entries | map({name: .key, config_path: .value.config_path,
                        mock_allowed: (.value.mock_outputs_allowed_terraform_commands // [])})),
         tags: (.inputs.tags // null)}' "${OUT}/render-raw.json" > "${udir}/config.json"
  else
    log_warn "${u}: terragrunt render failed; unit-config rules (UC*) skipped for this unit"
    echo '{}' > "${udir}/config.json"
  fi
  rm -f "${OUT}/render-raw.json"

  jq -n --arg path "${u}" --arg tier "${TIER}" --slurpfile cfg "${udir}/config.json" --slurpfile plan "${pj}" \
        --arg mode "${MODE}" --arg action "${ACTION}" '{
      kind: "unit",
      unit: {path: $path, tier: $tier, config: $cfg[0]},
      plan: $plan[0],
      context: {mode: $mode, action: $action, destroy: ($action == "destroy")}
    }' > "${JSONS}/${rel//\//_}-input.json"
  bash "${PIPELINE_ROOT}/scripts/policy.sh" "${JSONS}/${rel//\//_}-input.json" "${udir}/policy.json" "${u}"

  changed="$(jq -r 'if .no_changes then "false" else "true" end' "${udir}/digest.json")"
  [ "${changed}" = "true" ] && ANY_CHANGES=true
  MANIFEST_UNITS="$(jq -c --arg u "${u}" --arg rel "${rel}" --arg f "${pf#"${PLANS}/"}" \
      --arg sha "$(sha256sum "${pf}" | awk '{print $1}')" --argjson ch "${changed}" \
      --slurpfile d "${udir}/digest.json" \
      '. + [{unit:$u, rel:$rel, plan_file:$f, plan_sha256:$sha, has_changes:$ch, counts:$d[0].counts}]' <<<"${MANIFEST_UNITS}")"
done

find "${UNITS_OUT}" -name policy.json -exec cat {} + \
  | jq -s '{deny: (map(.deny) | add // []), warn: (map(.warn) | add // []), exempted: (map(.exempted) | add // [])}' > "${OUT}/policy.json"
DENY="$(jq '.deny | length' "${OUT}/policy.json")"

# ── summary ──────────────────────────────────────────────────────────────────
REPORT="${OUT}/report.md"
{
  echo "## Plan — \`${GID}\`"
  echo ""
  echo "| Unit | + | ~ | − | ± replace | Policy |"
  echo "|---|---|---|---|---|---|"
  for u in "${UNITS[@]}"; do
    rel="${u#aws/${ACCOUNT}/}"
    d="${UNITS_OUT}/${rel}/digest.json"; p="${UNITS_OUT}/${rel}/policy.json"
    printf '| `%s` | %s | %s | %s | %s | %s |\n' "${u}" \
      "$(jq .counts.create "${d}")" "$(jq .counts.update "${d}")" "$(jq .counts.delete "${d}")" "$(jq .counts.replace "${d}")" \
      "$(jq -r 'if (.deny|length) > 0 then "❌ \(.deny|length) deny" elif (.warn|length) > 0 then "⚠ \(.warn|length) warn" else "✅" end' "${p}")"
  done
  echo ""
  if [ "${DENY}" -gt 0 ]; then
    echo "**Policy denials (blocking)**"; echo ""
    jq -r '.deny[] | "- `\(.rule)` \(.msg)"' "${OUT}/policy.json"; echo ""
  fi
  if [ "$(jq '.warn | length' "${OUT}/policy.json")" -gt 0 ]; then
    echo "<details><summary>Policy warnings ($(jq '.warn | length' "${OUT}/policy.json"))</summary>"; echo ""
    jq -r '.warn[] | "- `\(.rule)` \(.msg)"' "${OUT}/policy.json"; echo ""; echo "</details>"; echo ""
  fi
  # Dependents are planned against current outputs; if this group changes outputs they need a run after deploy.
  DEPENDENTS="$(jq -r '[.units[] | select(.reasons | index("dependent")) | .path] | join(", ")' "${OUT}/detect.json")"
  if [ -n "${DEPENDENTS}" ]; then
    for u in "${UNITS[@]}"; do
      outs="$(jq -r '.changed_outputs | join(", ")' "${UNITS_OUT}/${u#aws/${ACCOUNT}/}/digest.json")"
      if [ -n "${outs}" ]; then
        echo "> ⚠ \`${u}\` changes outputs (${outs}). Dependents in this run were planned against the current values: ${DEPENDENTS}. After this deploys, re-run them with a dispatch (action \`apply\`)."
        echo ""
      fi
    done
  fi
  echo "<details><summary>Resource changes</summary>"; echo ""
  for u in "${UNITS[@]}"; do
    rel="${u#aws/${ACCOUNT}/}"
    jq -r --arg u "${u}" '.changes[] | "- `\($u)` **\(.action)** `\(.address)`" + (if .replace_paths then " (forced by \(.replace_paths | map(map(tostring) | join(".")) | join(", ")))" else "" end)' "${UNITS_OUT}/${rel}/digest.json" | head -200
  done
  echo ""; echo "</details>"; echo ""
} > "${REPORT}"

# ── stage the Claude review input for the review job ────────────────────────
# Only redacted digests, scrubbed config and policy results leave this job; the raw plan JSON never does.
REVIEW_STAGED=false
if [ "$(cfg '.assessment.enabled')" = "true" ] && cfg '.assessment.run_on[]' | grep -qx "${MODE}" && [ "${ANY_CHANGES}" = "true" ]; then
  rm -rf "${JSONS}"
  REVIEW="${OUT}/review"
  mkdir -p "${REVIEW}/units"
  cp "${OUT}/group.json" "${OUT}/detect.json" "${OUT}/policy.json" "${OUT}/commits.txt" "${REPORT}" "${REVIEW}/"
  # units/<path relative to aws/<account>>/{digest,config,policy}.json, as system.md describes.
  (cd "${UNITS_OUT}" && find . \( -name digest.json -o -name config.json -o -name policy.json \) -exec cp --parents {} "${REVIEW}/units/" \;)
  tar -C "${REVIEW}" -czf "${OUT}/review.tar.gz" .
  aws s3 cp "${OUT}/review.tar.gz" "$(review_input_uri "${GID}")" --region "$(cfg '.artifacts.region')" \
    --sse aws:kms --sse-kms-key-id "$(cfg '.artifacts.kms_key_id')" --only-show-errors
  rm -f "${OUT}/review.tar.gz"
  REVIEW_STAGED=true
  echo "" >> "${REPORT}"
  echo "_Claude review: running in the **review** job; this comment updates when it finishes._" >> "${REPORT}"
fi
summary_file "${REPORT}"

# ── seal the bundle for the deploy job ───────────────────────────────────────
if [ "${MODE}" != "pr" ] && [ "${ACTION}" != "plan" ] && [ "${DENY}" -eq 0 ]; then
  jq -n --arg g "${GID}" --arg sha "$(git rev-parse HEAD)" --argjson units "${MANIFEST_UNITS}" \
        --argjson created "$(date -u +%s)" --arg action "${ACTION}" \
        '{group:$g, head_sha:$sha, action:$action, created_epoch:$created, units:$units}' > "${PLANS}/manifest.json"
  for u in "${UNITS[@]}"; do
    lock="${GITHUB_WORKSPACE}/${u}/.terraform.lock.hcl"
    rel="${u#aws/${ACCOUNT}/}"
    if [ -f "${lock}" ]; then mkdir -p "${PLANS}/locks/${rel}"; cp "${lock}" "${PLANS}/locks/${rel}/"; fi
  done
  BUNDLE="${OUT}/${GID}.tar.gz"
  tar -C "${PLANS}" -czf "${BUNDLE}" .
  SHA="$(sha256sum "${BUNDLE}" | awk '{print $1}')"
  KEY="$(expand "$(cfg '.artifacts.plans_prefix')" "repository=${GITHUB_REPOSITORY//\//-}" "run_id=${GITHUB_RUN_ID}")/${GID}.tar.gz"
  aws s3 cp "${BUNDLE}" "s3://$(cfg '.artifacts.bucket')/${KEY}" --region "$(cfg '.artifacts.region')" \
    --sse aws:kms --sse-kms-key-id "$(cfg '.artifacts.kms_key_id')" --only-show-errors
  rm -f "${BUNDLE}"
  # Indexed outputs survive matrix collapse; the deploy job checks the bundle against this value.
  set_output "h${IDX}" "${SHA}"
  set_output "c${IDX}" "${ANY_CHANGES}"
  log_info "sealed ${GID}: sha256 ${SHA}"
fi

# Plan-phase evidence goes to S3 even for PRs, so audits see what was proposed as well as what shipped.
bash "${PIPELINE_ROOT}/scripts/evidence.sh" plan "${GID}" || log_warn "plan evidence upload failed"

if [ "${MODE}" = "pr" ] && [ -n "${PR_NUMBER:-}" ]; then
  bash "${PIPELINE_ROOT}/scripts/pr-comment.sh" "${PR_NUMBER}" "tg-pipeline:${GID}" "${REPORT}" || log_warn "could not post the PR comment"
fi

[ "${DENY}" -eq 0 ] || die "${DENY} policy denial(s) in ${GID}"
