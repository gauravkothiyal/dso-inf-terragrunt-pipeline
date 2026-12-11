#!/usr/bin/env bash
# fmt job: changed .hcl files must be terragrunt-formatted and changed .tf files terraform-formatted.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
source "${PIPELINE_ROOT}/scripts/lib/changes.sh"

mapfile -t FILES < <(changed_files | grep -E '\.(hcl|tf)$' || true)
[ "${#FILES[@]}" -gt 0 ] || { log_info "no changed .hcl/.tf files"; summary "### fmt"$'\n\n'"Nothing to check."; exit 0; }

BAD=()
for f in "${FILES[@]}"; do
  [ -f "${f}" ] || continue
  case "${f}" in
    *.hcl) terragrunt hcl fmt --check --diff --file="${f}" || BAD+=("${f}") ;;
    *.tf) terraform fmt -check -diff "${f}" || BAD+=("${f}") ;;
  esac
done

{
  echo "### fmt"
  echo ""
  if [ "${#BAD[@]}" -eq 0 ]; then
    echo "✅ ${#FILES[@]} changed file(s) formatted."
  else
    echo "❌ Not formatted (run \`terragrunt hcl fmt\` / \`terraform fmt\` locally):"
    printf -- '- `%s`\n' "${BAD[@]}"
  fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
[ "${#BAD[@]}" -eq 0 ] || die "${#BAD[@]} file(s) need formatting"
