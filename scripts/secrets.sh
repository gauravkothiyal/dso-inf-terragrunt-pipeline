#!/usr/bin/env bash
# secrets job: gitleaks over the commits in this change; SOPS-encrypted files are expected to look random.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"

if [ -z "${BASE_SHA:-}" ]; then
  log_info "dispatch run: no new commits to scan"; summary "### secrets"$'\n\n'"No new commits to scan."; exit 0
fi
command -v gitleaks >/dev/null || die "gitleaks is not in this image"

REPORT="${RUNNER_TEMP:?}/gitleaks.json"
RANGE="${BASE_SHA}..${HEAD_SHA:?}"
# An empty-tree base (first commit) is not a commit, so scan the whole history instead.
git cat-file -e "${BASE_SHA}^{commit}" 2>/dev/null || RANGE="${HEAD_SHA}"
CFG=()
[ -f "${PIPELINE_ROOT}/config/gitleaks.toml" ] && CFG=(--config "${PIPELINE_ROOT}/config/gitleaks.toml")
RC=0
gitleaks git --no-banner --redact --log-opts="${RANGE}" "${CFG[@]}" --report-format json --report-path "${REPORT}" . || RC=$?

N="$(jq 'length' "${REPORT}" 2>/dev/null || echo 0)"
{
  echo "### secrets"
  echo ""
  if [ "${RC}" -eq 0 ]; then
    echo "✅ No secrets found in \`${RANGE}\`."
  else
    echo "❌ ${N} possible secret(s) (values redacted):"
    jq -r '.[] | "- `\(.RuleID)` in `\(.File)`:\(.StartLine) (commit \(.Commit[0:12]))"' "${REPORT}" 2>/dev/null | head -50
  fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
rm -f "${REPORT}"
[ "${RC}" -eq 0 ] || die "gitleaks found ${N} possible secret(s)"
