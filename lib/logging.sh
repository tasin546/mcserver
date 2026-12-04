#!/usr/bin/env bash
# =============================================================================
# lib/logging.sh — Centralized logging & log rotation for mcserverV4
# =============================================================================

if [[ -n "${_MCSERVER_LOGGING_SH_LOADED:-}" ]]; then
  return 0
fi
_MCSERVER_LOGGING_SH_LOADED=1

MCSERVER_LOG_COMPONENT="${MCSERVER_LOG_COMPONENT:-manager}"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  _CLR_RED=$'\033[0;31m'
  _CLR_GREEN=$'\033[0;32m'
  _CLR_YELLOW=$'\033[1;33m'
  _CLR_CYAN=$'\033[0;36m'
  _CLR_DIM=$'\033[2m'
  _CLR_NC=$'\033[0m'
else
  _CLR_RED=""
  _CLR_GREEN=""
  _CLR_YELLOW=""
  _CLR_CYAN=""
  _CLR_DIM=""
  _CLR_NC=""
fi

_log_level_num() {
  case "${1^^}" in
    DEBUG) printf '0\n' ;;
    INFO)  printf '1\n' ;;
    WARN)  printf '2\n' ;;
    ERROR) printf '3\n' ;;
    *)     printf '1\n' ;;
  esac
}

_rotate_log_if_needed() {
  local log_file="$1"
  local max_kb="${LOG_MAX_SIZE_KB:-5120}"
  [[ "$max_kb" =~ ^[0-9]+$ ]] || max_kb=5120
  [[ -f "$log_file" ]] || return 0

  local size_bytes
  size_bytes=$(wc -c < "$log_file" 2>/dev/null || printf '0')
  local max_bytes=$(( max_kb * 1024 ))
  if (( size_bytes > max_bytes )); then
    mv -f "$log_file" "${log_file}.1" 2>/dev/null || true
    : > "$log_file" 2>/dev/null || true
  fi
}

_write_log_line() {
  local level="$1"
  local msg="$2"
  local log_file="${3:-}"
  local ts
  printf -v ts '%(%Y-%m-%d %H:%M:%S)T' -1

  local root_dir="${MAIN_DIR:-$PWD}"
  local log_dir="${root_dir}/logs"
  if [[ -z "$log_file" ]]; then
    log_file="${log_dir}/${MCSERVER_LOG_COMPONENT}.log"
  fi

  mkdir -p "$log_dir" 2>/dev/null || true
  _rotate_log_if_needed "$log_file"
  printf '[%s] [%s] %s\n' "$ts" "$level" "$msg" >> "$log_file" 2>/dev/null || true
  if [[ "$log_file" != "${log_dir}/manager.log" ]]; then
    _rotate_log_if_needed "${log_dir}/manager.log"
    printf '[%s] [%s] [%s] %s\n' "$ts" "$level" "$MCSERVER_LOG_COMPONENT" "$msg" >> "${log_dir}/manager.log" 2>/dev/null || true
  fi
}

log_debug() {
  local msg="$1"
  local cur_num req_num
  cur_num=$(_log_level_num "${LOG_LEVEL:-INFO}")
  req_num=$(_log_level_num "DEBUG")
  if (( req_num >= cur_num )); then
    _write_log_line "DEBUG" "$msg" "${2:-}"
    printf '%s> [DEBUG] %s%s\n' "$_CLR_DIM" "$msg" "$_CLR_NC" >&2
  fi
}

log_info() {
  local msg="$1"
  local cur_num req_num
  cur_num=$(_log_level_num "${LOG_LEVEL:-INFO}")
  req_num=$(_log_level_num "INFO")
  _write_log_line "INFO" "$msg" "${2:-}"
  if (( req_num >= cur_num )); then
    printf '%s> %s%s\n' "$_CLR_CYAN" "$msg" "$_CLR_NC"
  fi
}

log_success() {
  local msg="$1"
  local cur_num req_num
  cur_num=$(_log_level_num "${LOG_LEVEL:-INFO}")
  req_num=$(_log_level_num "INFO")
  _write_log_line "INFO" "$msg" "${2:-}"
  if (( req_num >= cur_num )); then
    printf '%s> %s%s\n' "$_CLR_GREEN" "$msg" "$_CLR_NC"
  fi
}

log_warn() {
  local msg="$1"
  local cur_num req_num
  cur_num=$(_log_level_num "${LOG_LEVEL:-INFO}")
  req_num=$(_log_level_num "WARN")
  _write_log_line "WARN" "$msg" "${2:-}"
  if (( req_num >= cur_num )); then
    printf '%s> WARNING: %s%s\n' "$_CLR_YELLOW" "$msg" "$_CLR_NC" >&2
  fi
}

log_error() {
  local msg="$1"
  _write_log_line "ERROR" "$msg" "${2:-}"
  printf '%s> ERROR: %s%s\n' "$_CLR_RED" "$msg" "$_CLR_NC" >&2
}
