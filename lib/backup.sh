#!/usr/bin/env bash
# =============================================================================
# lib/backup.sh — Safe world & server backup with live save coordination
# =============================================================================

if [[ -n "${_MCSERVER_BACKUP_SH_LOADED:-}" ]]; then
  return 0
fi
_MCSERVER_BACKUP_SH_LOADED=1

# shellcheck source=lib/common.sh
source "${MAIN_DIR}/lib/common.sh"
# shellcheck source=lib/config.sh
source "${MAIN_DIR}/lib/config.sh"
# shellcheck source=lib/detection.sh
source "${MAIN_DIR}/lib/detection.sh"
# shellcheck source=lib/process.sh
source "${MAIN_DIR}/lib/process.sh"

run_backup() {
  export MCSERVER_LOG_COMPONENT="backup"
  load_mcserver_config || return 1

  local custom_dir="" custom_retention=""
  while (( $# > 0 )); do
    case "$1" in
      --dir)       custom_dir="${2:-}"; shift 2 ;;
      --retention) custom_retention="${2:-}"; shift 2 ;;
      *)           log_error "Unknown backup option: $1"; return 1 ;;
    esac
  done

  local raw_backup_dir="${custom_dir:-$BACKUP_DIRECTORY}"
  local retention="${custom_retention:-$BACKUP_RETENTION}"
  validate_safe_subpath "$raw_backup_dir" || {
    log_error "Unsafe backup directory: '$raw_backup_dir'"
    return 1
  }
  [[ "$retention" =~ ^[0-9]+$ && "$retention" -ge 1 ]] || {
    log_error "Invalid backup retention: '$retention'"
    return 1
  }

  local server_dir="${MAIN_DIR}/server"
  if [[ ! -d "$server_dir" ]]; then
    log_error "Server directory not found at ${server_dir}. Nothing to back up."
    return 1
  fi

  local backup_dir
  backup_dir="$(resolve_project_path "$raw_backup_dir")"
  mkdir -p "$backup_dir"

  local backup_lock="${MAIN_DIR}/logs/.backup.lock"
  acquire_lock "$backup_lock" 10 || {
    log_error "Another backup is currently in progress."
    return 1
  }

  local live_save_mode="offline"
  local restore_cmd=""

  _backup_cleanup() {
    if [[ -n "$restore_cmd" ]] && screen_session_exists "server"; then
      send_server_console_command "$restore_cmd" || true
      restore_cmd=""
    fi
    rm -f "${tmp_archive:-}" 2>/dev/null || true
    release_lock
  }
  trap '_backup_cleanup' RETURN INT TERM

  # Collect relative targets under MAIN_DIR
  local -a targets=()
  local d
  for d in server/world server/world_nether server/world_the_end server/worlds; do
    if [[ -d "${MAIN_DIR}/${d}" ]]; then
      targets+=("$d")
    fi
  done

  if (( ${#targets[@]} == 0 )); then
    log_warn "No dedicated world directories found; backing up entire server/ directory."
    targets=("server")
  fi

  # Estimate disk space required (approx 1x uncompressed size, minimum 50MB buffer)
  local size_kb=0
  size_kb=$(du -sk "${targets[@]/#/${MAIN_DIR}/}" 2>/dev/null | awk '{sum+=$1} END {print sum+0}')
  local req_mb=$(( (size_kb / 1024) + 50 ))
  check_disk_space_mb "$req_mb" "$backup_dir" || return 1

  # Coordinate live save if server is running
  if is_server_running && screen_session_exists "server"; then
    detect_installed_server 2>/dev/null || true
    case "${DETECTED_SERVER_TYPE:-}" in
      vanilla_java|paper|fabric|forge|spigot|sponge)
        live_save_mode="live-consistent"
        log_info "Flushing world saves on running Java server before archiving..."
        send_server_console_command "save-off" || true
        restore_cmd="save-on"
        send_server_console_command "save-all" || true
        sleep 3
        ;;
      vanilla_bedrock)
        live_save_mode="live-best-effort"
        log_info "Requesting Bedrock server save hold..."
        send_server_console_command "save hold" || true
        restore_cmd="save resume"
        sleep 2
        ;;
      powernukkitx|pocketmine)
        live_save_mode="live-best-effort"
        log_info "Flushing running server save..."
        send_server_console_command "save-all" || true
        sleep 2
        ;;
      *)
        live_save_mode="live-best-effort"
        ;;
    esac
  fi

  local ts
  printf -v ts '%(%Y-%m-%d_%H-%M-%S)T' -1
  local final_archive="${backup_dir}/world_backup_${ts}.tar.gz"
  local idx=1
  while [[ -e "$final_archive" ]]; do
    final_archive="${backup_dir}/world_backup_${ts}_${idx}.tar.gz"
    idx=$(( idx + 1 ))
  done

  local tmp_archive="${backup_dir}/.tmp_world_backup_${ts}_$$.tar.gz"
  log_info "Creating ${live_save_mode} backup: $(basename "$final_archive")"
  log_debug "Backup targets: ${targets[*]}"

  if ! tar -czf "$tmp_archive" -C "$MAIN_DIR" "${targets[@]}"; then
    log_error "tar failed while creating backup archive."
    return 1
  fi

  # Re-enable world saving immediately after tar finishes
  if [[ -n "$restore_cmd" ]] && screen_session_exists "server"; then
    send_server_console_command "$restore_cmd" || true
    restore_cmd=""
  fi

  # Verify archive integrity before replacing/rotating
  if [[ ! -s "$tmp_archive" ]] || ! tar -tzf "$tmp_archive" >/dev/null 2>&1; then
    log_error "Backup archive failed integrity verification; leaving existing backups untouched."
    rm -f "$tmp_archive"
    return 1
  fi

  mv -f "$tmp_archive" "$final_archive"
  local human_size
  human_size=$(du -sh "$final_archive" | awk '{print $1}')
  log_success "Backup complete (${live_save_mode}): ${final_archive} (${human_size})"

  # Apply retention policy (only after verified archive succeeds)
  local -a existing_backups=()
  mapfile -t existing_backups < <(
    find "$backup_dir" -maxdepth 1 -type f -name 'world_backup_*.tar.gz' -printf '%T@ %p\n' 2>/dev/null \
      | sort -rn \
      | sed -E 's/^[0-9.]+ //'
  )

  if (( ${#existing_backups[@]} > retention )); then
    log_info "Applying retention policy (keeping latest ${retention} backups)..."
    local i
    for (( i = retention; i < ${#existing_backups[@]}; i++ )); do
      rm -f "${existing_backups[$i]}"
      log_debug "Removed old backup: ${existing_backups[$i]}"
    done
  fi

  if is_cloud_shell; then
    log_info "Cloud Shell download: cloudshell dl ${final_archive}"
  fi

  return 0
}
