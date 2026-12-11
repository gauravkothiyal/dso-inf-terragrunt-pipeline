#!/usr/bin/env bash
# changes job: fix the base and head shas every later job works from, and validate chained runs.
# Env: MODE (pr|deploy|dispatch), ACTION, UNITS, PR_BASE_SHA, EVENT_BEFORE, CHAIN_SHA, CHAIN_DEPTH.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"
enable_error_trap

OUT="${RUNNER_TEMP:?}/tg"
mkdir -p "${OUT}"
HEAD_SHA="$(git rev-parse HEAD)"
ART_REGION="$(cfg '.artifacts.region')"
MARKER_KEY="$(expand "$(cfg '.artifacts.marker_key')" "repository=${GITHUB_REPOSITORY//\//-}" "branch=${GITHUB_REF_NAME:-main}")"

# ── chained run: the next wave of a commit an earlier run deployed ───────────
CHAIN_DEPTH="${CHAIN_DEPTH:-0}"
if [ -n "${CHAIN_SHA:-}" ]; then
  [ "${MODE}" = "dispatch" ] && [ "${ACTION}" = "apply" ] || die "chain_sha is only valid on an apply dispatch"
  [ "${HEAD_SHA}" = "${CHAIN_SHA}" ] || die "checked out ${HEAD_SHA}, expected chain sha ${CHAIN_SHA}"
  git fetch -q origin "${GITHUB_REF_NAME}" 2>/dev/null || true
  git merge-base --is-ancestor "${CHAIN_SHA}" "origin/${GITHUB_REF_NAME}" || die "chain sha ${CHAIN_SHA} is not on ${GITHUB_REF_NAME}"
  aws s3 cp "$(chain_ticket_uri "${CHAIN_SHA}")" "${OUT}/ticket.json" --region "${ART_REGION}" --only-show-errors 2>/dev/null \
    || die "no chain ticket for ${CHAIN_SHA}: chained runs are started by the pipeline, not by hand"
  want="$(jq -r '.units | sort | join(" ")' "${OUT}/ticket.json")"
  got="$(tr ', \n' '   ' <<<"${UNITS}" | xargs -n1 | sort | xargs)"
  [ "${want}" = "${got}" ] || die "units do not match the chain ticket (ticket: ${want}; got: ${got})"
  [ "$(jq -r .depth "${OUT}/ticket.json")" = "${CHAIN_DEPTH}" ] || die "chain depth does not match the ticket"
  log_info "chained run ${CHAIN_DEPTH} for ${CHAIN_SHA}: ${got}"
fi

# ── base ─────────────────────────────────────────────────────────────────────
BASE=""
case "${MODE}" in
  pr)
    BASE="${PR_BASE_SHA:?}"
    ;;
  deploy)
    # The marker is the last SHA whose waves all applied, so a cancelled or failed run is picked up by the next one.
    if aws s3 cp "s3://$(cfg '.artifacts.bucket')/${MARKER_KEY}" "${OUT}/marker" --region "${ART_REGION}" --only-show-errors 2>/dev/null; then
      BASE="$(tr -d '[:space:]' < "${OUT}/marker")"
      git merge-base --is-ancestor "${BASE}" "${HEAD_SHA}" 2>/dev/null || { log_warn "marker ${BASE} is not an ancestor of HEAD; using the push range"; BASE=""; }
    fi
    if [ -z "${BASE}" ]; then
      BASE="${EVENT_BEFORE:-}"
      if [ -z "${BASE}" ] || [ "${BASE}" = "0000000000000000000000000000000000000000" ] || ! git cat-file -e "${BASE}^{commit}" 2>/dev/null; then
        # First commit of a repo has no parent: diff against the empty tree, i.e. everything is new.
        BASE="$(git rev-parse -q --verify HEAD~1 || git hash-object -t tree /dev/null)"
      fi
    fi
    ;;
esac
log_info "mode=${MODE} action=${ACTION} base=${BASE:-none} head=${HEAD_SHA}"
set_output head_sha "${HEAD_SHA}"
set_output base_sha "${BASE}"
set_output chain_depth "${CHAIN_DEPTH}"

export BASE_SHA="${BASE}" HEAD_SHA
compute_changes "${OUT}/changes.json"
n_direct="$(jq '.direct_units | length' "${OUT}/changes.json")"
set_output any "$([ "${n_direct}" -gt 0 ] || [ "$(jq '.deleted_units | length' "${OUT}/changes.json")" -gt 0 ] && echo true || echo false)"

{
  echo "### Changes"
  echo ""
  echo "Mode \`${MODE}\` · action \`${ACTION}\` · base \`${BASE:0:12}\` → head \`${HEAD_SHA:0:12}\`$([ -n "${CHAIN_SHA:-}" ] && echo " · chained run ${CHAIN_DEPTH}")"
  echo ""
  echo "${n_direct} unit(s) changed directly; dependents are added by **resolve** after the checks pass."
  jq -r '.direct_units | keys[] | "- `\(.)`"' "${OUT}/changes.json"
  jq -r '.deleted_units[]? | "- deleted: `\(.)`"' "${OUT}/changes.json"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
