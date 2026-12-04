#!/usr/bin/env bash
# =============================================================================
# lib/process.sh — GNU Screen, PID tracking, crash recovery & status reporting
# =============================================================================

if [[ -n "${_MCSERVER_PROCESS_SH_LOADED:-}" ]]; then
  return 0
fi
_MCSERVER_PROCESS_SH_LOADED=1

# shellcheck source=lib/common.sh
source "${MAIN_DIR}/lib/common.sh"
# shellcheck source=lib/config.sh
source "${MAIN_DIR}/lib/config.sh"
# shellcheck source=lib/runtime.sh
source "${MAIN_DIR}/lib/runtime.sh"
# shellcheck source=lib/detection.sh
source "${MAIN_DIR}/lib/detection.sh"
# shellcheck source=lib/dependencies.sh
source "${MAIN_DIR}/lib/dependencies.sh"

PID_DIR="${MAIN_DIR}/logs/pids"
LOCK_FILE="${MAIN_DIR}/logs/.mcserver.lock"
STOP_SENTINEL="${MAIN_DIR}/.stop_requested"

ensure_pid_dir() {
  mkdir -p "${MAIN_DIR}/logs" "$PID_DIR"
}

screen_session_exists() {
  local session="$1"
  command -v screen &>/dev/null || return 1
  screen -ls 2>/dev/null | grep -qE "^[[:space:]]*[0-9]+\.${session}[[:space:]]"
}

cleanup_stale_screens() {
  command -v screen &>/dev/null || return 0
  screen -wipe >/dev/null 2>&1 || true
}

read_pid_file() {
  local pid_file="$1"
  [[ -f "$pid_file" ]] || return 1
  local pid
  pid=$(<"$pid_file")
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$pid"
}

pid_matches_pattern() {
  local pid="$1"
  local pattern="${2:-}"
  kill -0 "$pid" 2>/dev/null || return 1
  [[ -z "$pattern" ]] && return 0

  local cmdline=""
  if [[ -r "/proc/${pid}/cmdline" ]]; then
    cmdline=$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null || true)
  else
    cmdline=$(ps -p "$pid" -o args= 2>/dev/null || true)
  fi
  [[ "$cmdline" == *"$pattern"* ]]
}

is_pid_file_alive() {
  local pid_file="$1"
  local pattern="${2:-}"
  local pid
  pid=$(read_pid_file "$pid_file") || return 1
  pid_matches_pattern "$pid" "$pattern"
}

stop_pid_gracefully() {
  local pid_file="$1"
  local timeout_sec="${2:-15}"
  local pattern="${3:-}"
  local pid
  pid=$(read_pid_file "$pid_file") || { rm -f "$pid_file"; return 0; }

  if ! pid_matches_pattern "$pid" "$pattern"; then
    rm -f "$pid_file"
    return 0
  fi

  kill -TERM "$pid" 2>/dev/null || true
  local elapsed=0
  local max_ticks=$(( timeout_sec * 2 ))
  while (( elapsed < max_ticks )); do
    if ! kill -0 "$pid" 2>/dev/null; then
      rm -f "$pid_file"
      return 0
    fi
    sleep 0.5
    elapsed=$(( elapsed + 1 ))
  done

  if pid_matches_pattern "$pid" "$pattern"; then
    log_warn "Process PID $pid did not exit after ${timeout_sec}s; sending SIGKILL."
    kill -KILL "$pid" 2>/dev/null || true
  fi
  rm -f "$pid_file"
}

is_server_running() {
  if is_pid_file_alive "${PID_DIR}/server.pid"; then
    return 0
  fi
  if is_pid_file_alive "${PID_DIR}/supervisor.pid"; then
    return 0
  fi
  if screen_session_exists "server"; then
    return 0
  fi
  return 1
}

get_graceful_stop_command() {
  local server_type="${1:-$DETECTED_SERVER_TYPE}"
  case "$server_type" in
    bungeecord|velocity) printf 'end\n' ;;
    *)                   printf 'stop\n' ;;
  esac
}

send_server_console_command() {
  local cmd="$1"
  if screen_session_exists "server"; then
    screen -S "server" -p 0 -X stuff "${cmd}$(printf '\r')"
    return 0
  fi
  return 1
}

record_crash_event() {
  local msg="$1"
  local crash_log="${MAIN_DIR}/logs/crash.log"
  local ts
  printf -v ts '%(%Y-%m-%d %H:%M:%S)T' -1
  mkdir -p "${MAIN_DIR}/logs"
  printf '[%s] %s\n' "$ts" "$msg" >> "$crash_log"
  log_error "$msg" "$crash_log"
}

