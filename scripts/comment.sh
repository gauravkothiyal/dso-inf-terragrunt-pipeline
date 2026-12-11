#!/usr/bin/env bash
# One PR comment, updated in place on every run. Usage: comment.sh <markdown-file>
set -euo pipefail
MARKER="<!-- terragrunt-pipeline -->"
API="${GITHUB_API_URL:?}/repos/${GITHUB_REPOSITORY:?}"
H=(-H "Authorization: Bearer ${GITHUB_TOKEN:?}" -H "Accept: application/vnd.github+json")
BODY="$(printf '%s\n## Terragrunt\n\n%s\n\n_Run: %s/%s/actions/runs/%s_' "${MARKER}" "$(head -c 60000 "$1")" \
  "${GITHUB_SERVER_URL}" "${GITHUB_REPOSITORY}" "${GITHUB_RUN_ID}")"
PAYLOAD="$(jq -n --arg b "${BODY}" '{body: $b}')"
ID="$(curl -fsS "${H[@]}" "${API}/issues/${PR_NUMBER:?}/comments?per_page=100" \
  | jq -r --arg m "${MARKER}" '[.[] | select(.body | startswith($m))][0].id // empty')"
if [ -n "${ID}" ]; then
  curl -fsS -X PATCH "${H[@]}" "${API}/issues/comments/${ID}" -d "${PAYLOAD}" >/dev/null
else
  curl -fsS -X POST "${H[@]}" "${API}/issues/${PR_NUMBER}/comments" -d "${PAYLOAD}" >/dev/null
fi
