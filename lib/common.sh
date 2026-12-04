#!/usr/bin/env bash
# =============================================================================
# lib/common.sh — Core utilities, environment detection, safe I/O & downloads
# =============================================================================

if [[ -n "${_MCSERVER_COMMON_SH_LOADED:-}" ]]; then
  return 0
fi
_MCSERVER_COMMON_SH_LOADED=1

# Resolve project root reliably even when invoked from subdirectories
resolve_main_dir() {
  local caller_path="${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}"
  local dir
  dir="$(cd -P "$(dirname "$caller_path")" && pwd)"
  if [[ "$(basename "$dir")" == "lib" || "$(basename "$dir")" == "JavaInstallScripts" || "$(basename "$dir")" == "BedrockInstallScripts" ]]; then
    dir="$(cd -P "$dir/.." && pwd)"
  fi
  printf '%s\n' "$dir"
}

if [[ -z "${MAIN_DIR:-}" ]]; then
  MAIN_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  export MAIN_DIR
fi

# Source logging helper if not already loaded
# shellcheck source=lib/logging.sh
source "${MAIN_DIR}/lib/logging.sh"

# Track temp artifacts created during script execution for cleanup
declare -a _MCSERVER_TEMP_PATHS=()

register_temp_path() {
  local p="$1"
  [[ -n "$p" ]] && _MCSERVER_TEMP_PATHS+=("$p")
}

cleanup_temp_paths() {
  local p
  for p in "${_MCSERVER_TEMP_PATHS[@]}"; do
    if [[ -n "$p" && "$p" != "/" ]]; then
      rm -rf "$p" 2>/dev/null || true
    fi
  done
  _MCSERVER_TEMP_PATHS=()
}

make_temp_file() {
  local prefix="${1:-mcserver}"
  local f
  f=$(mktemp "${TMPDIR:-/tmp}/${prefix}.XXXXXX")
  register_temp_path "$f"
  printf '%s\n' "$f"
}

make_temp_dir() {
  local prefix="${1:-mcserver}"
  local d
  d=$(mktemp -d "${TMPDIR:-/tmp}/${prefix}.XXXXXX")
  register_temp_path "$d"
  printf '%s\n' "$d"
}

# Detect if running inside Google Cloud Shell
is_cloud_shell() {
  if [[ "${CLOUD_SHELL:-}" == "true" || -n "${DEVSHELL_PROJECT_ID:-}" || -d "/google/devshell" || -d "/google/bin" ]]; then
    return 0
  fi
  return 1
}

# Detect normalized CPU architecture
detect_arch() {
  local machine
  machine=$(uname -m)
  case "$machine" in
    x86_64|amd64)   printf 'x64\n' ;;
    aarch64|arm64)  printf 'aarch64\n' ;;
    armv7l|armhf)   printf 'armv7l\n' ;;
    *)              printf '%s\n' "$machine" ;;
  esac
}

# Return architecture token used by Adoptium API
adoptium_arch() {
  local arch
  arch=$(detect_arch)
  case "$arch" in
    x64|aarch64) printf '%s\n' "$arch" ;;
    *)           return 1 ;;
  esac
}

# Detect Linux OS ID and version cleanly without executing os-release
detect_os_info() {
  OS_ID="unknown"
  OS_VERSION="unknown"
  OS_PRETTY="Linux"
  if [[ -r /etc/os-release ]]; then
    local line key val
    while IFS='=' read -r key val; do
      val="${val%\"}"
      val="${val#\"}"
      case "$key" in
        ID)          OS_ID="$val" ;;
        VERSION_ID)  OS_VERSION="$val" ;;
        PRETTY_NAME) OS_PRETTY="$val" ;;
      esac
    done < /etc/os-release
  fi
  export OS_ID OS_VERSION OS_PRETTY
}

# Memory in MB (total / available)
get_total_ram_mb() {
  local mem_kb=0
  if [[ -r /proc/meminfo ]]; then
    while IFS=': ' read -r key val _; do
      if [[ "$key" == "MemTotal" ]]; then
        mem_kb="$val"
        break
      fi
    done < /proc/meminfo
  fi
  if [[ "$mem_kb" =~ ^[0-9]+$ ]] && (( mem_kb > 0 )); then
    printf '%d\n' $(( mem_kb / 1024 ))
  else
    printf '1024\n'
  fi
}