# Compute exponential backoff capped at RESTART_MAX_DELAY
calculate_backoff_delay() {
  local crash_count="$1"
  local base_delay="${2:-10}"
  local max_delay="${3:-120}"

  local delay="$base_delay"
  local i=1
  while (( i < crash_count )); do
    delay=$(( delay * 2 ))
    if (( delay >= max_delay )); then
      delay="$max_delay"
      break
    fi
    i=$(( i + 1 ))
  done
  (( delay > max_delay )) && delay="$max_delay"
  printf '%d\n' "$delay"
}

# Validate runtime preconditions before launching screen sessions
preflight_runtime_check() {
  case "$DETECTED_RUNTIME_TYPE" in
    java)
      local req_java="${JAVA_VERSION:-auto}"
      if [[ "$req_java" == "auto" ]]; then
        if [[ -n "$DETECTED_JAVA_VERSION" ]]; then
          req_java="$DETECTED_JAVA_VERSION"
        else
          req_java=$(recommend_java_version "$DETECTED_SERVER_TYPE" "$DETECTED_MC_VERSION")
        fi
      fi
      local java_bin
      if ! java_bin=$(find_installed_java "$req_java"); then
        log_error "Required Java ${req_java} runtime not found. Run ./install or install Java ${req_java}."
        return 1
      fi
      RESOLVED_JAVA_BIN="$java_bin"
      RESOLVED_JAVA_MAJOR=$(get_java_major_version "$java_bin" 2>/dev/null || printf '%s' "$req_java")
      export RESOLVED_JAVA_BIN RESOLVED_JAVA_MAJOR
      ;;
    php)
      local php_bin
      if ! php_bin=$(find_pocketmine_php "$DETECTED_SERVER_DIR"); then
        log_error "PHP binary for PocketMine-MP not found in server/bin/php7/bin/php or PATH."
        return 1
      fi
      validate_php_for_pocketmine "$php_bin" || return 1
      RESOLVED_PHP_BIN="$php_bin"
      export RESOLVED_PHP_BIN
      ;;
    bedrock_native)
      local bds_bin="${DETECTED_SERVER_DIR}/${DETECTED_SERVER_ENTRY:-bedrock_server}"
      if [[ ! -f "$bds_bin" ]]; then
        log_error "Bedrock server binary not found: $bds_bin"
        return 1
      fi
      chmod +x "$bds_bin" 2>/dev/null || true
      ;;
    *)
      log_error "Unsupported runtime type: '$DETECTED_RUNTIME_TYPE'"
      return 1
      ;;
  esac
  return 0
}

