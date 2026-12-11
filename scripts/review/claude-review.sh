#!/usr/bin/env bash
# Headless Claude Code review of one plan group, read-only, inside the platform image.
# Usage: claude-review.sh <review-dir> <out.json> <out.md>. Never fails the job unless block_on is reached (exit 3).
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"

REVIEW_DIR="${1:?}"; OUT_JSON="${2:?}"; OUT_MD="${3:?}"
HERE="${PIPELINE_ROOT}/scripts/review"
GID="$(jq -r .id "${REVIEW_DIR}/group.json")"

unavailable() {
  log_warn "Claude review unavailable for ${GID}: $1"
  jq -n --arg e "$1" --arg g "${GID}" '{error:$e, group:$g}' > "${OUT_JSON}"
  printf '### Claude review — `%s`\n\n_Unavailable: %s. Approve on the plan and policy results alone._\n' "${GID}" "$1" > "${OUT_MD}"
  exit 0
}

skipped() {
  log_info "Claude review skipped for ${GID}: $1"
  jq -n --arg r "$1" --arg g "${GID}" '{skipped:$r, group:$g}' > "${OUT_JSON}"
  printf '### Claude review — `%s`\n\n_Not run: %s. Policy checks applied as usual._\n' "${GID}" "$1" > "${OUT_MD}"
  exit 0
}

DECISION="$(python3 "${HERE}/should-review.py" "${REVIEW_DIR}" --config "${PIPELINE_CONFIG}")"
KEY="$(jq -r .cache_key <<<"${DECISION}")"
[ "$(jq -r .review <<<"${DECISION}")" = "true" ] || skipped "$(jq -r .reason <<<"${DECISION}")"

CACHE_URI="s3://$(cfg '.artifacts.bucket')/$(expand "$(cfg '.artifacts.reviews_prefix')" "repository=${GITHUB_REPOSITORY//\//-}")/${KEY}.json"
if [ "$(cfg '.assessment.cache')" = "true" ] && aws s3 cp "${CACHE_URI}" "${OUT_JSON}" --region "$(cfg '.artifacts.region')" --only-show-errors 2>/dev/null; then
  jq --arg g "${GID}" '. + {group:$g, cached:true}' "${OUT_JSON}" > "${OUT_JSON}.tmp" && mv "${OUT_JSON}.tmp" "${OUT_JSON}"
  python3 "${HERE}/render.py" "${OUT_JSON}" > "${OUT_MD}"
  log_info "Claude review for ${GID} reused from cache (${KEY:0:12}); same plan was already reviewed"
  CACHED=1
fi

command -v claude >/dev/null || unavailable "claude is not in this image"
[ -f /etc/claude-code/managed-settings.json ] || unavailable "managed settings missing; refusing to run an unrestricted agent"

# Reads are allowed in exactly two trees; the image's deny list (plans, state, secrets, /proc, .git) still wins.
mkdir -p /etc/claude-code/managed-settings.d
jq -n --arg ws "/${GITHUB_WORKSPACE#/}" --arg rv "/${REVIEW_DIR#/}" '{permissions: {allow: [
  ("Read(/" + $ws + "/**)"), ("Read(/" + $rv + "/**)"), "Glob", "Grep"]}}' \
  > /etc/claude-code/managed-settings.d/50-review-scope.json

PROVIDER="$(cfg '.assessment.provider')"
TIER="$(jq -r .tier "${REVIEW_DIR}/group.json")"
export ANTHROPIC_MODEL="$(jq -r --arg p "${PROVIDER}" --arg t "${TIER}" '.assessment.models[$p][$t] // .assessment.models[$p].protected' "${PIPELINE_CONFIG}")"
case "${PROVIDER}" in
  bedrock)
    export CLAUDE_CODE_USE_BEDROCK=1
    export AWS_REGION="$(cfg '.assessment.region')"
    ;;
  anthropic)
    # Read at run time with the plan role; masked, never written to disk, and /proc is denied to the agent.
    API_KEY="$(aws secretsmanager get-secret-value --secret-id "$(cfg '.assessment.api_key_secret_id')" \
      --region "$(cfg '.assessment.region')" --query SecretString --output text 2>/dev/null)" \
      || unavailable "cannot read the Claude API key from Secrets Manager"
    case "${API_KEY}" in '{'*) API_KEY="$(jq -r '.api_key // .ANTHROPIC_API_KEY' <<<"${API_KEY}")" ;; esac
    mask "${API_KEY}"
    export ANTHROPIC_API_KEY="${API_KEY}"
    unset API_KEY
    ;;
  *) unavailable "assessment.provider must be bedrock or anthropic" ;;
