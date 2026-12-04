#!/usr/bin/env bash
# =============================================================================
# lib/runtime.sh — Java (Adoptium 17/21/25), JVM tuning, and PHP runtime helpers
# =============================================================================

if [[ -n "${_MCSERVER_RUNTIME_SH_LOADED:-}" ]]; then
  return 0
fi
_MCSERVER_RUNTIME_SH_LOADED=1

# shellcheck source=lib/common.sh
source "${MAIN_DIR}/lib/common.sh"

# Determine required Java LTS version based on server type and Minecraft/software version
recommend_java_version() {
  local server_type="${1:-vanilla_java}"
  local mc_ver="${2:-latest}"

  # Respect explicit non-auto override
  if [[ -n "${JAVA_VERSION:-}" && "${JAVA_VERSION}" != "auto" ]]; then
    printf '%s\n' "$JAVA_VERSION"
    return 0
  fi

  case "$server_type" in
    powernukkitx)
      printf '21\n'
      return 0
      ;;
    bungeecord)
      printf '21\n'
      return 0
      ;;
    velocity)
      if [[ "$mc_ver" =~ ^4\. || "$mc_ver" == "latest" ]]; then
        printf '25\n'
      elif [[ "$mc_ver" =~ ^3\. ]]; then
        printf '21\n'
      else
        printf '17\n'
      fi
      return 0
      ;;
    sponge)
      if [[ "$mc_ver" =~ ^2[6-9]\. || "$mc_ver" =~ ^[3-9][0-9]\. ]]; then
        printf '25\n'
      else
        printf '21\n'
      fi
      return 0
      ;;
  esac

  if [[ -z "$mc_ver" || "$mc_ver" == "latest" || "$mc_ver" == "snapshot" ]]; then
    # Current Minecraft Java 26.x releases require Java 25
    printf '25\n'
    return 0
  fi

  # Strip prerelease suffixes
  local clean="${mc_ver%%-*}"
  local major=0 minor=0 patch=0
  IFS='.' read -r major minor patch <<< "$clean"
  major="${major:-0}"
  minor="${minor:-0}"
  patch="${patch:-0}"
  [[ "$major" =~ ^[0-9]+$ ]] || major=0
  [[ "$minor" =~ ^[0-9]+$ ]] || minor=0
  [[ "$patch" =~ ^[0-9]+$ ]] || patch=0

  # Year-based Minecraft releases (26.1+) require Java 25
  if (( major >= 26 )); then
    printf '25\n'
  elif (( major == 1 && (minor > 20 || (minor == 20 && patch >= 5)) )); then
    # Minecraft 1.20.5 - 1.21.x requires Java 21
    printf '21\n'
  elif (( major == 1 && minor >= 17 )); then
    # Minecraft 1.17 - 1.20.4 uses Java 17 (1.17 min 16, LTS 17)
    printf '17\n'
  else
    # Legacy versions; Java 17 (or user can override JAVA_VERSION=8/11)
    printf '17\n'
  fi
}

