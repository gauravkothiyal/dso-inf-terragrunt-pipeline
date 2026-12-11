#!/usr/bin/env bash
# Installs the toolchain into $RUNNER_TOOL_CACHE/tg-pipeline/bin, verifying every download against its published checksum.
# Versions: terraform/terragrunt/sops from the consumer's mise.toml [tools] only (never its [env] or [tasks]); opa from platform config.
set -euo pipefail
source "${PIPELINE_ROOT:?}/scripts/lib/log.sh"
enable_error_trap

MISE_TOML="${1:-mise.toml}"
BIN="${RUNNER_TOOL_CACHE:-${HOME}/.cache}/tg-pipeline/bin"
mkdir -p "${BIN}"
echo "${BIN}" >> "${GITHUB_PATH:-/dev/null}"
export PATH="${BIN}:${PATH}"

case "$(uname -m)" in x86_64|amd64) ARCH=amd64 ;; aarch64|arm64) ARCH=arm64 ;; *) die "unsupported arch $(uname -m)" ;; esac

# Reads `tool = "version"` from the [tools] table without executing anything from mise.toml.
tool_version() {
  python3 - "${MISE_TOML}" "$1" <<'PY'
import re, sys
path, tool = sys.argv[1], sys.argv[2]
section, found = None, ""
for line in open(path, encoding="utf-8"):
    line = line.split("#", 1)[0].strip()
    m = re.match(r"^\[(.+)\]$", line)
    if m:
        section = m.group(1).strip()
        continue
    if section == "tools":
        m = re.match(r'^"?([A-Za-z0-9_:/.-]+)"?\s*=\s*"([^"]+)"', line)
        if m and m.group(1).split(":")[-1].split("/")[-1] == tool:
            found = m.group(2)
print(found)
PY
}

fetch() { curl -fsSL --retry 3 --proto '=https' -o "$2" "$1"; }

verify() {  # file, sums-file, name-in-sums
  local want got
  want="$(grep -E "[ *]$3\$" "$2" | awk '{print $1}' | head -1)"
  [ -n "${want}" ] || die "no checksum for $3"
  got="$(sha256sum "$1" | awk '{print $1}')"
  [ "${want}" = "${got}" ] || die "checksum mismatch for $3"
}

# have <binary> <expected-version-text> <version-args...>
have() {
  local bin="$1" want="$2"; shift 2
  command -v "${bin}" >/dev/null 2>&1 && "${bin}" "$@" 2>/dev/null | grep -qF "${want}"
}

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

TF="$(tool_version terraform)"; TG="$(tool_version terragrunt)"; SOPS="$(tool_version sops)"
OPA="$(cfg '.toolchain.pinned.opa')"
[ -n "${TF}" ] && [ -n "${TG}" ] || die "${MISE_TOML} must pin terraform and terragrunt under [tools]"

# Fail here, before init, rather than let a newer CLI rewrite terraform_version in shared state.
jq -e --arg v "${TF}" '.toolchain.allowed_terraform | index($v)' "${PIPELINE_CONFIG}" >/dev/null \
  || die "terraform ${TF} from ${MISE_TOML} is not in the platform allowlist $(cfg '.toolchain.allowed_terraform | join(",")')"

if ! have terraform "Terraform v${TF}" version; then
  z="terraform_${TF}_linux_${ARCH}.zip"
  fetch "https://releases.hashicorp.com/terraform/${TF}/${z}" "${TMP}/${z}"
  fetch "https://releases.hashicorp.com/terraform/${TF}/terraform_${TF}_SHA256SUMS" "${TMP}/tf.sums"
  verify "${TMP}/${z}" "${TMP}/tf.sums" "${z}"
  unzip -o -q "${TMP}/${z}" terraform -d "${BIN}"
fi

if ! have terragrunt "${TG#v}" --version; then
  b="terragrunt_linux_${ARCH}"
  fetch "https://github.com/gruntwork-io/terragrunt/releases/download/v${TG#v}/${b}" "${TMP}/${b}"
  fetch "https://github.com/gruntwork-io/terragrunt/releases/download/v${TG#v}/SHA256SUMS" "${TMP}/tg.sums"
  verify "${TMP}/${b}" "${TMP}/tg.sums" "${b}"
  install -m 0755 "${TMP}/${b}" "${BIN}/terragrunt"
fi

if [ -n "${SOPS}" ] && ! have sops "${SOPS#v}" --version; then
  b="sops-v${SOPS#v}.linux.${ARCH}"
  fetch "https://github.com/getsops/sops/releases/download/v${SOPS#v}/${b}" "${TMP}/${b}"
  fetch "https://github.com/getsops/sops/releases/download/v${SOPS#v}/sops-v${SOPS#v}.checksums.txt" "${TMP}/sops.sums"
  verify "${TMP}/${b}" "${TMP}/sops.sums" "${b}"
  install -m 0755 "${TMP}/${b}" "${BIN}/sops"
fi

if ! have opa "${OPA}" version; then
  b="opa_linux_${ARCH}_static"
  fetch "https://github.com/open-policy-agent/opa/releases/download/v${OPA}/${b}" "${TMP}/${b}"
  fetch "https://github.com/open-policy-agent/opa/releases/download/v${OPA}/${b}.sha256" "${TMP}/opa.sums"
  verify "${TMP}/${b}" "${TMP}/opa.sums" "${b}"
  install -m 0755 "${TMP}/${b}" "${BIN}/opa"
fi

command -v aws >/dev/null || die "aws cli v2 must be on the runner image"
command -v jq >/dev/null || die "jq must be on the runner image"

{
  echo "TF_VERSION=${TF}"
  echo "TG_VERSION=${TG#v}"
  # Same behaviour the repo sets through mise, set here so mise.toml [env] is never read.
  echo "TG_PROVIDER_CACHE=1"
  echo "TG_DEPENDENCY_FETCH_OUTPUT_FROM_STATE=true"
  echo "TG_NON_INTERACTIVE=true"
  echo "TF_IN_AUTOMATION=1"
  echo "TF_INPUT=0"
} >> "${GITHUB_ENV:-/dev/null}"

log_info "terraform $(terraform version -json | jq -r .terraform_version), terragrunt ${TG#v}, sops ${SOPS:-none}, opa ${OPA}"
