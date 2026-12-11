#!/usr/bin/env bash
# Packs what the review job needs, all redacted: digests, unit configs, OPA, checkov and secret-scan results,
# and every step's report. Raw plans never go in.
source "${PIPELINE_ROOT:?}/scripts/lib.sh"
for f in "${OUT}"/[1-6]-*.md; do [ -f "${f}" ] && cp "${f}" "${REVIEW}/"; done
tar -czf .tg-review.tgz -C "${OUT}" review
