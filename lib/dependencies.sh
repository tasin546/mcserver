#!/usr/bin/env bash
# =============================================================================
# lib/dependencies.sh — System dependency checking & Debian/Ubuntu installation
# =============================================================================

if [[ -n "${_MCSERVER_DEPS_SH_LOADED:-}" ]]; then
  return 0
fi
_MCSERVER_DEPS_SH_LOADED=1

# shellcheck source=lib/common.sh
source "${MAIN_DIR}/lib/common.sh"

_APT_UPDATED=0

run_privileged() {
  if (( EUID == 0 )); then
    "$@"
  elif command -v sudo &>/dev/null; then
    sudo "$@"
  else
    log_error "Root privileges or 'sudo' required to run: $*"
    return 1
  fi
}

check_os_compatibility() {
  detect_os_info
  case "${OS_ID,,}" in
    ubuntu|debian|raspbian|pop|linuxmint)
      log_debug "Detected compatible OS: $OS_PRETTY ($OS_ID $OS_VERSION)"
      return 0
      ;;
    *)
      log_warn "Detected OS '$OS_PRETTY' ($OS_ID). Debian/Ubuntu is officially supported; package auto-install may require manual setup."
      return 0
      ;;
  esac
}

# Check and install only missing commands via apt-get (if available)
ensure_commands() {
  local -a missing=()
  local cmd
  for cmd in "$@"; do
    if ! command -v "$cmd" &>/dev/null; then
      missing+=("$cmd")
    fi
  done

  if (( ${#missing[@]} == 0 )); then
    return 0
  fi

  log_info "Missing dependencies detected: ${missing[*]}"

  if ! command -v apt-get &>/dev/null; then
    log_error "apt-get is not available. Please install manually: ${missing[*]}"
    return 1
  fi

  local -a pkgs=()
  for cmd in "${missing[@]}"; do
    case "$cmd" in
      gpg) pkgs+=(gnupg) ;;
      *)   pkgs+=("$cmd") ;;
    esac
  done

  if (( _APT_UPDATED == 0 )); then
    log_info "Updating apt package index..."
    if ! run_privileged env DEBIAN_FRONTEND=noninteractive apt-get update -qq; then
      log_error "Failed to update apt package index."
      return 1
    fi
    _APT_UPDATED=1
  fi

  log_info "Installing packages: ${pkgs[*]}"
  if ! run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}"; then
    log_error "Failed to install required packages: ${pkgs[*]}"
    return 1
  fi

  # Verify commands now resolve
  local still_missing=()
  for cmd in "${missing[@]}"; do
    if ! command -v "$cmd" &>/dev/null; then
      still_missing+=("$cmd")
    fi
  done

  if (( ${#still_missing[@]} > 0 )); then
    log_error "Dependencies still missing after installation: ${still_missing[*]}"
    return 1
  fi

  log_success "Dependencies installed: ${pkgs[*]}"
  return 0
}

# Install Playit.gg via official APT repository
install_playit_ppa() {
  if command -v playit &>/dev/null; then
    log_debug "playit is already installed: $(command -v playit)"
    return 0
  fi

  ensure_commands curl gpg || return 1

  if ! command -v apt-get &>/dev/null; then
    log_error "apt-get not found; install playit manually from https://playit.gg/download/linux"
    return 1
  fi

  log_info "Installing Playit.gg from official PPA..."
  local tmp_key
  tmp_key=$(make_temp_file "playit-key")
  if ! http_get "https://playit-cloud.github.io/ppa/key.gpg" > "$tmp_key"; then
    log_error "Failed to download Playit.gg GPG key."
    return 1
  fi

  local keyring="/usr/share/keyrings/playit-cloud.gpg"
  if ! run_privileged mkdir -p /usr/share/keyrings; then
    log_error "Failed to create /usr/share/keyrings."
    return 1
  fi

  if ! gpg --dearmor < "$tmp_key" | run_privileged tee "$keyring" >/dev/null; then
    log_error "Failed to import Playit.gg GPG key."
    return 1
  fi
  run_privileged chmod 0644 "$keyring" 2>/dev/null || true

  local repo_line="deb [signed-by=${keyring}] https://playit-cloud.github.io/ppa/data ./"
  if ! printf '%s\n' "$repo_line" | run_privileged tee /etc/apt/sources.list.d/playit-cloud.list >/dev/null; then
    log_error "Failed to configure Playit.gg APT repository."
    return 1
  fi

  if ! run_privileged env DEBIAN_FRONTEND=noninteractive apt-get update -qq; then
    log_error "apt-get update failed after adding Playit.gg PPA."
    return 1
  fi
  _APT_UPDATED=1

  if ! run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq playit; then
    log_error "Failed to install playit package."
    return 1
  fi

  if command -v playit &>/dev/null; then
    log_success "Playit.gg installed successfully!"
    return 0
  fi

  log_error "playit binary still not found after installation."
  return 1
}
