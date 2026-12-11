#!/usr/bin/env bash
# Runs Claude Code headless and read-only. Usage: run.sh <system.md> <schema.json> <prompt> <out.json>
# Exit 0 with the structured answer in <out.json>, or exit 1 with the reason on stderr.
set -euo pipefail
SYSTEM="$1"; SCHEMA="$2"; PROMPT="$3"; OUT_JSON="$4"
TMP="${RUNNER_TEMP:?}/tg/claude"
mkdir -p "${TMP}"

command -v claude >/dev/null || { echo "claude is not in the image" >&2; exit 1; }
# The image's managed settings deny Bash, edits, web, plan files, state and secrets; refuse to run without them.
[ -f /etc/claude-code/managed-settings.json ] || { echo "managed settings missing" >&2; exit 1; }
mkdir -p /etc/claude-code/managed-settings.d
# Files the secret scan flagged are denied too, so their values never reach the model.
FLAGGED="$(jq -c --arg ws "${GITHUB_WORKSPACE}" '[.[] | select(.file != "") | "Read(/" + $ws + "/" + .file + ")"] | unique' \
  "${RUNNER_TEMP}/tg/review/secrets.json" 2>/dev/null || echo '[]')"
jq -n --arg ws "${GITHUB_WORKSPACE}" --arg tg "${RUNNER_TEMP}/tg/review" --argjson deny "${FLAGGED}" \
  '{permissions: {allow: [("Read(/" + $ws + "/**)"), ("Read(/" + $tg + "/**)"), "Glob", "Grep"], deny: $deny}}' \
  > /etc/claude-code/managed-settings.d/50-scope.json

# Grep could still print a flagged file's lines, so those files leave the checkout while Claude runs.
QUAR="${TMP}/quarantine"
restore() { [ -d "${QUAR}" ] && (cd "${QUAR}" && find . -type f) | while read -r f; do mv "${QUAR}/${f}" "${GITHUB_WORKSPACE}/${f}"; done; rm -rf "${QUAR}"; }
trap restore EXIT
jq -r '.[] | select(.file != "") | .file' "${RUNNER_TEMP}/tg/review/secrets.json" 2>/dev/null | sort -u | while read -r f; do
  [ -f "${GITHUB_WORKSPACE}/${f}" ] || continue
  mkdir -p "${QUAR}/$(dirname "${f}")" && mv "${GITHUB_WORKSPACE}/${f}" "${QUAR}/${f}"
done

KEY="$(aws secretsmanager get-secret-value --secret-id "${CLAUDE_KEY_SECRET:?}" --query SecretString --output text)" \
  || { echo "cannot read ${CLAUDE_KEY_SECRET} from Secrets Manager" >&2; exit 1; }
case "${KEY}" in '{'*) KEY="$(jq -r '.api_key // .ANTHROPIC_API_KEY' <<<"${KEY}")" ;; esac
echo "::add-mask::${KEY}"

# --safe-mode, not --bare: --bare drops Grep and Glob; safe mode ignores the repo's CLAUDE.md, hooks and plugins.
RC=0
ANTHROPIC_API_KEY="${KEY}" ANTHROPIC_DEFAULT_HAIKU_MODEL="${CLAUDE_MODEL:?}" timeout 10m claude -p "${PROMPT}" \
  --safe-mode \
  --model "${CLAUDE_MODEL}" \
  --tools "Read,Grep,Glob" \
  --permission-mode dontAsk \
  --permission-prompts none \
  --add-dir "${RUNNER_TEMP}/tg/review" \
  --append-system-prompt-file "${SYSTEM}" \
  --json-schema "$(cat "${SCHEMA}")" \
  --max-turns 25 \
  --max-budget-usd 2 \
  --no-session-persistence \
  --output-format json > "${TMP}/raw.json" 2> "${TMP}/stderr.txt" || RC=$?

if ! jq -e '.is_error == false and (.structured_output | type == "object")' "${TMP}/raw.json" >/dev/null 2>&1; then
  echo "claude exited ${RC}: $(jq -r '.subtype // empty' "${TMP}/raw.json" 2>/dev/null) $(tail -c 300 "${TMP}/stderr.txt" | tr '\n' ' ')" >&2
  exit 1
fi
jq '.structured_output + {turns: .num_turns, cost_usd: .total_cost_usd}' "${TMP}/raw.json" > "${OUT_JSON}"
echo "Claude: $(jq -r .turns "${OUT_JSON}") turns, ~\$$(jq -r '.cost_usd // 0 | . * 100 | round / 100' "${OUT_JSON}")"
