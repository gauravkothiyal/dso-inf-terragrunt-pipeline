#!/usr/bin/env bash
# detect job: diff -> preflight policy (before any terragrunt parse runs code) -> dependency graph -> waves.
# Env: MODE (pr|deploy|dispatch), ACTION, UNITS, INCLUDE_DEPENDENTS, PR_BASE_SHA, EVENT_BEFORE.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
mkdir -p "${OUT}"
HEAD_SHA="$(git rev-parse HEAD)"
REPO_SLUG="${GITHUB_REPOSITORY//\//-}"
BRANCH="${GITHUB_REF_NAME:-main}"
ART_BUCKET="$(cfg '.artifacts.bucket')"
ART_REGION="$(cfg '.artifacts.region')"
MARKER_KEY="$(expand "$(cfg '.artifacts.marker_key')" "repository=${REPO_SLUG}" "branch=${BRANCH}")"

# ── base ─────────────────────────────────────────────────────────────────────
BASE=""
case "${MODE}" in
  pr)
    BASE="${PR_BASE_SHA:?}"
    ;;
  deploy)
    # The marker is the last SHA whose waves all applied, so a cancelled or failed run is picked up by the next one.
    if aws s3 cp "s3://${ART_BUCKET}/${MARKER_KEY}" "${OUT}/marker" --region "${ART_REGION}" --only-show-errors 2>/dev/null; then
      BASE="$(tr -d '[:space:]' < "${OUT}/marker")"
      git merge-base --is-ancestor "${BASE}" "${HEAD_SHA}" 2>/dev/null || { log_warn "marker ${BASE} is not an ancestor of HEAD; using the push range"; BASE=""; }
    fi
    if [ -z "${BASE}" ]; then
      BASE="${EVENT_BEFORE:-}"
      if [ -z "${BASE}" ] || [ "${BASE}" = "0000000000000000000000000000000000000000" ] || ! git cat-file -e "${BASE}^{commit}" 2>/dev/null; then
        # First commit of a repo has no parent: diff against the empty tree, i.e. everything is new.
        BASE="$(git rev-parse -q --verify HEAD~1 || git hash-object -t tree /dev/null)"
      fi
    fi
    ;;
esac
log_info "mode=${MODE} action=${ACTION} base=${BASE:-none} head=${HEAD_SHA}"
set_output head_sha "${HEAD_SHA}"
set_output base_sha "${BASE}"

# ── changes ──────────────────────────────────────────────────────────────────
python3 "${PIPELINE_ROOT}/scripts/detect.py" changes --mode "${MODE}" --base "${BASE}" --head "${HEAD_SHA}" \
  --units "${UNITS:-}" --config "${PIPELINE_CONFIG}" --out "${OUT}/changes.json" || CHANGES_RC=$?
[ "${CHANGES_RC:-0}" -eq 0 ] || die "change detection failed"
[ -n "${BASE}" ] && git log --format='%h %an: %s%n%b' "${BASE}..${HEAD_SHA}" > "${OUT}/commits.txt" 2>/dev/null || : > "${OUT}/commits.txt"

# Deleted units: does their state still hold resources? Unknown counts as yes (fail closed).
DELETED_JSON='[]'
while IFS= read -r unit; do
  [ -n "${unit}" ] || continue
  IFS=/ read -r _ acct region env module <<<"${unit}"
  bucket="$(expand "$(cfg '.state.bucket')" "account=${acct}")"
  if [ "${region}" = "_global" ]; then tpl="$(cfg '.state.key_global')"; else tpl="$(cfg '.state.key_regional')"; fi
  key="$(expand "${tpl}" "region=${region}" "environment=${env}" "module=${module}")"
  has=true
  if aws s3 cp "s3://${bucket}/${key}" "${OUT}/deleted.tfstate" --region "$(cfg '.state.region')" --only-show-errors 2>/dev/null; then
    [ "$(jq '[.resources[]? | select(.mode=="managed")] | length' "${OUT}/deleted.tfstate")" -gt 0 ] || has=false
  elif ! aws s3api head-bucket --bucket "${bucket}" --region "$(cfg '.state.region')" 2>/dev/null; then
    log_warn "cannot read ${bucket}; treating ${unit} as still holding resources"
  else
    has=false
  fi
  rm -f "${OUT}/deleted.tfstate"
  DELETED_JSON="$(jq -c --arg u "${unit}" --arg k "${key}" --argjson h "${has}" '. + [{unit:$u, state_key:$k, state_has_resources:$h}]' <<<"${DELETED_JSON}")"
done < <(jq -r '.deleted_units[]' "${OUT}/changes.json")

