#!/usr/bin/env bash
# Prints the run's environment approvals as JSON: [{"user","state","environments","comment"}].
set -euo pipefail
curl -fsS -H "Authorization: Bearer ${GITHUB_TOKEN:?}" -H "Accept: application/vnd.github+json" \
  "${GITHUB_API_URL:?}/repos/${GITHUB_REPOSITORY:?}/actions/runs/${GITHUB_RUN_ID:?}/approvals" \
  | jq -c 'map({user: .user.login, state: .state, environments: [.environments[].name], comment: .comment})'