# Parse Java major version from a java executable (e.g. "21", "25", "17", "8")
get_java_major_version() {
  local java_bin="$1"
  [[ -x "$java_bin" ]] || return 1

  local ver_output
  ver_output=$("$java_bin" -version 2>&1 | head -n 1)
  if [[ "$ver_output" =~ \"([0-9]+)(\.([0-9]+))? ]]; then
    local first="${BASH_REMATCH[1]}"
    local second="${BASH_REMATCH[3]:-0}"
    if (( first == 1 )); then
      printf '%s\n' "$second"
    else
      printf '%s\n' "$first"
    fi
    return 0
  fi
  return 1
}

# Locate an already-installed Java binary matching the requested major version (or any if empty)
find_installed_java() {
  local req_major="${1:-}"
  local candidate detected

  # 1. Versioned bundled runtime: bin/java_bins/<major>/bin/java
  if [[ -n "$req_major" ]]; then
    candidate="${MAIN_DIR}/bin/java_bins/${req_major}/bin/java"
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  fi

  # 2. Current symlink or legacy bin/java_bins/bin/java
  for candidate in "${MAIN_DIR}/bin/java_bins/current/bin/java" "${MAIN_DIR}/bin/java_bins/bin/java"; do
    if [[ -x "$candidate" ]]; then
      if [[ -z "$req_major" ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
      detected=$(get_java_major_version "$candidate" 2>/dev/null || true)
      if [[ "$detected" == "$req_major" ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
    fi
  done

  # 3. Scan any installed version dirs in bin/java_bins/*
  local dir
  if [[ -d "${MAIN_DIR}/bin/java_bins" ]]; then
    for dir in "${MAIN_DIR}/bin/java_bins"/*; do
      candidate="${dir}/bin/java"
      [[ -x "$candidate" ]] || continue
      if [[ -z "$req_major" ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
      detected=$(get_java_major_version "$candidate" 2>/dev/null || true)
      if [[ "$detected" == "$req_major" ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
    done
  fi

  # 4. System Java fallback only if PREFER_BUNDLED_JAVA is not forced and major matches
  if [[ "${PREFER_BUNDLED_JAVA:-false}" != "true" ]] && command -v java &>/dev/null; then
    candidate=$(command -v java)
    if [[ -z "$req_major" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
    detected=$(get_java_major_version "$candidate" 2>/dev/null || true)
    if [[ "$detected" == "$req_major" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  fi

  return 1
}

# List installed bundled Java versions
list_installed_java_versions() {
  local dir candidate ver
  if [[ -d "${MAIN_DIR}/bin/java_bins" ]]; then
    for dir in "${MAIN_DIR}/bin/java_bins"/*; do
      [[ -d "$dir" && ! -L "$dir" ]] || continue
      candidate="${dir}/bin/java"
      if [[ -x "$candidate" ]]; then
        ver=$(get_java_major_version "$candidate" 2>/dev/null || basename "$dir")
        printf '%s:%s\n' "$ver" "$candidate"
      fi
    done
    if [[ -x "${MAIN_DIR}/bin/java_bins/bin/java" ]]; then
      ver=$(get_java_major_version "${MAIN_DIR}/bin/java_bins/bin/java" 2>/dev/null || printf 'unknown')
      printf '%s:%s\n' "$ver" "${MAIN_DIR}/bin/java_bins/bin/java"
    fi
  fi
}

# Download and install Adoptium OpenJDK LTS into bin/java_bins/<major>
install_java_runtime() {
  local major="${1:-25}"
  case "$major" in
    8|11|17|21|25) ;;
    *)
      log_error "Unsupported Java major version: $major (supported: 8, 11, 17, 21, 25)"
      return 1
      ;;
  esac

  local arch
  if ! arch=$(adoptium_arch); then
    log_error "Unsupported CPU architecture for Adoptium JDK: $(uname -m)"
    return 1
  fi

  check_disk_space_mb 450 "$MAIN_DIR" || return 1

  local api_url="https://api.adoptium.net/v3/assets/feature_releases/${major}/ga?architecture=${arch}&heap_size=normal&image_type=jdk&jvm_impl=hotspot&os=linux&page=0&page_size=1&project=jdk&sort_method=DEFAULT&sort_order=DESC&vendor=eclipse"
  log_info "Querying Adoptium API for Java ${major} (${arch})..."

  local json_payload
  if ! json_payload=$(http_get "$api_url" "application/json"); then
    log_error "Failed to query Adoptium API for Java ${major}."
    return 1
  fi

  local pkg_url pkg_sha256 pkg_name
  pkg_url=$(jq -r '.[0].binaries[0].package.link // empty' <<< "$json_payload")
  pkg_sha256=$(jq -r '.[0].binaries[0].package.checksum // empty' <<< "$json_payload")
  pkg_name=$(jq -r '.[0].binaries[0].package.name // "jdk.tar.gz"' <<< "$json_payload")

  if [[ -z "$pkg_url" || "$pkg_url" == "null" ]]; then
    log_error "No Adoptium Java ${major} download found for ${arch}."
    return 1
  fi

  local tmp_dir archive extract_dir target_dir
  tmp_dir=$(make_temp_dir "java-${major}")
  archive="${tmp_dir}/${pkg_name}"

  log_info "Downloading Java ${major} (${pkg_name})..."
  if ! download_file_verified "$pkg_url" "$archive" "$pkg_sha256" "sha256"; then
    return 1
  fi

  extract_dir="${tmp_dir}/extracted"
  if ! safe_extract_tar "$archive" "$extract_dir" 1; then
    log_error "Failed to extract Java ${major} archive."
    return 1
  fi

  if [[ ! -x "${extract_dir}/bin/java" ]]; then
    log_error "Extracted archive does not contain bin/java."
    return 1
  fi

  target_dir="${MAIN_DIR}/bin/java_bins/${major}"
  mkdir -p "${MAIN_DIR}/bin/java_bins"
  local staging="${MAIN_DIR}/bin/java_bins/.staging.${major}.$$"
  rm -rf "$staging"
  mv "$extract_dir" "$staging"
  if [[ -d "$target_dir" ]]; then
    rm -rf "$target_dir"
  fi
  mv "$staging" "$target_dir"

  # Maintain compatibility symlink bin/java_bins/current
  ln -sfn "$target_dir" "${MAIN_DIR}/bin/java_bins/current"

  local verified_ver
  verified_ver=$(get_java_major_version "${target_dir}/bin/java" 2>/dev/null || printf '%s' "$major")
  log_success "Java ${verified_ver} installed at ${target_dir}/bin/java"
  printf '%s\n' "${target_dir}/bin/java"
}

# Ensure Java runtime for requested major version exists (installs if missing and allowed)
ensure_java_runtime() {
  local req_major="${1:-25}"
  local auto_install="${2:-true}"

  local java_bin
  if java_bin=$(find_installed_java "$req_major"); then
    printf '%s\n' "$java_bin"
    return 0
  fi

  if [[ "$auto_install" != "true" ]]; then
    log_error "Java ${req_major} runtime not found and auto-install is disabled."
    return 1
  fi

  install_java_runtime "$req_major"
}

# Calculate conservative Xms / Xmx memory allocation in MB
# Prints "<xms_mb> <xmx_mb>"
calculate_jvm_memory() {
  local total_mb
  total_mb=$(get_total_ram_mb)

  local xmx_mb xms_mb
  if [[ "${JAVA_MAX_MEMORY:-auto}" =~ ^[0-9]+$ ]]; then
    xmx_mb="$JAVA_MAX_MEMORY"
  else
    # Reserve sufficient memory for OS, screen, playit, and Cloud Shell daemon
    local reserve_mb=512
    if is_cloud_shell; then
      if (( total_mb >= 8192 )); then
        reserve_mb=1536
      elif (( total_mb >= 4096 )); then
        reserve_mb=1024
      elif (( total_mb >= 2048 )); then
        reserve_mb=640
      else
        reserve_mb=512
      fi
    else
      if (( total_mb >= 8192 )); then
        reserve_mb=1024
      elif (( total_mb >= 4096 )); then
        reserve_mb=768
      else
        reserve_mb=512
      fi
    fi

    xmx_mb=$(( total_mb - reserve_mb ))
    if (( xmx_mb < 512 )); then
      xmx_mb=512
    fi
  fi

  if [[ "${JAVA_MIN_MEMORY:-auto}" =~ ^[0-9]+$ ]]; then
    xms_mb="$JAVA_MIN_MEMORY"
  else
    if is_cloud_shell; then
      # Start with 50% of Xmx in Cloud Shell to avoid immediate commit pressure
      xms_mb=$(( xmx_mb / 2 ))
      (( xms_mb < 512 )) && xms_mb=512
    else
      xms_mb="$xmx_mb"
    fi
  fi

  if (( xms_mb > xmx_mb )); then
    xms_mb="$xmx_mb"
  fi

  printf '%d %d\n' "$xms_mb" "$xmx_mb"
}

# Populate caller array variable with validated JVM flags for the target Java major version
build_jvm_flags_array() {
  local -n _out_flags="$1"
  local java_major="${2:-21}"
  local xms_mb="$3"
  local xmx_mb="$4"

  _out_flags=(
    "-Xms${xms_mb}M"
    "-Xmx${xmx_mb}M"
    "-Djava.net.preferIPv4Stack=true"
    "-XX:+UseG1GC"
    "-XX:+ParallelRefProcEnabled"
    "-XX:MaxGCPauseMillis=200"
    "-XX:+DisableExplicitGC"
  )

  # Java 25 supports CompactObjectHeaders (JEP 519 production in JDK 25)
  # Keep conservative unless user specifies custom JVM_ARGS
  if (( java_major >= 21 )) && ! is_cloud_shell; then
    _out_flags+=("-XX:+UnlockExperimentalVMOptions")
  fi

  if [[ -n "${JVM_ARGS:-}" ]]; then
    local -a extra=()
    read -r -a extra <<< "$JVM_ARGS"
    local arg
    for arg in "${extra[@]}"; do
      [[ -n "$arg" ]] && _out_flags+=("$arg")
    done
  fi
}

# Locate and validate PHP binary for PocketMine-MP 5
find_pocketmine_php() {
  local server_dir="${1:-${MAIN_DIR}/server}"
  local candidate
  for candidate in \
    "${server_dir}/bin/php7/bin/php" \
    "${server_dir}/bin/php/bin/php" \
    "${MAIN_DIR}/bin/php7/bin/php" \
    "${MAIN_DIR}/bin/php/bin/php"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  if command -v php &>/dev/null; then
    command -v php
    return 0
  fi

  return 1
}

validate_php_for_pocketmine() {
  local php_bin="$1"
  if [[ ! -x "$php_bin" ]]; then
    log_error "PHP binary is not executable: $php_bin"
    return 1
  fi

  local php_ver
  php_ver=$("$php_bin" -r 'echo PHP_MAJOR_VERSION . "." . PHP_MINOR_VERSION;' 2>/dev/null || true)
  if [[ ! "$php_ver" =~ ^[0-9]+\.[0-9]+$ ]]; then
    log_error "Failed to query PHP version from $php_bin"
    return 1
  fi

  local pmaj="${php_ver%%.*}"
  local pmin="${php_ver#*.}"
  if (( pmaj < 8 || (pmaj == 8 && pmin < 2) )); then
    log_error "PocketMine-MP 5 requires PHP >= 8.2, found PHP $php_ver at $php_bin"
    return 1
  fi

  local modules
  modules=$("$php_bin" -m 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)
  local -a required_exts=(curl ctype date gmp hash igbinary json leveldb mbstring openssl pcre phar pmmpthread reflection sockets spl yaml zip zlib)
  local -a missing_exts=()
  local ext
  for ext in "${required_exts[@]}"; do
    if ! grep -qx "$ext" <<< "$modules"; then
      missing_exts+=("$ext")
    fi
  done

  if (( ${#missing_exts[@]} > 0 )); then
    log_error "PHP at $php_bin is missing required PocketMine-MP extensions: ${missing_exts[*]}"
    return 1
  fi

  log_debug "Validated PHP $php_ver for PocketMine-MP at $php_bin"
  return 0
}