# ── preflight policy ─────────────────────────────────────────────────────────
# Runs on file contents only: `terragrunt dag graph` below evaluates locals, so run_cmd would already execute there.
jq --argjson deleted "${DELETED_JSON}" --arg mode "${MODE}" --arg action "${ACTION}" --arg actor "${GITHUB_ACTOR:-}" '{
  kind: "change",
  change: {files: .files, deleted_units: $deleted, renamed_units: .renamed_units, platform_files: .platform_files},
  context: {mode: $mode, action: $action, actor: $actor, destroy: ($action == "destroy")}
}' "${OUT}/changes.json" > "${OUT}/preflight-input.json"

"${PIPELINE_ROOT}/scripts/policy.sh" "${OUT}/preflight-input.json" "${OUT}/preflight.json" "preflight"
PREFLIGHT_DENY="$(jq '.deny | length' "${OUT}/preflight.json")"
if [ "${PREFLIGHT_DENY}" -gt 0 ]; then
  die "preflight policy denied ${PREFLIGHT_DENY} finding(s); nothing was parsed or planned"
fi

# ── dependency graph ─────────────────────────────────────────────────────────
GRAPH="${OUT}/graph.dot"
: > "${GRAPH}"
if [ "$(jq '.direct_units | length' "${OUT}/changes.json")" -gt 0 ]; then
  group_start "terragrunt dag graph"
  # Verified on 1.1.2: node paths are relative to --working-dir and edges point unit -> dependency.
  # One graph per account folder (~60s for aws/veritext), prefixed so every node is relative to aws/.
  for acct_dir in "${GITHUB_WORKSPACE}"/aws/*/; do
    acct="$(basename "${acct_dir}")"
    jq -e --arg a "${acct}" '.accounts[$a]' "${PIPELINE_CONFIG}" >/dev/null || continue
    if terragrunt dag graph --working-dir "${acct_dir}" > "${OUT}/graph-${acct}.dot" 2> "${OUT}/graph.err"; then
      sed -E "s#\"([^\"/][^\"]*)\"#\"${acct}/\1\"#g" "${OUT}/graph-${acct}.dot" >> "${GRAPH}"
    else
      log_warn "terragrunt dag graph failed for ${acct}; falling back to regex dependency reading"
      tail -20 "${OUT}/graph.err" || true
      : > "${GRAPH}"
      break
    fi
  done
  group_end
fi

DEP_FLAG=()
[ "${INCLUDE_DEPENDENTS:-true}" = "true" ] && DEP_FLAG=(--include-dependents)
python3 "${PIPELINE_ROOT}/scripts/detect.py" plan --mode "${MODE}" --action "${ACTION}" \
  --changes "${OUT}/changes.json" --graph "${GRAPH}" --graph-root aws "${DEP_FLAG[@]}" \
  --config "${PIPELINE_CONFIG}" --out "${OUT}/detect.json" --github-output "${GITHUB_OUTPUT:-/dev/null}" || PLAN_RC=$?

set_output detect_json "$(jq -c 'del(.shared_files)' "${OUT}/detect.json")"

# ── summary ──────────────────────────────────────────────────────────────────
{
  echo "### Change detection"
  echo ""
  echo "Mode \`${MODE}\` · action \`${ACTION}\` · base \`${BASE:0:12}\` → head \`${HEAD_SHA:0:12}\` · $(jq '.units | length' "${OUT}/detect.json") unit(s)"
  echo ""
  if [ "$(jq '.units | length' "${OUT}/detect.json")" -gt 0 ]; then
    echo "| Wave | Tier | Unit | Why |"
    echo "|---|---|---|---|"
    jq -r '.units | sort_by(.wave, .tier, .path)[] | "| \(.wave) | \(.tier) | `\(.path)` | \(.reasons | join(", ")) |"' "${OUT}/detect.json"
  fi
  jq -r '.platform_change | if . then "\n> ⚠ Platform files changed: every unit in this run is in the platform tier." else empty end' "${OUT}/detect.json"
  jq -r '.warnings[]? | "\n> ⚠ \(.)"' "${OUT}/detect.json"
  jq -r '.errors[]? | "\n> ❌ \(.)"' "${OUT}/detect.json"
  if [ "$(jq '.warn | length' "${OUT}/preflight.json")" -gt 0 ]; then
    echo ""; echo "**Preflight warnings**"; echo ""
    jq -r '.warn[] | "- `\(.rule)` \(.msg)"' "${OUT}/preflight.json"
  fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

[ "${PLAN_RC:-0}" -eq 0 ] || die "unit selection failed; see the errors above"
