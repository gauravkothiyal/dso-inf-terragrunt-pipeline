# Shared by every step. Working files live in $OUT on the runner and die with it.
set -euo pipefail
OUT="${RUNNER_TEMP:?}/tg"
REVIEW="${OUT}/review"   # everything Claude may read besides the repo; never holds raw plans
mkdir -p "${OUT}" "${REVIEW}"
cd "${GITHUB_WORKSPACE:?}"

warn() { echo "::warning::$*"; }
die() { echo "::error::$*"; exit 1; }
summary() { cat >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; }

# Every unit in the repo: a folder under aws/ with a terragrunt.hcl.
all_units() { find aws -name terragrunt.hcl -not -path '*/.terragrunt-cache/*' -exec dirname {} \; | sort; }

# prod/nonprod/devops/global units are "protected" for the OPA rules that are stricter there.
tier_of() { case "/$1/" in */prod/*|*/nonprod/*|*/devops/*|*/global/*) echo protected ;; *) echo selfserve ;; esac; }