esac
# Background tasks use the same model, so only one model needs Bedrock access.
export ANTHROPIC_DEFAULT_HAIKU_MODEL="${ANTHROPIC_MODEL}"

PROMPT="Review plan group ${GID}. The review files are in ${REVIEW_DIR} (REVIEW_DIR in your instructions). \
Start with group.json and policy.json, then each unit's digest.json, then follow the HCL and dependencies as needed. \
Return the assessment in the required structure, listing every file you read in files_read."

if [ -z "${CACHED:-}" ]; then
RAW="${REVIEW_DIR}/claude-result.json"
RC=0
( cd "${GITHUB_WORKSPACE}" && timeout "$(cfg '.assessment.timeout_minutes')m" claude -p "${PROMPT}" \
    --bare \
    --model "${ANTHROPIC_MODEL}" \
    --tools "Read,Grep,Glob" \
    --permission-mode dontAsk \
    --permission-prompts none \
    --add-dir "${REVIEW_DIR}" \
    --append-system-prompt-file "${HERE}/system.md" \
    --json-schema "$(cat "${HERE}/schema.json")" \
    --max-turns "$(cfg '.assessment.max_turns')" \
    --max-budget-usd "$(cfg '.assessment.max_budget_usd')" \
    --no-session-persistence \
    --output-format json ) > "${RAW}" 2> "${REVIEW_DIR}/claude-stderr.txt" || RC=$?

[ -s "${RAW}" ] || unavailable "claude exited ${RC} with no output ($(tail -c 300 "${REVIEW_DIR}/claude-stderr.txt" | tr '\n' ' '))"
if ! jq -e '.is_error == false and .subtype == "success" and (.structured_output | type == "object")' "${RAW}" >/dev/null 2>&1; then
  unavailable "run ended as $(jq -r '.subtype // "unknown"' "${RAW}" 2>/dev/null)$(jq -r 'if .errors then ": " + (.errors | join("; ")) else "" end' "${RAW}" 2>/dev/null)"
fi

jq --arg g "${GID}" '.structured_output + {group:$g, model:(.modelUsage // {} | keys | join(",")),
    turns:.num_turns, cost_usd_estimate:.total_cost_usd, denied_tool_calls:(.permission_denials // [] | length)}' \
  "${RAW}" > "${OUT_JSON}"
python3 "${HERE}/render.py" "${OUT_JSON}" > "${OUT_MD}"
[ "$(cfg '.assessment.cache')" = "true" ] && aws s3 cp "${OUT_JSON}" "${CACHE_URI}" --region "$(cfg '.artifacts.region')" \
  --sse aws:kms --sse-kms-key-id "$(cfg '.artifacts.kms_key_id')" --only-show-errors || true
fi

RISK="$(jq -r .risk "${OUT_JSON}")"
log_info "Claude review ${GID}: risk=${RISK} recommendation=$(jq -r .recommendation "${OUT_JSON}") turns=$(jq -r .turns "${OUT_JSON}") denied=$(jq -r .denied_tool_calls "${OUT_JSON}")"
BLOCK="$(cfg '.assessment.block_on')"
order() { case "$1" in low) echo 0;; medium) echo 1;; high) echo 2;; critical) echo 3;; *) echo 9;; esac; }
if [ "${BLOCK}" != "none" ] && [ "$(order "${RISK}")" -ge "$(order "${BLOCK}")" ]; then
  log_error "Claude rated ${GID} ${RISK}; assessment.block_on=${BLOCK} stops this run"
  exit 3
fi
