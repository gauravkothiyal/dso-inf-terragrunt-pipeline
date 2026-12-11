#!/usr/bin/env bash
# Step 2: gitleaks and trufflehog over this change's commits. Records findings without the secret values;
# verdict.sh fails the job if there are any.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
BASE="$(cat "${OUT}/base")"

# gitleaks: exit 1 means leaks found; anything else non-zero is a broken scan, which counts as a finding.
RC=0
gitleaks git --no-banner --redact --log-opts="${BASE}..HEAD" --config "${PIPELINE_ROOT}/config/gitleaks.toml" \
  --report-format json --report-path "${OUT}/gitleaks.json" . > "${OUT}/gitleaks.log" 2>&1 || RC=$?
if [ "${RC}" -le 1 ] && [ -s "${OUT}/gitleaks.json" ]; then
  jq '[.[] | {tool: "gitleaks", rule: .RuleID, file: .File, line: .StartLine, commit: (.Commit[0:7]), verified: null}]' \
    "${OUT}/gitleaks.json" > "${OUT}/s1.json"
elif [ "${RC}" -le 1 ]; then
  echo '[]' > "${OUT}/s1.json"
else
  tail -5 "${OUT}/gitleaks.log"
  jq -n '[{tool: "gitleaks", rule: "SCAN_FAILED", file: "", line: 0, commit: "", verified: null}]' > "${OUT}/s1.json"
fi

# trufflehog: verified and unverifiable secrets; JSON lines carry the raw value, so only metadata is kept.
if trufflehog git "file://${GITHUB_WORKSPACE}" --since-commit "${BASE}" --branch HEAD \
     --results=verified,unknown --json --no-update > "${OUT}/trufflehog.jsonl" 2> "${OUT}/trufflehog.log"; then
  jq -s '[.[] | select(.DetectorName) | {tool: "trufflehog", rule: .DetectorName,
          file: (.SourceMetadata.Data.Git.file // ""), line: (.SourceMetadata.Data.Git.line // 0),
          commit: ((.SourceMetadata.Data.Git.commit // "")[0:7]), verified: .Verified}]' \
    "${OUT}/trufflehog.jsonl" > "${OUT}/s2.json"
else
  tail -5 "${OUT}/trufflehog.log"
  jq -n '[{tool: "trufflehog", rule: "SCAN_FAILED", file: "", line: 0, commit: "", verified: null}]' > "${OUT}/s2.json"
fi
rm -f "${OUT}/trufflehog.jsonl" "${OUT}/gitleaks.json"

jq -s 'add' "${OUT}/s1.json" "${OUT}/s2.json" > "${REVIEW}/secrets.json"
jq -r '.[] | "::error file=\(.file),line=\(.line)::\(.tool) \(.rule)\(if .verified then " (verified live)" else "" end)"' "${REVIEW}/secrets.json"
{
  echo "### 2. Secret scan (gitleaks, trufflehog)"
  echo ""
  N="$(jq length "${REVIEW}/secrets.json")"
  if [ "${N}" -eq 0 ]; then
    echo "✅ No secrets in this change's commits."
  else
    echo "❌ ${N} finding(s). Rotate the secret: removing it in a later commit leaves it in git history."
    echo ""
    jq -r '.[] | "- **\(.tool)** \(.rule) `\(.file):\(.line)` (\(.commit))\(if .verified then " **verified live**" else "" end)"' "${REVIEW}/secrets.json"
  fi
  echo ""
} > "${OUT}/2-secrets.md"
summary < "${OUT}/2-secrets.md"
cat "${OUT}/2-secrets.md"
