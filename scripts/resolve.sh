#!/usr/bin/env bash
# resolve job: dependency graph -> dependents, tiers, waves. This run plans wave 0; later waves go to chained runs.
# Runs only after preflight passed, because `terragrunt dag graph` evaluates the HCL.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
mkdir -p "${OUT}"
compute_changes "${OUT}/changes.json"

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
PLAN_RC=0
python3 "${PIPELINE_ROOT}/scripts/detect.py" plan --mode "${MODE}" --action "${ACTION}" \
  --changes "${OUT}/changes.json" --graph "${GRAPH}" --graph-root aws "${DEP_FLAG[@]}" \
  --config "${PIPELINE_CONFIG}" --out "${OUT}/detect.json" --github-output "${GITHUB_OUTPUT:-/dev/null}" || PLAN_RC=$?

set_output detect_json "$(jq -c 'del(.shared_files)' "${OUT}/detect.json")"
NEXT="$(jq -r '[.units[] | select(.wave > 0) | .path] | sort | join(" ")' "${OUT}/detect.json")"
set_output next_units "${NEXT}"

{
  echo "### resolve"
  echo ""
  echo "$(jq '.units | length' "${OUT}/detect.json") unit(s) after dependents · this run plans wave 0"
  if [ "$(jq '.units | length' "${OUT}/detect.json")" -gt 0 ]; then
    echo ""
    echo "| Wave | Tier | Unit | Why |"
    echo "|---|---|---|---|"
    jq -r '.units | sort_by(.wave, .tier, .path)[] | "| \(.wave) | \(.tier) | `\(.path)` | \(.reasons | join(", ")) |"' "${OUT}/detect.json"
  fi
  [ -n "${NEXT}" ] && printf '\n> Waves after 0 deploy in a chained run started once this one has deployed: %s\n' "${NEXT}"
  jq -r '.platform_change | if . then "\n> ⚠ Platform files changed: every unit in this run is in the platform tier." else empty end' "${OUT}/detect.json"
  jq -r '.warnings[]? | "\n> ⚠ \(.)"' "${OUT}/detect.json"
  jq -r '.errors[]? | "\n> ❌ \(.)"' "${OUT}/detect.json"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

[ "${PLAN_RC}" -eq 0 ] || die "unit selection failed; see the errors above"
