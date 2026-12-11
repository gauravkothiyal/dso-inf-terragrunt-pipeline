# shellcheck shell=bash
# Logging helpers shared by every pipeline script; source, don't execute.
[ -n "${_TG_LOG_SH:-}" ] && return 0
_TG_LOG_SH=1

log_info()   { printf '%s\n' "$*"; }
log_warn()   { printf '::warning::%s\n' "$*"; }
log_error()  { printf '::error::%s\n' "$*"; }
log_notice() { printf '::notice::%s\n' "$*"; }
die()        { log_error "$*"; exit 1; }

group_start() { printf '::group::%s\n' "$*"; }
group_end()   { printf '::endgroup::\n'; }

mask() { local v; for v in "$@"; do [ -n "${v}" ] && printf '::add-mask::%s\n' "${v}"; done; }

set_output() { [ -n "${GITHUB_OUTPUT:-}" ] && printf '%s=%s\n' "$1" "$2" >> "${GITHUB_OUTPUT}"; return 0; }
set_env()    { [ -n "${GITHUB_ENV:-}" ] && printf '%s=%s\n' "$1" "$2" >> "${GITHUB_ENV}"; return 0; }
summary()    { [ -n "${GITHUB_STEP_SUMMARY:-}" ] && printf '%s\n' "$*" >> "${GITHUB_STEP_SUMMARY}"; return 0; }
summary_file() { [ -n "${GITHUB_STEP_SUMMARY:-}" ] && [ -f "$1" ] && cat "$1" >> "${GITHUB_STEP_SUMMARY}"; return 0; }

# Reads a key from the resolved pipeline config.
cfg() { jq -r "$1" "${PIPELINE_CONFIG:?run setup first}"; }

# Expands {name} placeholders from KEY=VALUE pairs.
expand() {
  local tpl="$1"; shift
  local kv
  for kv in "$@"; do tpl="${tpl//\{${kv%%=*}\}/${kv#*=}}"; done
  printf '%s' "${tpl}"
}

on_error() { log_error "${BASH_SOURCE[1]:-?}:${BASH_LINENO[0]:-?}: '${BASH_COMMAND}' exited $?"; }
enable_error_trap() { set -o errtrace; trap on_error ERR; }
