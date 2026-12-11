#!/usr/bin/env bash
# Creates or updates one PR comment per marker; usage: pr-comment.sh <pr-number> <marker> <markdown-file>.
set -euo pipefail
PR="${1:?}"; MARKER="${2:?}"; FILE="${3:?}"
API="${GITHUB_API_URL:?}/repos/${GITHUB_REPOSITORY:?}"
H=(-H "Authorization: Bearer ${GITHUB_TOKEN:?}" -H "Accept: application/vnd.github+json")

BODY="$(printf '<!-- %s -->\n%s\n\n_Run: %s/%s/actions/runs/%s_' "${MARKER}" "$(head -c 60000 "${FILE}")" \
  "${GITHUB_SERVER_URL}" "${GITHUB_REPOSITORY}" "${GITHUB_RUN_ID}")"
PAYLOAD="$(jq -n --arg b "${BODY}" '{body: $b}')"

ID="$(curl -fsS "${H[@]}" "${API}/issues/${PR}/comments?per_page=100" \
  | jq -r --arg m "<!-- ${MARKER} -->" '[.[] | select(.body | startswith($m))][0].id // empty')"
if [ -n "${ID}" ]; then
  curl -fsS -X PATCH "${H[@]}" "${API}/issues/comments/${ID}" -d "${PAYLOAD}" >/dev/null
else
  curl -fsS -X POST "${H[@]}" "${API}/issues/${PR}/comments" -d "${PAYLOAD}" >/dev/null
fi
