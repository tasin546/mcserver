#!/usr/bin/env bash
# =============================================================================
# lib/lifecycle.sh — Safe toolkit update, rollback, and uninstall workflows
# =============================================================================

if [[ -n "${_MCSERVER_LIFECYCLE_SH_LOADED:-}" ]]; then
  return 0
fi
_MCSERVER_LIFECYCLE_SH_LOADED=1

# shellcheck source=lib/common.sh
source "${MAIN_DIR}/lib/common.sh"
# shellcheck source=lib/config.sh
source "${MAIN_DIR}/lib/config.sh"
# shellcheck source=lib/process.sh
source "${MAIN_DIR}/lib/process.sh"

readonly -a _MCSERVER_MANAGED_FILES=(
  mcserver
  install
  installJava
  installBedrock
  startserver
  stopserver
  startJavaServer
  startBedrockServer
  startAfk
  startPlayIt
  backup
  update
  uninstall
  .checkserver
  .gitignore
  README.md
)

readonly -a _MCSERVER_MANAGED_DIRS=(
  lib
  JavaInstallScripts
  BedrockInstallScripts
)

run_toolkit_update() {
  export MCSERVER_LOG_COMPONENT="update"
  load_mcserver_config || return 1

  local repo_url="${UPDATE_REPO_URL}"
  local target_ref=""
  local verify_only="false"

  while (( $# > 0 )); do
    case "$1" in
      --repo)       repo_url="${2:-}"; shift 2 ;;
      --ref)        target_ref="${2:-}"; shift 2 ;;
      --check)      verify_only="true"; shift ;;
      --yes|-y)     export AUTO_CONFIRM="true"; shift ;;
      *)            log_error "Unknown update option: $1"; return 1 ;;
    esac
  done

  require_https_url "$repo_url" || return 1
  if ! command -v git &>/dev/null; then
    log_error "git is required for ./mcserver update."
    return 1
  fi

  if [[ ! -f "${MAIN_DIR}/install" || ! -d "${MAIN_DIR}/lib" ]]; then
    log_error "Current directory (${MAIN_DIR}) does not appear to be a valid mcserverV4 installation."
    return 1
  fi

  local local_commit="unknown"
  if [[ -d "${MAIN_DIR}/.git" ]]; then
    local_commit=$(git -C "$MAIN_DIR" rev-parse --short HEAD 2>/dev/null || printf 'unknown')
  fi
  log_info "Installed toolkit revision: ${local_commit}"
  log_info "Checking upstream repository: ${repo_url}"

  local tmp_repo
  tmp_repo=$(make_temp_dir "mcserver-update")
  trap cleanup_temp_paths RETURN

  local -a clone_args=(clone --depth 1)
  if [[ -n "$target_ref" ]]; then
    clone_args+=(--branch "$target_ref")
  fi
  if ! git "${clone_args[@]}" "$repo_url" "$tmp_repo" >/dev/null 2>&1; then
    log_error "Failed to fetch update from ${repo_url}. Verify repository URL and network connectivity."
    return 1
  fi

  # Verify upstream repository identity before touching local scripts
  if [[ ! -f "${tmp_repo}/install" || ! -d "${tmp_repo}/JavaInstallScripts" ]]; then
    log_error "Fetched repository failed identity verification (missing expected mcserverV4 files)."
    return 1
  fi

  local remote_commit
  remote_commit=$(git -C "$tmp_repo" rev-parse --short HEAD 2>/dev/null || printf 'unknown')
  log_info "Upstream revision: ${remote_commit}"

  if [[ "$local_commit" != "unknown" && "$local_commit" == "$remote_commit" ]]; then
    log_success "Toolkit is already up to date (${local_commit})."
    return 0
  fi

  if [[ "$verify_only" == "true" ]]; then
    log_info "Update available: ${local_commit} -> ${remote_commit}"
    return 0
  fi

  # Back up current toolkit scripts and directories inside logs/script_backups/
  local ts
  printf -v ts '%(%Y%m%d_%H%M%S)T' -1
  local backup_dir="${MAIN_DIR}/logs/script_backups/backup_${ts}_$$"
  mkdir -p "$backup_dir"

  local f d
  for f in "${_MCSERVER_MANAGED_FILES[@]}"; do
    if [[ -f "${MAIN_DIR}/${f}" ]]; then
      cp -p "${MAIN_DIR}/${f}" "${backup_dir}/${f}"
    fi
  done
  for d in "${_MCSERVER_MANAGED_DIRS[@]}"; do
    if [[ -d "${MAIN_DIR}/${d}" ]]; then
      cp -a "${MAIN_DIR}/${d}" "${backup_dir}/${d}"
    fi
  done
  log_info "Previous toolkit scripts backed up to: ${backup_dir}"

  # Rollback helper in case copy fails partway
  _rollback_update() {
    log_error "Update failed mid-apply; rolling back from ${backup_dir}..."
    local rf rd
    for rf in "${_MCSERVER_MANAGED_FILES[@]}"; do
      [[ -f "${backup_dir}/${rf}" ]] && cp -pf "${backup_dir}/${rf}" "${MAIN_DIR}/${rf}" 2>/dev/null || true
    done
    for rd in "${_MCSERVER_MANAGED_DIRS[@]}"; do
      if [[ -d "${backup_dir}/${rd}" ]]; then
        rm -rf "${MAIN_DIR:?}/${rd}" 2>/dev/null || true
        cp -a "${backup_dir}/${rd}" "${MAIN_DIR}/${rd}" 2>/dev/null || true
      fi
    done
  }

  # Apply managed files only — server/, bin/, backups/, logs/, config/ are never overwritten
  for f in "${_MCSERVER_MANAGED_FILES[@]}"; do
    if [[ -f "${tmp_repo}/${f}" ]]; then
      if ! cp -f "${tmp_repo}/${f}" "${MAIN_DIR}/${f}"; then
        _rollback_update
        return 1
      fi
    fi
  done

  for d in "${_MCSERVER_MANAGED_DIRS[@]}"; do
    if [[ -d "${tmp_repo}/${d}" ]]; then
      local staging_d="${MAIN_DIR}/.${d}.new.$$"
      if ! cp -a "${tmp_repo}/${d}" "$staging_d"; then
        rm -rf "$staging_d" 2>/dev/null || true
        _rollback_update
        return 1
      fi
      rm -rf "${MAIN_DIR:?}/${d}"
      mv -f "$staging_d" "${MAIN_DIR}/${d}"
    fi
  done

  # Preserve existing config/server.conf; only copy default if missing
  if [[ ! -f "${MAIN_DIR}/config/server.conf" && -f "${tmp_repo}/config/server.conf" ]]; then
    mkdir -p "${MAIN_DIR}/config"
    cp -f "${tmp_repo}/config/server.conf" "${MAIN_DIR}/config/server.conf"
  fi

  chmod +x "${MAIN_DIR}"/mcserver "${MAIN_DIR}"/install "${MAIN_DIR}"/installJava "${MAIN_DIR}"/installBedrock \
    "${MAIN_DIR}"/startserver "${MAIN_DIR}"/stopserver "${MAIN_DIR}"/startJavaServer "${MAIN_DIR}"/startBedrockServer \
    "${MAIN_DIR}"/startAfk "${MAIN_DIR}"/startPlayIt "${MAIN_DIR}"/backup "${MAIN_DIR}"/update \
    "${MAIN_DIR}"/uninstall "${MAIN_DIR}"/.checkserver 2>/dev/null || true
  chmod +x "${MAIN_DIR}"/lib/*.sh "${MAIN_DIR}"/JavaInstallScripts/* "${MAIN_DIR}"/BedrockInstallScripts/* 2>/dev/null || true

  log_success "Toolkit updated to ${remote_commit}. Server data, runtimes, backups, and config/ were preserved."
  log_info "To update Minecraft server software itself, re-run './mcserver install --type <type>'."
  return 0
}

run_uninstall() {
  export MCSERVER_LOG_COMPONENT="manager"
  load_mcserver_config || true

  local remove_server="false"
  local remove_runtimes="false"
  local prompt_mode="true"

  while (( $# > 0 )); do
    case "$1" in
      --remove-server)   remove_server="true"; prompt_mode="false"; shift ;;
      --remove-runtimes) remove_runtimes="true"; prompt_mode="false"; shift ;;
      --all)             remove_server="true"; remove_runtimes="true"; prompt_mode="false"; shift ;;
      --yes|-y)          export AUTO_CONFIRM="true"; shift ;;
      *)                 log_error "Unknown uninstall option: $1"; return 1 ;;
    esac
  done

  if [[ ! -d "${MAIN_DIR}/server" && ! -d "${MAIN_DIR}/bin" && ! -f "${MAIN_DIR}/config/server.manifest" ]]; then
    log_warn "No server or runtime installation found in ${MAIN_DIR}."
    return 0
  fi

  printf '\n==========================================\n'
  printf '  mcserverV4 Uninstall\n'
  printf '==========================================\n'
  printf '  Found components:\n'
  [[ -d "${MAIN_DIR}/server" ]] && printf '    - server/ (world data, plugins/mods, server binaries)\n'
  [[ -d "${MAIN_DIR}/bin" ]] && printf '    - bin/    (downloaded Java runtimes)\n'
  [[ -f "${MAIN_DIR}/config/server.manifest" ]] && printf '    - config/server.manifest\n'
  printf '  Preserved:\n'
  printf '    - backups/ and config/server.conf\n\n'

  if [[ "$prompt_mode" == "true" ]]; then
    if [[ -d "${MAIN_DIR}/server" ]]; then
      if confirm_action "Delete server/ directory and all world data permanently?" "true"; then
        remove_server="true"
      fi
    fi
    if [[ -d "${MAIN_DIR}/bin" ]]; then
      if confirm_action "Delete downloaded runtimes in bin/?" "true"; then
        remove_runtimes="true"
      fi
    fi
  elif [[ "${AUTO_CONFIRM:-false}" != "true" ]]; then
    if ! confirm_action "Proceed with uninstalling selected components?" "true"; then
      log_info "Uninstall cancelled."
      return 0
    fi
  fi

  if [[ "$remove_server" != "true" && "$remove_runtimes" != "true" ]]; then
    log_info "Nothing selected for removal. Uninstall cancelled."
    return 0
  fi

  if is_server_running; then
    log_info "Gracefully stopping running mcserverV4 processes first..."
    stop_all_services || true
  fi

  if [[ "$remove_server" == "true" ]]; then
    if [[ -d "${MAIN_DIR}/server" ]]; then
      rm -rf "${MAIN_DIR}/server"
      log_info "Removed server/ directory."
    fi
    rm -f "${MAIN_DIR}/config/server.manifest" "${MAIN_DIR}/forge_run.sh" "${MAIN_DIR}/.stop_requested"
  fi

  if [[ "$remove_runtimes" == "true" && -d "${MAIN_DIR}/bin" ]]; then
    rm -rf "${MAIN_DIR}/bin"
    log_info "Removed bin/ runtimes."
  fi

  log_success "Uninstall complete. Backups (if any) remain safe in ${BACKUP_DIRECTORY:-backups}/."
  return 0
}