get_available_disk_mb() {
  local target="${1:-$MAIN_DIR}"
  [[ -e "$target" ]] || target="$MAIN_DIR"
  local avail_kb
  avail_kb=$(df -Pk "$target" 2>/dev/null | awk 'NR==2 {print $4}')
  if [[ "$avail_kb" =~ ^[0-9]+$ ]]; then
    printf '%d\n' $(( avail_kb / 1024 ))
  else
    printf '0\n'
  fi
}

check_disk_space_mb() {
  local required_mb="${1:-512}"
  local target="${2:-$MAIN_DIR}"
  local avail_mb
  avail_mb=$(get_available_disk_mb "$target")
  if (( avail_mb < required_mb )); then
    log_error "Insufficient disk space at $target: ${avail_mb}MB available, ${required_mb}MB required."
    return 1
  fi
  return 0
}

# Validate relative or absolute path has no traversal or root target
validate_safe_subpath() {
  local p="$1"
  if [[ -z "$p" || "$p" == "/" || "$p" == "." || "$p" == ".." ]]; then
    return 1
  fi
  if [[ "$p" == *".."* || "$p" == *$'\n'* ]]; then
    return 1
  fi
  return 0
}

# Resolve path relative to MAIN_DIR if not absolute
resolve_project_path() {
  local p="$1"
  if [[ "$p" == /* ]]; then
    printf '%s\n' "$p"
  else
    printf '%s/%s\n' "$MAIN_DIR" "$p"
  fi
}

# Atomic write via temp file in same directory + mv
atomic_write_file() {
  local dest="$1"
  local content="$2"
  local mode="${3:-0644}"
  local parent
  parent=$(dirname "$dest")
  mkdir -p "$parent"
  local tmp
  tmp=$(mktemp "${parent}/.tmp.XXXXXX")
  printf '%s' "$content" > "$tmp"
  chmod "$mode" "$tmp"
  mv -f "$tmp" "$dest"
}

# Acquire non-blocking or timed exclusive flock on a lock file descriptor
# Usage: acquire_lock <lock_file> <fd_var> [timeout_sec]
acquire_lock() {
  local lock_file="$1"
  local timeout_sec="${2:-5}"
  mkdir -p "$(dirname "$lock_file")"
  exec 9>"$lock_file"
  if command -v flock &>/dev/null; then
    if ! flock -w "$timeout_sec" 9; then
      exec 9>&-
      return 1
    fi
  fi
  return 0
}

release_lock() {
  exec 9>&- 2>/dev/null || true
}

# Check HTTPS URL safety
require_https_url() {
  local url="$1"
  if [[ ! "$url" =~ ^https:// ]]; then
    log_error "Refusing non-HTTPS URL: $url"
    return 1
  fi
  return 0
}

# Fetch text/JSON from HTTPS URL with retries and timeouts (never disables TLS)
http_get() {
  local url="$1"
  local accept_header="${2:-}"
  require_https_url "$url" || return 1

  local -a args=(
    --fail
    --silent
    --show-error
    --location
    --connect-timeout 15
    --max-time 60
    --retry 3
    --retry-delay 2
    --user-agent "mcserverV4/4.0"
  )
  if [[ -n "$accept_header" ]]; then
    args+=(--header "Accept: $accept_header")
  fi

  curl "${args[@]}" "$url"
}

# Download file safely to temp path, verify non-empty and optional checksum, then move atomically
download_file_verified() {
  local url="$1"
  local dest="$2"
  local expected_hash="${3:-}"
  local hash_algo="${4:-sha256}"

  require_https_url "$url" || return 1
  mkdir -p "$(dirname "$dest")"
  local tmp_file
  tmp_file=$(mktemp "$(dirname "$dest")/.dl.XXXXXX")

  local rc=0
  if command -v curl &>/dev/null; then
    local -a curl_args=(
      --fail
      --location
      --show-error
      --silent
      --connect-timeout 15
      --max-time 600
      --retry 3
      --retry-delay 2
      --user-agent "mcserverV4/4.0"
      --output "$tmp_file"
    )
    if [[ -s "$tmp_file" ]]; then
      curl_args+=(--continue-at -)
    fi
    curl "${curl_args[@]}" "$url" || rc=$?
  elif command -v wget &>/dev/null; then
    wget -q -c --tries=3 --timeout=30 -O "$tmp_file" "$url" || rc=$?
  else
    rm -f "$tmp_file"
    log_error "Neither curl nor wget is available for downloading."
    return 1
  fi

  if (( rc != 0 )) || [[ ! -s "$tmp_file" ]]; then
    rm -f "$tmp_file"
    log_error "Download failed or produced an empty file: $url"
    return 1
  fi

  if [[ -n "$expected_hash" ]]; then
    if ! verify_file_checksum "$tmp_file" "$expected_hash" "$hash_algo"; then
      rm -f "$tmp_file"
      return 1
    fi
  fi

  mv -f "$tmp_file" "$dest"
  return 0
}

verify_file_checksum() {
  local file_path="$1"
  local expected_hash="${2,,}"
  local algo="${3:-sha256}"
  local actual_hash=""

  if [[ ! -f "$file_path" ]]; then
    log_error "Checksum verification failed: file not found: $file_path"
    return 1
  fi

  case "$algo" in
    sha256)
      if command -v sha256sum &>/dev/null; then
        actual_hash=$(sha256sum "$file_path" | awk '{print $1}')
      elif command -v shasum &>/dev/null; then
        actual_hash=$(shasum -a 256 "$file_path" | awk '{print $1}')
      else
        log_warn "sha256sum not found; skipping SHA-256 verification."
        return 0
      fi
      ;;
    sha1)
      if command -v sha1sum &>/dev/null; then
        actual_hash=$(sha1sum "$file_path" | awk '{print $1}')
      elif command -v shasum &>/dev/null; then
        actual_hash=$(shasum -a 1 "$file_path" | awk '{print $1}')
      else
        log_warn "sha1sum not found; skipping SHA-1 verification."
        return 0
      fi
      ;;
    *)
      log_error "Unsupported checksum algorithm: $algo"
      return 1
      ;;
  esac

  actual_hash="${actual_hash,,}"
  if [[ "$actual_hash" != "$expected_hash" ]]; then
    log_error "Checksum mismatch ($algo) for $(basename "$file_path"): expected $expected_hash, got $actual_hash"
    return 1
  fi

  log_debug "Verified $algo checksum for $(basename "$file_path")."
  return 0
}

# Safely extract tar.gz without allowing path traversal or dangerous symlinks
safe_extract_tar() {
  local archive="$1"
  local dest_dir="$2"
  local strip_components="${3:-0}"

  if [[ ! -f "$archive" ]]; then
    log_error "Archive not found: $archive"
    return 1
  fi

  # Inspect archive entries for path traversal or absolute paths before extracting
  local entry
  while IFS= read -r entry; do
    if [[ "$entry" == /* || "$entry" == *".."* ]]; then
      log_error "Unsafe path entry detected in archive: $entry"
      return 1
    fi
  done < <(tar -tzf "$archive" 2>/dev/null)

  mkdir -p "$dest_dir"
  local -a tar_args=(-xzf "$archive" -C "$dest_dir" --no-same-owner)
  if (( strip_components > 0 )); then
    tar_args+=(--strip-components="$strip_components")
  fi
  tar "${tar_args[@]}"
}

# Safely extract zip without path traversal
safe_extract_zip() {
  local archive="$1"
  local dest_dir="$2"

  if [[ ! -f "$archive" ]]; then
    log_error "Zip archive not found: $archive"
    return 1
  fi
  if ! command -v unzip &>/dev/null; then
    log_error "unzip is required to extract $archive"
    return 1
  fi

  local entry
  while IFS= read -r entry; do
    if [[ "$entry" == /* || "$entry" == *".."* ]]; then
      log_error "Unsafe path entry detected in zip: $entry"
      return 1
    fi
  done < <(unzip -Z1 "$archive" 2>/dev/null)

  mkdir -p "$dest_dir"
  unzip -o -q "$archive" -d "$dest_dir"
}

# Confirm destructive action (supports NON_INTERACTIVE=1 / AUTO_CONFIRM=1)
confirm_action() {
  local prompt="$1"
  local default_no="${2:-true}"

  if [[ "${AUTO_CONFIRM:-false}" == "true" ]]; then
    return 0
  fi
  if [[ "${NON_INTERACTIVE:-false}" == "true" ]]; then
    return 1
  fi

  local reply
  if [[ "$default_no" == "true" ]]; then
    read -rp "$prompt [y/N]: " reply
    [[ "${reply,,}" == "y" || "${reply,,}" == "yes" ]]
  else
    read -rp "$prompt [Y/n]: " reply
    [[ -z "$reply" || "${reply,,}" == "y" || "${reply,,}" == "yes" ]]
  fi
}

# Compare dotted version strings (handles both 1.21.11 and 26.3 cleanly)
# Prints the highest version from stdin lines
pick_highest_semver() {
  awk -F'[.-]' '
  {
    raw = $0
    # Strip trailing prerelease markers for numeric comparison, prefer stable on tie
    is_pre = (raw ~ /-(rc|pre|alpha|beta|SNAPSHOT)/) ? 1 : 0
    clean = raw
    sub(/-.*/, "", clean)
    n = split(clean, p, ".")
    k1 = (n >= 1 && p[1] ~ /^[0-9]+$/) ? p[1] + 0 : 0
    k2 = (n >= 2 && p[2] ~ /^[0-9]+$/) ? p[2] + 0 : 0
    k3 = (n >= 3 && p[3] ~ /^[0-9]+$/) ? p[3] + 0 : 0
    k4 = (n >= 4 && p[4] ~ /^[0-9]+$/) ? p[4] + 0 : 0
    printf "%06d %06d %06d %06d %d %s\n", k1, k2, k3, k4, (1 - is_pre), raw
  }' | sort -n | tail -n 1 | awk '{print $6}'
}

