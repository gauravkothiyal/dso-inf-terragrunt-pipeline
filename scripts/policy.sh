#!/usr/bin/env bash
# Evaluates the platform policy bundle; usage: policy.sh <input.json> <result.json> <label>.
# Result: {"deny":[...], "warn":[...], "exempted":[...]}; an evaluation that fails is a deny, never a pass.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"

INPUT="${1:?}"; RESULT="${2:?}"; LABEL="${3:-policy}"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# Only the config the rules read; never the whole file.
jq '{pipeline: {
      policy: .policy, required_tags: .required_tags, required_unit_tags: .required_unit_tags,
      allowed_regions: .allowed_regions, allowed_module_sources: .allowed_module_sources,
      stateful_types: .stateful_types, limits: .limits,
      allowed_terraform: .toolchain.allowed_terraform}}' "${PIPELINE_CONFIG}" > "${WORK}/pipeline.json"

ARGS=(eval --format json
      --data "${PIPELINE_ROOT}/policies/platform"
      --data "${PIPELINE_ROOT}/policies/exceptions/exceptions.json"
      --data "${WORK}/pipeline.json"
      --input "${INPUT}")

# Consumer rules are additive: each file must live under package platform.custom.<name>, so it cannot
# redefine findings, exceptions or the decision (a Rego module can only define rules in its own package).
CUSTOM="$(cfg '.custom_policy_dir // ""')"
if [ -n "${CUSTOM}" ] && [ -d "${GITHUB_WORKSPACE:-.}/${CUSTOM}" ]; then
  while IFS= read -r f; do
    pkg="$(grep -m1 -E '^package[[:space:]]' "${f}" | awk '{print $2}')"
    case "${pkg}" in
      platform.custom.*) ;;
      *) die "${f}: consumer policy must declare 'package platform.custom.<name>', found '${pkg}'" ;;
    esac
    case "${f}" in *_test.rego) continue ;; esac
    ARGS+=(--data "${f}")
  done < <(find "${GITHUB_WORKSPACE:-.}/${CUSTOM}" -name '*.rego' -type f | sort)
fi

if ! opa "${ARGS[@]}" 'data.platform.decision.result' > "${WORK}/raw.json" 2> "${WORK}/err.txt"; then
  log_error "${LABEL}: OPA could not evaluate the bundle:"
  sed 's/^/    | /' "${WORK}/err.txt" >&2
  jq -n --arg e "$(cat "${WORK}/err.txt")" '{deny:[{rule:"POLICY_ERROR", severity:"critical", msg:("policy evaluation failed: " + $e)}], warn:[], exempted:[]}' > "${RESULT}"
  exit 0
fi

if ! jq -e '.result[0].expressions[0].value | has("deny")' "${WORK}/raw.json" >/dev/null 2>&1; then
  jq -n '{deny:[{rule:"POLICY_ERROR", severity:"critical", msg:"policy bundle returned no decision (undefined result); treating as deny"}], warn:[], exempted:[]}' > "${RESULT}"
  exit 0
fi
jq '.result[0].expressions[0].value' "${WORK}/raw.json" > "${RESULT}"

D="$(jq '.deny | length' "${RESULT}")"; W="$(jq '.warn | length' "${RESULT}")"; E="$(jq '.exempted | length' "${RESULT}")"
log_info "${LABEL}: ${D} deny, ${W} warn, ${E} exempted"
jq -r '.deny[] | "::error::[\(.rule)] \(.msg)"' "${RESULT}"
jq -r '.warn[] | "::warning::[\(.rule)] \(.msg)"' "${RESULT}"