start_all_services() {
  local health_wait="${HEALTH_CHECK_DELAY:-5}"
  ensure_pid_dir
  load_mcserver_config || return 1

  if ! command -v screen &>/dev/null; then
    if command -v apt-get &>/dev/null && [[ "${AUTO_INSTALL_RUNTIME_DEPS:-true}" == "true" ]]; then
      log_warn "GNU Screen ('screen') not found (common after Cloud Shell VM reset); reinstalling..."
      ensure_commands screen || {
        log_error "GNU Screen ('screen') is required to run managed background sessions."
        return 1
      }
    else
      log_error "GNU Screen ('screen') is required to run managed background sessions."
      return 1
    fi
  fi

  acquire_lock "$LOCK_FILE" 10 || {
    log_error "Another mcserver operation is currently in progress."
    return 1
  }
  trap 'release_lock' RETURN

  cleanup_stale_screens
  detect_installed_server || return 1

  if is_server_running; then
    log_warn "Server is already running (screen session 'server' or active PID found)."
    log_info "Use './mcserver status' to inspect or './mcserver restart' to restart."
    return 1
  fi

  preflight_runtime_check || return 1

  rm -f "$STOP_SENTINEL" "${PID_DIR}/server.pid" "${PID_DIR}/supervisor.pid"

  # Auto-accept EULA for Java Minecraft servers (proxies don't use eula.txt)
  if [[ "$DETECTED_RUNTIME_TYPE" == "java" ]] && ! is_proxy_server_type "$DETECTED_SERVER_TYPE"; then
    if [[ ! -f "${DETECTED_SERVER_DIR}/eula.txt" ]]; then
      log_info "Auto-accepting Minecraft EULA (${DETECTED_SERVER_DIR}/eula.txt)..."
      printf 'eula=true\n' > "${DETECTED_SERVER_DIR}/eula.txt"
    fi
  fi

  log_info "Launching ${DETECTED_SERVER_TYPE} (${DETECTED_RUNTIME_TYPE}) in screen session 'server'..."

  case "$DETECTED_RUNTIME_TYPE" in
    java)
      screen -S "server" -d -m bash -c "exec 9>&-; cd '${MAIN_DIR}' && exec ./startJavaServer"
      ;;
    bedrock_native|php)
      screen -S "server" -d -m bash -c "exec 9>&-; cd '${MAIN_DIR}' && exec ./startBedrockServer"
      ;;
  esac

  if [[ "${AFK_ENABLED:-true}" == "true" ]]; then
    if screen_session_exists "afk"; then
      stop_pid_gracefully "${PID_DIR}/afk.pid" 5
      screen -S "afk" -X quit 2>/dev/null || true
    fi
    screen -S "afk" -d -m bash -c "exec 9>&-; cd '${MAIN_DIR}' && exec ./startAfk"
    log_success "Keep-alive heartbeat started in screen session 'afk'."
  fi

  if [[ "${PLAYIT_ENABLED:-true}" == "true" ]]; then
    if ! command -v playit &>/dev/null && is_cloud_shell && command -v apt-get &>/dev/null; then
      log_warn "playit binary not found (common after Cloud Shell VM reset); attempting reinstall..."
      install_playit_ppa || log_warn "Could not auto-reinstall playit; skipping tunnel startup."
    fi
    if command -v playit &>/dev/null; then
      if screen_session_exists "playit"; then
        stop_pid_gracefully "${PID_DIR}/playit.pid" 5
        screen -S "playit" -X quit 2>/dev/null || true
      fi
      screen -S "playit" -d -m bash -c "exec 9>&-; cd '${MAIN_DIR}' && exec ./startPlayIt"
      log_success "Playit tunnel started in screen session 'playit'."
    else
      log_warn "playit binary not found; skipping tunnel startup."
    fi
  fi

  release_lock
  trap - RETURN

  if (( health_wait > 0 )); then
    sleep "$health_wait"
  fi
  bash "${MAIN_DIR}/.checkserver" 0
}

stop_all_services() {
  ensure_pid_dir
  load_mcserver_config || true

  acquire_lock "$LOCK_FILE" 10 || {
    log_error "Another mcserver operation is currently in progress."
    return 1
  }
  trap 'release_lock' RETURN

  # Detect server type if present (for 'end' vs 'stop' command); default to 'stop'
  local stop_cmd="stop"
  if detect_installed_server 2>/dev/null; then
    stop_cmd=$(get_graceful_stop_command "$DETECTED_SERVER_TYPE")
  fi

  touch "$STOP_SENTINEL"
  log_info "Stop signal created; initiating graceful shutdown..."

  if screen_session_exists "server"; then
    log_info "Sending '${stop_cmd}' to server console..."
    send_server_console_command "$stop_cmd" || true

    local waited=0
    local max_wait=$(( ${STOP_GRACE_SECONDS:-20} * 2 ))
    while (( waited < max_wait )); do
      if ! screen_session_exists "server" && ! is_pid_file_alive "${PID_DIR}/server.pid"; then
        break
      fi
      sleep 0.5
      waited=$(( waited + 1 ))
    done
  fi

  # Gracefully terminate only tracked mcserverV4 PIDs if still alive
  stop_pid_gracefully "${PID_DIR}/server.pid" 10
  stop_pid_gracefully "${PID_DIR}/supervisor.pid" 5
  stop_pid_gracefully "${PID_DIR}/playit.pid" 5
  stop_pid_gracefully "${PID_DIR}/afk.pid" 5

  local session
  for session in server playit afk; do
    if screen_session_exists "$session"; then
      screen -S "$session" -X quit 2>/dev/null || true
    fi
  done

  rm -f "$STOP_SENTINEL" "${PID_DIR}/server.started_at"
  cleanup_stale_screens
  log_success "All mcserverV4 server processes stopped."
}

format_duration() {
  local secs="$1"
  local days=$(( secs / 86400 ))
  local hours=$(( (secs % 86400) / 3600 ))
  local mins=$(( (secs % 3600) / 60 ))
  local rem=$(( secs % 60 ))
  if (( days > 0 )); then
    printf '%dd %dh %dm %ds\n' "$days" "$hours" "$mins" "$rem"
  elif (( hours > 0 )); then
    printf '%dh %dm %ds\n' "$hours" "$mins" "$rem"
  elif (( mins > 0 )); then
    printf '%dm %ds\n' "$mins" "$rem"
  else
    printf '%ds\n' "$rem"
  fi
}