# Resolve a GitHub release asset URL and tag via API with HTML redirect fallback
# Usage: github_resolve_release_asset <owner/repo> <version_or_latest> <asset_regex>
# Prints "<tag>|<url>"
github_resolve_release_asset() {
  local repo="$1"
  local version="${2:-latest}"
  local asset_regex="$3"

  local api_url tag="" asset_url=""
  if [[ "$version" == "latest" || -z "$version" ]]; then
    api_url="https://api.github.com/repos/${repo}/releases/latest"
  else
    api_url="https://api.github.com/repos/${repo}/releases/tags/${version}"
  fi

  local api_json=""
  if api_json=$(http_get "$api_url" "application/vnd.github+json" 2>/dev/null); then
    tag=$(jq -r '.tag_name // empty' <<< "$api_json")
    asset_url=$(jq -r --arg re "$asset_regex" '.assets[]? | select(.name | test($re)) | .browser_download_url' <<< "$api_json" | head -n 1)
    if [[ -n "$tag" && -n "$asset_url" ]]; then
      printf '%s|%s\n' "$tag" "$asset_url"
      return 0
    fi
  fi

  # Fallback when GitHub API is rate-limited (common on shared Cloud Shell NAT)
  if [[ "$version" == "latest" || -z "$version" ]]; then
    local resolved_url
    resolved_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' --user-agent "mcserverV4/4.0" "https://github.com/${repo}/releases/latest" 2>/dev/null || true)
    tag="${resolved_url##*/}"
  else
    tag="$version"
  fi

  [[ -n "$tag" && "$tag" != "latest" ]] || return 1

  local expanded_html rel_path
  expanded_html=$(http_get "https://github.com/${repo}/releases/expanded_assets/${tag}" 2>/dev/null || true)
  rel_path=$(grep -oE "href=\"/${repo}/releases/download/[^\"]+\"" <<< "$expanded_html" | sed -E 's/^href="([^"]+)"$/\1/' | grep -E "$asset_regex" | head -n 1 || true)

  if [[ -n "$rel_path" ]]; then
    printf '%s|https://github.com%s\n' "$tag" "$rel_path"
    return 0
  fi

  return 1
}
