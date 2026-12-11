#!/usr/bin/env bash
# Writes an audit record to the evidence bucket; usage: evidence.sh plan|policy|checkov|review|deploy|run <group-id> [rc].
# Only redacted material goes in (digests, policy results, assessment, manifest, approvals); never plan files.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"

PHASE="${1:?}"; GID="${2:?}"; RC="${3:-0}"
OUT="${RUNNER_TEMP:?}/tg"
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT

copy() { [ -f "$1" ] && cp "$1" "${STAGE}/$2"; return 0; }
copy "${OUT}/policy.json" policy.json
copy "${OUT}/assessment.json" assessment.json
copy "${OUT}/manifest.json" manifest.json
copy "${OUT}/approvers.json" approvers.json
copy "${OUT}/detect.json" detect.json
copy "${OUT}/preflight.json" preflight.json
copy "${OUT}/checkov.json" checkov.json
if [ -d "${OUT}/units" ]; then
  mkdir -p "${STAGE}/units"
  (cd "${OUT}/units" && find . \( -name digest.json -o -name policy.json -o -name config.json \) -print0 | xargs -0 -I{} cp --parents {} "${STAGE}/units/" 2>/dev/null) || true
fi

jq -n \
  --arg phase "${PHASE}" --arg group "${GID}" --argjson rc "${RC}" \
  --arg repo "${GITHUB_REPOSITORY:-}" --arg run_id "${GITHUB_RUN_ID:-}" --arg attempt "${GITHUB_RUN_ATTEMPT:-}" \
  --arg sha "$(git rev-parse HEAD 2>/dev/null || echo unknown)" --arg ref "${GITHUB_REF:-}" \
  --arg actor "${GITHUB_ACTOR:-}" --arg triggering_actor "${GITHUB_TRIGGERING_ACTOR:-}" --arg event "${GITHUB_EVENT_NAME:-}" \
  --arg workflow_ref "${GITHUB_WORKFLOW_REF:-}" --arg runner "${RUNNER_NAME:-}" \
  --arg tf "${TF_VERSION:-}" --arg tg "${TG_VERSION:-}" \
  --arg identity "$(aws sts get-caller-identity --query Arn --output text 2>/dev/null || echo unknown)" \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{schema: 1, phase: $phase, group: $group, exit_code: $rc, recorded_at: $at,
    run: {repository: $repo, id: $run_id, attempt: $attempt, sha: $sha, ref: $ref, event: $event,
          actor: $actor, triggering_actor: $triggering_actor, workflow_ref: $workflow_ref, runner: $runner},
    aws_identity: $identity, toolchain: {terraform: $tf, terragrunt: $tg}}' > "${STAGE}/record.json"

(cd "${STAGE}" && find . -type f ! -name SHA256SUMS -exec sha256sum {} + > SHA256SUMS)

PREFIX="$(expand "$(cfg '.artifacts.evidence_prefix')" "repository=${GITHUB_REPOSITORY//\//-}" "run_id=${GITHUB_RUN_ID}")"
aws s3 cp "${STAGE}" "s3://$(cfg '.artifacts.bucket')/${PREFIX}/${GITHUB_RUN_ATTEMPT:-1}/${PHASE}/${GID}/" --recursive \
  --region "$(cfg '.artifacts.region')" --sse aws:kms --sse-kms-key-id "$(cfg '.artifacts.kms_key_id')" --only-show-errors
log_info "evidence: s3://$(cfg '.artifacts.bucket')/${PREFIX}/${GITHUB_RUN_ATTEMPT:-1}/${PHASE}/${GID}/"
