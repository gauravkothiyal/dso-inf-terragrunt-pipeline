#!/usr/bin/env bash
# Exchanges the job's GitHub OIDC token for AWS credentials; usage: aws-auth.sh <role-arn> <session-seconds>.
# The role's trust policy is the real gate: it pins repo, GitHub environment and job_workflow_ref (docs/aws-iam).
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"

ROLE="${1:?role arn or control:<plan|pr>}"
DURATION="${2:-3600}"

# control:<kind> = that role in the control account, for jobs that run before any group exists.
if [[ "${ROLE}" == control:* ]]; then
  kind="${ROLE#control:}"
  acct="$(cfg '.control_account')"
  ROLE="$(expand "$(cfg ".roles.${kind}")" "account_id=$(cfg ".accounts[\"${acct}\"].id")")"
fi

if [ "$(cfg '.auth.use_runner_role // false')" = "true" ]; then
  log_warn "auth.use_runner_role is on: using the runner's own credentials, not OIDC. Only for runners without OIDC reachability."
  aws sts get-caller-identity --query Arn --output text
  exit 0
fi

[ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] || die "no OIDC token endpoint: the job needs 'permissions: id-token: write'"

TOKEN="$(curl -fsS -H "Authorization: bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
  "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=sts.amazonaws.com" | jq -r '.value')"
[ -n "${TOKEN}" ] && [ "${TOKEN}" != "null" ] || die "could not mint an OIDC token"
mask "${TOKEN}"

SESSION="tg-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-${GITHUB_JOB:-job}"
CREDS="$(aws sts assume-role-with-web-identity \
  --role-arn "${ROLE}" \
  --role-session-name "${SESSION:0:64}" \
  --web-identity-token "${TOKEN}" \
  --duration-seconds "${DURATION}" \
  --output json)" || die "AssumeRoleWithWebIdentity to ${ROLE} was refused. Check the role's trust policy for this repo, environment and workflow ref."

AK="$(jq -r .Credentials.AccessKeyId <<<"${CREDS}")"
SK="$(jq -r .Credentials.SecretAccessKey <<<"${CREDS}")"
ST="$(jq -r .Credentials.SessionToken <<<"${CREDS}")"
mask "${AK}" "${SK}" "${ST}"
{
  echo "AWS_ACCESS_KEY_ID=${AK}"
  echo "AWS_SECRET_ACCESS_KEY=${SK}"
  echo "AWS_SESSION_TOKEN=${ST}"
} >> "${GITHUB_ENV:?}"
log_info "assumed ${ROLE} as ${SESSION:0:64}"