print_server_status() {
  ensure_pid_dir
  load_mcserver_config || true

  local state="STOPPED"
  if is_server_running; then
    state="RUNNING"
  fi

  local srv_type="uninstalled" mc_ver="unknown" sw_ver="unknown" rt_type="none" rt_ver="unknown"
  if detect_installed_server 2>/dev/null; then
    srv_type="$DETECTED_SERVER_TYPE"
    mc_ver="$DETECTED_MC_VERSION"
    sw_ver="$DETECTED_SOFTWARE_VERSION"
    rt_type="$DETECTED_RUNTIME_TYPE"
    if [[ "$rt_type" == "java" ]]; then
      local jbin
      if jbin=$(find_installed_java "${DETECTED_JAVA_VERSION:-}" 2>/dev/null); then
        rt_ver="Java $(get_java_major_version "$jbin" 2>/dev/null || echo "${DETECTED_JAVA_VERSION:-unknown}")"
      else
        rt_ver="Java (missing)"
      fi
    elif [[ "$rt_type" == "php" ]]; then
      local pbin
      if pbin=$(find_pocketmine_php "$DETECTED_SERVER_DIR" 2>/dev/null); then
        rt_ver="PHP $("$pbin" -r 'echo PHP_VERSION;' 2>/dev/null || echo unknown)"
      else
        rt_ver="PHP (missing)"
      fi
    elif [[ "$rt_type" == "bedrock_native" ]]; then
      rt_ver="Native Linux x86_64"
    fi
  fi

  local uptime_str="N/A"
  if [[ "$state" == "RUNNING" && -f "${PID_DIR}/server.started_at" ]]; then
    local started_at now_ts
    started_at=$(<"${PID_DIR}/server.started_at")
    printf -v now_ts '%(%s)T' -1
    if [[ "$started_at" =~ ^[0-9]+$ ]]; then
      uptime_str=$(format_duration $(( now_ts - started_at )))
    fi
  fi

  local mem_str="N/A"
  if [[ "$rt_type" == "java" ]]; then
    local xms xmx
    read -r xms xmx <<< "$(calculate_jvm_memory)"
    mem_str="Xms=${xms}MB / Xmx=${xmx}MB (Host RAM: $(get_total_ram_mb)MB)"
  elif [[ "$state" == "RUNNING" ]] && is_pid_file_alive "${PID_DIR}/server.pid"; then
    local spid rss_kb
    spid=$(read_pid_file "${PID_DIR}/server.pid")
    rss_kb=$(ps -p "$spid" -o rss= 2>/dev/null | tr -d '[:space:]' || true)
    if [[ "$rss_kb" =~ ^[0-9]+$ ]]; then
      mem_str="$(( rss_kb / 1024 ))MB RSS"
    fi
  fi

  local srv_scr="inactive" playit_scr="inactive" afk_scr="inactive"
  screen_session_exists "server" && srv_scr="active"
  screen_session_exists "playit" && playit_scr="active"
  screen_session_exists "afk" && afk_scr="active"

  local playit_state="inactive"
  if [[ "$playit_scr" == "active" ]] || is_pid_file_alive "${PID_DIR}/playit.pid"; then
    playit_state="running"
  elif ! command -v playit &>/dev/null; then
    playit_state="not installed"
  fi

  printf '==========================================\n'
  printf '  mcserverV4 Status\n'
  printf '==========================================\n'
  printf '  Server State   : %s\n' "$state"
  printf '  Server Type    : %s\n' "$srv_type"
  printf '  MC / Version   : %s (%s)\n' "$mc_ver" "$sw_ver"
  printf '  Runtime        : %s (%s)\n' "$rt_type" "$rt_ver"
  printf '  Uptime         : %s\n' "$uptime_str"
  printf '  Memory         : %s\n' "$mem_str"
  printf '  Screens        : server=%s, playit=%s, afk=%s\n' "$srv_scr" "$playit_scr" "$afk_scr"
  printf '  Playit Tunnel  : %s\n' "$playit_state"
  if is_cloud_shell; then
    printf '  Environment    : Google Cloud Shell\n'
  fi

  if [[ -s "${MAIN_DIR}/logs/crash.log" ]]; then
    printf '\n  Recent Crash Entries:\n'
    tail -n 3 "${MAIN_DIR}/logs/crash.log" | sed 's/^/    /'
  fi
  printf '==========================================\n'
}
