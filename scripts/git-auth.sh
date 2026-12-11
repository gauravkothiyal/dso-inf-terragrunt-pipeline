#!/usr/bin/env bash
# Gives git read access to the module repositories for this job, from a Secrets Manager secret (no repo secret).
# module_auth.kind: token (read-only machine-user token) or ssh_key (read-only deploy key).
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"

SECRET="$(cfg '.module_auth.secret_id // ""')"
[ -n "${SECRET}" ] || { log_warn "module_auth.secret_id is empty; git@ module sources will fail to download"; exit 0; }
HOST="$(cfg '.module_auth.host')"
KIND="$(cfg '.module_auth.kind')"

VALUE="$(aws secretsmanager get-secret-value --secret-id "${SECRET}" --region "$(cfg '.module_auth.region')" \
  --query SecretString --output text)" || die "cannot read ${SECRET}; the job's role needs secretsmanager:GetSecretValue on it"
case "${VALUE}" in '{'*) VALUE="$(jq -r '.token // .private_key' <<<"${VALUE}")" ;; esac
[ -n "${VALUE}" ] && [ "${VALUE}" != "null" ] || die "${SECRET} is empty or has no token/private_key field"

case "${KIND}" in
  token)
    mask "${VALUE}"
    # Rewrites every git@host: source to authenticated HTTPS, so the HCL keeps its usual source strings.
    git config --global "url.https://x-access-token:${VALUE}@${HOST}/.insteadOf" "git@${HOST}:"
    git config --global --add "url.https://x-access-token:${VALUE}@${HOST}/.insteadOf" "ssh://git@${HOST}/"
    ;;
  ssh_key)
    install -d -m 700 "${HOME}/.ssh"
    printf '%s\n' "${VALUE}" > "${HOME}/.ssh/modules_key"; chmod 600 "${HOME}/.ssh/modules_key"
    ssh-keyscan -H "${HOST}" >> "${HOME}/.ssh/known_hosts" 2>/dev/null
    printf 'Host %s\n  IdentityFile %s/.ssh/modules_key\n  IdentitiesOnly yes\n' "${HOST}" "${HOME}" >> "${HOME}/.ssh/config"
    ;;
  *) die "module_auth.kind must be token or ssh_key" ;;
esac
unset VALUE
log_info "module access configured for ${HOST} (${KIND})"
