#!/usr/bin/env bash
# =============================================================================
# lib/config.sh — Safe KEY=VALUE configuration parser & validator
# Never executes configuration values as shell code.
# =============================================================================

if [[ -n "${_MCSERVER_CONFIG_SH_LOADED:-}" ]]; then
  return 0
fi
_MCSERVER_CONFIG_SH_LOADED=1

# shellcheck source=lib/common.sh
source "${MAIN_DIR}/lib/common.sh"

readonly -a _MCSERVER_CONFIG_KEYS=(
  SERVER_TYPE
  MINECRAFT_VERSION
  JAVA_VERSION
  JAVA_MIN_MEMORY
  JAVA_MAX_MEMORY
  JVM_ARGS
  RESTART_LIMIT
  RESTART_DELAY
  RESTART_MAX_DELAY
  STABLE_UPTIME_SECONDS
  BACKUP_RETENTION
  BACKUP_DIRECTORY
  LOG_LEVEL
  LOG_MAX_SIZE_KB
  PLAYIT_ENABLED
  AFK_ENABLED
  AFK_INTERVAL_SECONDS
  UPDATE_REPO_URL
)

is_valid_server_type() {
  case "$1" in
    ""|vanilla_java|paper|fabric|forge|spigot|sponge|bungeecord|velocity|vanilla_bedrock|powernukkitx|pocketmine)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

# Safely parse a KEY=VALUE file into global variables without sourcing it.
# Pre-existing exported/environment overrides are preserved unless overwrite=true.
parse_kv_file_safe() {
  local file_path="$1"
  local allow_list_name="$2"
  local respect_existing_env="${3:-true}"

  [[ -f "$file_path" ]] || return 0

  local -n _allowed="$allow_list_name"
  local -A _allowed_map=()
  local k
  for k in "${_allowed[@]}"; do
    _allowed_map["$k"]=1
  done

  # Snapshot pre-set env vars so environment overrides win over file values
  local -A _pre_set=()
  if [[ "$respect_existing_env" == "true" ]]; then
    for k in "${_allowed[@]}"; do
      if [[ -n "${!k+x}" ]]; then
        _pre_set["$k"]=1
      fi
    done
  fi

  local line_num=0 raw_line line key val
  while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
    line_num=$(( line_num + 1 ))
    # Strip CR if present
    line="${raw_line%$'\r'}"
    # Trim leading whitespace
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "${line:0:1}" == "#" ]] && continue

    if [[ ! "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      log_warn "Ignoring malformed line $line_num in $file_path"
      continue
    fi

    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"

    if [[ -z "${_allowed_map[$key]:-}" ]]; then
      log_warn "Ignoring unknown configuration key '$key' in $file_path"
      continue
    fi

    # Strip inline comments only when value is unquoted
    if [[ "$val" =~ ^\"(.*)\"[[:space:]]*(#.*)?$ ]]; then
      val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
      val="${BASH_REMATCH[1]}"
    else
      val="${val%%#*}"
      val="${val%"${val##*[![:space:]]}"}"
    fi

    # Reject dangerous shell metacharacters in config values
    if [[ "$val" == *'$('* || "$val" == *'`'* || "$val" == *';'* || "$val" == *'&&'* || "$val" == *'||'* ]]; then
      log_error "Unsafe characters rejected in $file_path for key $key"
      return 1
    fi

    if [[ "$respect_existing_env" == "true" && -n "${_pre_set[$key]:-}" ]]; then
      continue
    fi

    printf -v "$key" '%s' "$val"
    export "${key?}"
  done < "$file_path"

  return 0
}

set_config_defaults() {
  : "${SERVER_TYPE:=}"
  : "${MINECRAFT_VERSION:=latest}"
  : "${JAVA_VERSION:=auto}"
  : "${JAVA_MIN_MEMORY:=auto}"
  : "${JAVA_MAX_MEMORY:=auto}"
  : "${JVM_ARGS:=}"
  : "${RESTART_LIMIT:=5}"
  : "${RESTART_DELAY:=10}"
  : "${RESTART_MAX_DELAY:=120}"
  : "${STABLE_UPTIME_SECONDS:=60}"
  : "${BACKUP_RETENTION:=5}"
  : "${BACKUP_DIRECTORY:=backups}"
  : "${LOG_LEVEL:=INFO}"
  : "${LOG_MAX_SIZE_KB:=5120}"
  : "${PLAYIT_ENABLED:=true}"
  : "${AFK_ENABLED:=true}"
  : "${AFK_INTERVAL_SECONDS:=240}"
  : "${UPDATE_REPO_URL:=https://github.com/Tasin546/mcserver}"
}

validate_config() {
  if ! is_valid_server_type "$SERVER_TYPE"; then
    log_error "Invalid SERVER_TYPE in config: '$SERVER_TYPE'"
    return 1
  fi

  case "$JAVA_VERSION" in
    auto|8|11|17|21|25) ;;
    *)
      log_error "Invalid JAVA_VERSION: '$JAVA_VERSION' (expected auto, 8, 11, 17, 21, or 25)"
      return 1
      ;;
  esac

  local mem_key
  for mem_key in JAVA_MIN_MEMORY JAVA_MAX_MEMORY; do
    local mval="${!mem_key}"
    if [[ "$mval" != "auto" && ! "$mval" =~ ^[0-9]+$ ]]; then
      log_error "Invalid $mem_key: '$mval' (expected 'auto' or integer MB)"
      return 1
    fi
  done

  local int_key
  for int_key in RESTART_LIMIT RESTART_DELAY RESTART_MAX_DELAY STABLE_UPTIME_SECONDS BACKUP_RETENTION LOG_MAX_SIZE_KB AFK_INTERVAL_SECONDS; do
    local ival="${!int_key}"
    if [[ ! "$ival" =~ ^[0-9]+$ ]]; then
      log_error "Invalid $int_key: '$ival' (expected non-negative integer)"
      return 1
    fi
  done

  if (( BACKUP_RETENTION < 1 )); then
    log_error "BACKUP_RETENTION must be at least 1"
    return 1
  fi

  if ! validate_safe_subpath "$BACKUP_DIRECTORY"; then
    log_error "Unsafe BACKUP_DIRECTORY: '$BACKUP_DIRECTORY'"
    return 1
  fi

  case "${LOG_LEVEL^^}" in
    DEBUG|INFO|WARN|ERROR) LOG_LEVEL="${LOG_LEVEL^^}" ;;
    *)
      log_error "Invalid LOG_LEVEL: '$LOG_LEVEL' (expected DEBUG, INFO, WARN, or ERROR)"
      return 1
      ;;
  esac

  local bool_key
  for bool_key in PLAYIT_ENABLED AFK_ENABLED; do
    local bval="${!bool_key}"
    if [[ "$bval" != "true" && "$bval" != "false" ]]; then
      log_error "Invalid $bool_key: '$bval' (expected 'true' or 'false')"
      return 1
    fi
  done

  if [[ -n "$UPDATE_REPO_URL" && ! "$UPDATE_REPO_URL" =~ ^https:// ]]; then
    log_error "UPDATE_REPO_URL must start with https://"
    return 1
  fi

  return 0
}

load_mcserver_config() {
  local conf_file="${1:-${MAIN_DIR}/config/server.conf}"
  if [[ -f "$conf_file" ]]; then
    parse_kv_file_safe "$conf_file" _MCSERVER_CONFIG_KEYS true || return 1
  fi
  set_config_defaults
  validate_config || return 1
  return 0
}
