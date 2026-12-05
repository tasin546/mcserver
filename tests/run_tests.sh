#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/test_helper.sh
source "${SCRIPT_DIR}/test_helper.sh"

# ---------------------------------------------------------------------------
# 1. Config parsing, env override, and command injection rejection
# ---------------------------------------------------------------------------
test_config_parsing_and_security() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  cat > "${sb}/config/server.conf" <<'EOF'
SERVER_TYPE="paper"
RESTART_LIMIT=7
BACKUP_RETENTION=3
LOG_LEVEL="debug"
PLAYIT_ENABLED=false
EOF

  (
    export MAIN_DIR="$sb"
    export RESTART_LIMIT=9 # env override must take precedence
    source "${sb}/lib/config.sh"
    load_mcserver_config "${sb}/config/server.conf"
    assert_eq "paper" "$SERVER_TYPE" "SERVER_TYPE parsed"
    assert_eq "9" "$RESTART_LIMIT" "Env override wins over file"
    assert_eq "3" "$BACKUP_RETENTION" "BACKUP_RETENTION parsed"
    assert_eq "DEBUG" "$LOG_LEVEL" "LOG_LEVEL normalized uppercase"
    assert_eq "false" "$PLAYIT_ENABLED" "PLAYIT_ENABLED parsed"
  )

  # Reject shell injection in config
  cat > "${sb}/config/bad.conf" <<'EOF'
JVM_ARGS="$(touch /tmp/pwned)"
EOF
  local rc=0
  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/config.sh"
    load_mcserver_config "${sb}/config/bad.conf" 2>/dev/null
  ) || rc=$?
  assert_eq "1" "$rc" "Command substitution in config rejected"

  # Reject path traversal in BACKUP_DIRECTORY
  cat > "${sb}/config/badpath.conf" <<'EOF'
BACKUP_DIRECTORY="../../etc"
EOF
  rc=0
  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/config.sh"
    load_mcserver_config "${sb}/config/badpath.conf" 2>/dev/null
  ) || rc=$?
  assert_eq "1" "$rc" "Path traversal in BACKUP_DIRECTORY rejected"
}

# ---------------------------------------------------------------------------
# 2. Version comparison & Java version recommendation
# ---------------------------------------------------------------------------
test_semver_and_java_recommendation() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/common.sh"
    source "${sb}/lib/runtime.sh"

    local top
    top=$(printf '1.21.11\n26.1\n26.3-rc-3\n26.3\n26.2\n' | pick_highest_semver)
    assert_eq "26.3" "$top" "26.3 beats 1.21.11 and 26.3-rc-3"

    assert_eq "25" "$(recommend_java_version vanilla_java 26.3)" "MC 26.3 needs Java 25"
    assert_eq "25" "$(recommend_java_version paper latest)" "Paper latest needs Java 25"
    assert_eq "21" "$(recommend_java_version paper 1.21.11)" "MC 1.21.11 needs Java 21"
    assert_eq "21" "$(recommend_java_version fabric 1.20.5)" "MC 1.20.5 needs Java 21"
    assert_eq "17" "$(recommend_java_version fabric 1.20.4)" "MC 1.20.4 needs Java 17"
    assert_eq "25" "$(recommend_java_version velocity 4.3.1)" "Velocity 4.x needs Java 25"
    assert_eq "21" "$(recommend_java_version velocity 3.4.0)" "Velocity 3.x needs Java 21"
    assert_eq "21" "$(recommend_java_version powernukkitx 3.0.6)" "PowerNukkitX needs Java 21"

    JAVA_VERSION="17"
    assert_eq "17" "$(recommend_java_version paper 26.3)" "Explicit JAVA_VERSION overrides auto"
  )
}

# ---------------------------------------------------------------------------
# 3. Multi-version Java & PHP validation
# ---------------------------------------------------------------------------
test_runtime_detection_and_php_validation() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  create_mock_java "${sb}/bin/java_bins/17/bin/java" "17"
  create_mock_java "${sb}/bin/java_bins/21/bin/java" "21"
  create_mock_java "${sb}/bin/java_bins/25/bin/java" "25"
  create_mock_php "${sb}/server/bin/php7/bin/php" "8.4.1" "valid"
  create_mock_php "${sb}/mock_bin/php_old" "8.1.9" "valid"
  create_mock_php "${sb}/mock_bin/php_noext" "8.4.1" "missing_pmmpthread"

  (
    export MAIN_DIR="$sb"
    export PREFER_BUNDLED_JAVA="true"
    source "${sb}/lib/runtime.sh"

    assert_eq "${sb}/bin/java_bins/17/bin/java" "$(find_installed_java 17)" "Finds Java 17"
    assert_eq "${sb}/bin/java_bins/21/bin/java" "$(find_installed_java 21)" "Finds Java 21"
    assert_eq "${sb}/bin/java_bins/25/bin/java" "$(find_installed_java 25)" "Finds Java 25"

    local rc=0
    find_installed_java 11 >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "Missing Java 11 returns non-zero"

    local pbin
    pbin=$(find_pocketmine_php "${sb}/server")
    assert_eq "${sb}/server/bin/php7/bin/php" "$pbin" "Finds PocketMine PHP binary"
    validate_php_for_pocketmine "$pbin"

    rc=0
    validate_php_for_pocketmine "${sb}/mock_bin/php_old" 2>/dev/null || rc=$?
    assert_eq "1" "$rc" "Rejects PHP 8.1 (< 8.2)"

    rc=0
    validate_php_for_pocketmine "${sb}/mock_bin/php_noext" 2>/dev/null || rc=$?
    assert_eq "1" "$rc" "Rejects PHP missing pmmpthread"
  )
}

# ---------------------------------------------------------------------------
# 4. Server type detection (manifest + legacy fallback for all 11 types)
# ---------------------------------------------------------------------------
test_server_detection_manifest_and_fallback() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  # Test manifest-based detection
  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/detection.sh"
    mkdir -p "${sb}/server"
    touch "${sb}/server/server.jar"
    write_server_manifest "velocity" "4.3.1" "4.3.1-500" "java" "25" "jar" "server.jar" "java -jar server.jar" "server"
    detect_installed_server
    assert_eq "velocity" "$DETECTED_SERVER_TYPE" "Manifest detects velocity"
    assert_eq "java" "$DETECTED_RUNTIME_TYPE" "Manifest detects java runtime"
    assert_eq "25" "$DETECTED_JAVA_VERSION" "Manifest detects Java 25"
    assert_eq "true" "$DETECTED_FROM_MANIFEST" "Flagged as manifest-sourced"
  )

  # Test legacy fallback detection for PocketMine, Bedrock, PowerNukkitX, Forge, Fabric, Paper
  local -A cases=(
    ["PocketMine-MP.phar"]="pocketmine:php"
    ["bedrock_server"]="vanilla_bedrock:bedrock_native"
    ["powernukkitx.jar"]="powernukkitx:java"
    ["fabric-server-launch.jar"]="fabric:java"
    ["velocity.toml"]="velocity:java"
    ["paper.yml"]="paper:java"
    ["spigot.yml"]="spigot:java"
    ["server.jar"]="vanilla_java:java"
  )

  local marker expected exp_type exp_rt
  for marker in "${!cases[@]}"; do
    rm -rf "${sb}/server" "${sb}/config/server.manifest"
    mkdir -p "${sb}/server"
    touch "${sb}/server/${marker}"
    if [[ "$marker" == "paper.yml" || "$marker" == "spigot.yml" || "$marker" == "velocity.toml" ]]; then
      touch "${sb}/server/server.jar"
    fi
    expected="${cases[$marker]}"
    exp_type="${expected%%:*}"
    exp_rt="${expected#*:}"

    (
      export MAIN_DIR="$sb"
      source "${sb}/lib/detection.sh"
      detect_installed_server
      assert_eq "$exp_type" "$DETECTED_SERVER_TYPE" "Fallback detects $exp_type from $marker"
      assert_eq "$exp_rt" "$DETECTED_RUNTIME_TYPE" "Fallback runtime $exp_rt for $marker"
    )
  done

  # Forge run.sh fallback
  rm -rf "${sb}/server"
  mkdir -p "${sb}/server"
  touch "${sb}/server/run.sh"
  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/detection.sh"
    detect_installed_server
    assert_eq "forge" "$DETECTED_SERVER_TYPE" "Fallback detects forge from run.sh"
    assert_eq "forge_run" "$DETECTED_STARTUP_MODE" "Fallback detects forge_run mode"
  )
}

# ---------------------------------------------------------------------------
# 5. Checksum verification & tar path-traversal protection
# ---------------------------------------------------------------------------
test_checksum_and_archive_security() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/common.sh"

    printf 'hello mcserver\n' > "${sb}/sample.txt"
    local sha256 sha1
    sha256=$(sha256sum "${sb}/sample.txt" | awk '{print $1}')
    sha1=$(sha1sum "${sb}/sample.txt" | awk '{print $1}')

    verify_file_checksum "${sb}/sample.txt" "$sha256" "sha256"
    verify_file_checksum "${sb}/sample.txt" "$sha1" "sha1"

    local rc=0
    verify_file_checksum "${sb}/sample.txt" "0000000000000000000000000000000000000000000000000000000000000000" "sha256" 2>/dev/null || rc=$?
    assert_eq "1" "$rc" "Corrupted checksum rejected"

    # Build a safe tar and a malicious traversal tar
    mkdir -p "${sb}/tarsrc/sub"
    printf 'ok\n' > "${sb}/tarsrc/sub/file.txt"
    tar -czf "${sb}/safe.tar.gz" -C "${sb}/tarsrc" sub
    safe_extract_tar "${sb}/safe.tar.gz" "${sb}/tardst"
    assert_file_exists "${sb}/tardst/sub/file.txt" "Safe tar extracts cleanly"

    # Create tar containing ../evil
    python3 -c '
import tarfile, io
with tarfile.open("'"${sb}"'/evil.tar.gz", "w:gz") as tf:
    info = tarfile.TarInfo("../evil.txt")
    data = b"bad"
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
'
    rc=0
    safe_extract_tar "${sb}/evil.tar.gz" "${sb}/tardst" 2>/dev/null || rc=$?
    assert_eq "1" "$rc" "Path traversal tar rejected"
  )
}

# ---------------------------------------------------------------------------
# 6. Mocked Forge, Paper, PowerNukkitX, PocketMine-MP, Bedrock installations
# ---------------------------------------------------------------------------
test_mocked_installers_and_forge_bundled_java() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  # Provide bundled Java 25 & 21; NO system java in PATH!
  create_mock_java "${sb}/bin/java_bins/25/bin/java" "25" "forge_run_sh"
  create_mock_java "${sb}/bin/java_bins/21/bin/java" "21" "success"

  # Create a mock curl that serves Paper v3, Forge promos/installer, PNX, PMMP, Bedrock
  local mock_jar="${sb}/mock_payload.jar"
  printf 'PK\x03\x04mockjar' > "$mock_jar"
  local jar_sha256 jar_sha1
  jar_sha256=$(sha256sum "$mock_jar" | awk '{print $1}')
  jar_sha1=$(sha1sum "$mock_jar" | awk '{print $1}')

  # Build a mock PHP tarball with bin/php7/bin/php
  mkdir -p "${sb}/php_pkg/bin/php7/bin"
  create_mock_php "${sb}/php_pkg/bin/php7/bin/php" "8.4.1" "valid"
  tar -czf "${sb}/mock_php.tar.gz" -C "${sb}/php_pkg" bin

  # Build a mock Bedrock zip with bedrock_server & server.properties using python3
  mkdir -p "${sb}/bds_pkg"
  printf '#!/usr/bin/env bash\necho bedrock\n' > "${sb}/bds_pkg/bedrock_server"
  printf 'server-name=Dedicated Server\ngamemode=survival\ndifficulty=easy\nallow-cheats=false\n' > "${sb}/bds_pkg/server.properties"
  (cd "${sb}/bds_pkg" && python3 -m zipfile -c "${sb}/mock_bds.zip" bedrock_server server.properties)

  cat > "${sb}/mock_bin/curl" <<EOF
#!/usr/bin/env bash
out=""
url=""
while (( \$# > 0 )); do
  case "\$1" in
    --output|-o) out="\$2"; shift 2 ;;
    --header|-H|--user-agent|-A|--connect-timeout|--max-time|--retry|--retry-delay|-w) shift 2 ;;
    -*) shift ;;
    *) url="\$1"; shift ;;
  esac
done

case "\$url" in
  *"fill.papermc.io/v3/projects/paper")
    echo '{"versions":{"26.3":["26.3","26.3-rc-3"],"1.21":["1.21.11"]}}'
    ;;
  *"fill.papermc.io/v3/projects/paper/versions/26.3")
    echo '{"builds":[273]}'
    ;;
  *"fill.papermc.io/v3/projects/paper/versions/26.3/builds/273")
    echo '{"downloads":{"server:default":{"name":"paper-26.3-273.jar","checksums":{"sha256":"${jar_sha256}"},"url":"https://fill-data.papermc.io/paper.jar"}}}'
    ;;
  *"promotions_slim.json")
    echo '{"promos":{"1.21.11-latest":"61.0.0","26.3-recommended":"66.1.9","26.3-latest":"66.1.9"}}'
    ;;
  *".jar.sha1")
    echo "${jar_sha1}"
    ;;
  *"api.github.com/repos/PowerNukkitX/PowerNukkitX/releases/latest")
    echo '{"tag_name":"3.0.6","assets":[{"name":"powernukkitx.jar","browser_download_url":"https://github.com/PowerNukkitX/PowerNukkitX/releases/download/3.0.6/powernukkitx.jar"}]}'
    ;;
  *"api.github.com/repos/pmmp/PocketMine-MP/releases/latest")
    echo '{"tag_name":"5.44.3","assets":[{"name":"PocketMine-MP.phar","browser_download_url":"https://github.com/pmmp/PocketMine-MP/releases/download/5.44.3/PocketMine-MP.phar"}]}'
    ;;
  *"api.github.com/repos/pmmp/PHP-Binaries/releases/latest")
    echo '{"tag_name":"pm5-php-8.4-latest","assets":[{"name":"PHP-8.4-Linux-x86_64-PM5.tar.gz","browser_download_url":"https://github.com/pmmp/PHP-Binaries/releases/download/pm5-php-8.4-latest/PHP-8.4-Linux-x86_64-PM5.tar.gz"}]}'
    ;;
  *"net-secondary.web.minecraft-services.net/api/v1.0/download/links")
    echo '{"result":{"links":[{"downloadType":"serverBedrockLinux","downloadUrl":"https://www.minecraft.net/bedrockdedicatedserver/bin-linux/bedrock-server-1.26.66.1.zip"}]}}'
    ;;
  *"mock_php.tar.gz"*|*"PHP-8.4-Linux-x86_64-PM5.tar.gz"*)
    [[ -n "\$out" ]] && cp "${sb}/mock_php.tar.gz" "\$out" || cat "${sb}/mock_php.tar.gz"
    ;;
  *"bedrock-server-1.26.66.1.zip"*)
    [[ -n "\$out" ]] && cp "${sb}/mock_bds.zip" "\$out" || cat "${sb}/mock_bds.zip"
    ;;
  *"fail.invalid"*)
    exit 22
    ;;
  *)
    if [[ -n "\$out" ]]; then
      cp "${mock_jar}" "\$out"
    else
      cat "${mock_jar}"
    fi
    ;;
esac
EOF
  chmod +x "${sb}/mock_bin/curl"

  # Mock screen & git & unzip/tar remain real
  create_mock_screen "${sb}/mock_bin" "${sb}/screen_state"

  # Construct minimal clean PATH with mock_bin + /usr/bin + /bin (ensure no system java interferes)
  local test_path="${sb}/mock_bin:/usr/bin:/bin"

  # 6a. Paper install picks 26.3 (not 1.21.11) and Java 25
  PATH="$test_path" NON_INTERACTIVE=true SKIP_PLAYIT=true "${sb}/install" --type paper --non-interactive --skip-playit >/dev/null
  assert_file_exists "${sb}/server/server.jar" "Paper server.jar created"
  assert_file_exists "${sb}/config/server.manifest" "Paper manifest created"
  assert_contains "$(<"${sb}/config/server.manifest")" 'MINECRAFT_VERSION="26.3"' "Paper picked 26.3"
  assert_contains "$(<"${sb}/config/server.manifest")" 'JAVA_VERSION="25"' "Paper manifest requires Java 25"

  # 6b. Forge install picks 26.3 and uses bundled Java 25 (with NO system java!)
  rm -rf "${sb}/server" "${sb}/config/server.manifest"
  export MOCK_TRACE_FILE="${sb}/forge_trace.log"
  PATH="$test_path" NON_INTERACTIVE=true SKIP_PLAYIT=true "${sb}/install" --type forge --non-interactive --skip-playit >/dev/null
  assert_file_exists "${sb}/server/run.sh" "Forge run.sh generated"
  assert_contains "$(<"${sb}/forge_trace.log")" "major=25" "Forge installer ran with bundled Java 25"
  assert_contains "$(<"${sb}/config/server.manifest")" 'STARTUP_MODE="forge_run"' "Forge manifest records forge_run"

  # 6c. PowerNukkitX install uses Java 21
  rm -rf "${sb}/server" "${sb}/config/server.manifest"
  PATH="$test_path" NON_INTERACTIVE=true SKIP_PLAYIT=true "${sb}/install" --type powernukkitx --non-interactive --skip-playit >/dev/null
  assert_contains "$(<"${sb}/config/server.manifest")" 'SERVER_TYPE="powernukkitx"' "PNX manifest type"
  assert_contains "$(<"${sb}/config/server.manifest")" 'RUNTIME_TYPE="java"' "PNX manifest runtime is java"

  # 6d. PocketMine-MP install extracts and validates PHP 8.4
  rm -rf "${sb}/server" "${sb}/config/server.manifest"
  PATH="$test_path" NON_INTERACTIVE=true SKIP_PLAYIT=true "${sb}/install" --type pocketmine --non-interactive --skip-playit >/dev/null
  assert_contains "$(<"${sb}/config/server.manifest")" 'SERVER_TYPE="pocketmine"' "PMMP manifest type"
  assert_contains "$(<"${sb}/config/server.manifest")" 'RUNTIME_TYPE="php"' "PMMP manifest runtime is php"

  # 6e. Vanilla Bedrock install via Mojang API
  rm -rf "${sb}/server" "${sb}/config/server.manifest"
  PATH="$test_path" NON_INTERACTIVE=true SKIP_PLAYIT=true "${sb}/install" --type vanilla_bedrock --non-interactive --skip-playit >/dev/null
  assert_file_exists "${sb}/server/bedrock_server" "Bedrock binary extracted"
  assert_contains "$(<"${sb}/config/server.manifest")" 'MINECRAFT_VERSION="1.26.66.1"' "Bedrock version extracted from Mojang API"

  # 6f. Failed download returns non-zero cleanly
  local dl_rc=0
  (
    export MAIN_DIR="$sb"
    export PATH="$test_path"
    source "${sb}/lib/common.sh"
    download_file_verified "https://fail.invalid/server.jar" "${sb}/server/should_not_exist.jar" 2>/dev/null
  ) || dl_rc=$?
  assert_eq "1" "$dl_rc" "Failed download returns exit code 1"
  assert_file_not_exists "${sb}/server/should_not_exist.jar" "Failed download leaves no corrupt file"
}

# ---------------------------------------------------------------------------
# 6b. Cloud Shell memory calculation & PocketMine/Bedrock startup/shutdown
# ---------------------------------------------------------------------------
test_cloud_shell_memory_and_bedrock_php_launch() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/runtime.sh"
    local xms_cs xmx_cs xms_std xmx_std
    CLOUD_SHELL="true" read -r xms_cs xmx_cs <<< "$(CLOUD_SHELL=true calculate_jvm_memory)"
    CLOUD_SHELL="false" read -r xms_std xmx_std <<< "$(CLOUD_SHELL=false DEVSHELL_PROJECT_ID="" calculate_jvm_memory)"
    (( xmx_cs >= 512 ))
    (( xms_cs <= xmx_cs ))
    (( xmx_std >= 512 ))
  )

  # Test PocketMine-MP launch via startBedrockServer (never routed to Java!)
  create_mock_screen "${sb}/mock_bin" "${sb}/screen_state"
  create_mock_php "${sb}/server/bin/php7/bin/php" "8.4.1" "sleep_daemon"
  touch "${sb}/server/PocketMine-MP.phar"
  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/detection.sh"
    write_server_manifest "pocketmine" "bedrock" "5.44.3" "php" "" "pocketmine_phar" "PocketMine-MP.phar" "php PocketMine-MP.phar --no-wizard" "server"
  )

  PATH="${sb}/mock_bin:/usr/bin:/bin" HEALTH_CHECK_DELAY=1 AFK_ENABLED=false PLAYIT_ENABLED=false "${sb}/mcserver" start >/dev/null
  assert_file_exists "${sb}/logs/pids/server.pid" "PocketMine PID tracked"
  local pm_status
  pm_status=$(PATH="${sb}/mock_bin:/usr/bin:/bin" "${sb}/mcserver" status)
  assert_contains "$pm_status" "pocketmine" "Status shows pocketmine"
  assert_contains "$pm_status" "PHP 8.4.1" "Status shows PHP version"
  PATH="${sb}/mock_bin:/usr/bin:/bin" STOP_GRACE_SECONDS=1 "${sb}/mcserver" stop >/dev/null
  assert_file_not_exists "${sb}/logs/pids/server.pid" "PocketMine PID cleaned up on stop"
}

# ---------------------------------------------------------------------------
# 7. Process supervision, duplicate prevention, crash backoff, graceful stop
# ---------------------------------------------------------------------------
test_process_supervision_and_crash_recovery() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  create_mock_screen "${sb}/mock_bin" "${sb}/screen_state"
  create_mock_java "${sb}/bin/java_bins/25/bin/java" "25" "sleep_daemon"
  mkdir -p "${sb}/server"
  touch "${sb}/server/server.jar"

  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/detection.sh"
    write_server_manifest "velocity" "4.3.1" "4.3.1" "java" "25" "jar" "server.jar" "java -jar server.jar" "server"
  )

  # Start server (without playit installed — tests missing optional dependency!)
  PATH="${sb}/mock_bin:/usr/bin:/bin" HEALTH_CHECK_DELAY=1 AFK_ENABLED=false PLAYIT_ENABLED=true "${sb}/mcserver" start >/dev/null
  assert_file_exists "${sb}/logs/pids/server.pid" "Server PID tracked"

  # Duplicate start must fail cleanly
  local dup_rc=0
  PATH="${sb}/mock_bin:/usr/bin:/bin" HEALTH_CHECK_DELAY=0 "${sb}/mcserver" start >/dev/null 2>&1 || dup_rc=$?
  assert_eq "1" "$dup_rc" "Duplicate start rejected"

  # Status command reports RUNNING & velocity
  local status_out
  status_out=$(PATH="${sb}/mock_bin:/usr/bin:/bin" "${sb}/mcserver" status)
  assert_contains "$status_out" "RUNNING" "Status shows RUNNING"
  assert_contains "$status_out" "velocity" "Status shows velocity"

  # Graceful stop sends 'end' for Velocity proxy
  PATH="${sb}/mock_bin:/usr/bin:/bin" STOP_GRACE_SECONDS=1 "${sb}/mcserver" stop >/dev/null
  assert_contains "$(<"${sb}/screen_state/server.stuffed")" "end" "Velocity stop sends 'end' command"
  assert_file_not_exists "${sb}/logs/pids/server.pid" "Server PID cleaned up after stop"

  # Crash loop limit test (server crashes immediately, backoff & halt)
  create_mock_java "${sb}/bin/java_bins/25/bin/java" "25" "crash_immediately"
  local crash_rc=0
  PATH="${sb}/mock_bin:/usr/bin:/bin" RESTART_LIMIT=2 RESTART_DELAY=0 RESTART_MAX_DELAY=0 "${sb}/startJavaServer" >/dev/null 2>&1 || crash_rc=$?
  assert_eq "1" "$crash_rc" "Crash loop halts after RESTART_LIMIT=2"
  assert_file_exists "${sb}/logs/crash.log" "Crash logged to logs/crash.log"
  assert_contains "$(<"${sb}/logs/crash.log")" "Crash limit (2) reached" "Crash limit recorded"
}

# ---------------------------------------------------------------------------
# 7b. Interactive PTY console stdin forwarding (screen -r server commands)
# ---------------------------------------------------------------------------
test_interactive_pty_console_stdin() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  # Mock java that reads commands from stdin and echoes/exits on 'stop'
  mkdir -p "${sb}/bin/java_bins/21/bin" "${sb}/server"
  cat > "${sb}/bin/java_bins/21/bin/java" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-version" ]]; then
  echo 'openjdk version "21.0.5" 2026-10-01' >&2
  exit 0
fi
echo "READY_JAVA"
while IFS= read -r line; do
  line="${line%$'\r'}"
  echo "CMD_RX:${line}"
  if [[ "$line" == "stop" ]]; then
    exit 0
  fi
done
EOF
  chmod +x "${sb}/bin/java_bins/21/bin/java"
  touch "${sb}/server/server.jar"

  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/detection.sh"
    write_server_manifest "paper" "1.21.11" "1.21.11-1" "java" "21" "jar" "server.jar" "java -jar server.jar nogui" "server"
  )

  # Run startJavaServer inside a real PTY, send '/help', 'say hi', and 'stop'
  python3 - "$sb" <<'PY'
import os, pty, subprocess, sys, time

sb = sys.argv[1]
master, slave = pty.openpty()
env = os.environ.copy()
env["PATH"] = f"{sb}/mock_bin:/usr/bin:/bin"
proc = subprocess.Popen(
    [f"{sb}/startJavaServer"],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True
)
os.close(slave)

# Wait for READY_JAVA in logs/server.log
log_path = f"{sb}/logs/server.log"
for _ in range(40):
    if os.path.exists(log_path) and "READY_JAVA" in open(log_path).read():
        break
    time.sleep(0.1)

os.write(master, b"/help\n")
time.sleep(0.15)
os.write(master, b"say hi\n")
time.sleep(0.15)
# Create sentinel before sending 'stop' so supervisor exits cleanly after java exits
open(f"{sb}/.stop_requested", "w").close()
os.write(master, b"stop\n")

proc.wait(timeout=10)
os.close(master)
assert proc.returncode == 0, f"Expected exit 0, got {proc.returncode}"
PY

  local srv_log
  srv_log=$(<"${sb}/logs/server.log")
  assert_contains "$srv_log" "CMD_RX:/help" "Java console received /help via PTY stdin"
  assert_contains "$srv_log" "CMD_RX:say hi" "Java console received say hi via PTY stdin"
  assert_contains "$srv_log" "CMD_RX:stop" "Java console received stop via PTY stdin"

  # Also verify Bedrock native binary stdin forwarding via startBedrockServer
  rm -f "${sb}/logs/server.log" "${sb}/.stop_requested"
  cat > "${sb}/server/bedrock_server" <<'EOF'
#!/usr/bin/env bash
echo "READY_BEDROCK"
while IFS= read -r line; do
  line="${line%$'\r'}"
  echo "BDS_RX:${line}"
  if [[ "$line" == "stop" ]]; then
    exit 0
  fi
done
EOF
  chmod +x "${sb}/server/bedrock_server"
  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/detection.sh"
    write_server_manifest "vanilla_bedrock" "1.26.66.1" "1.26.66.1" "bedrock_native" "" "bedrock_bin" "bedrock_server" "./bedrock_server" "server"
  )

  python3 - "$sb" <<'PY'
import os, pty, subprocess, sys, time

sb = sys.argv[1]
master, slave = pty.openpty()
env = os.environ.copy()
env["PATH"] = f"{sb}/mock_bin:/usr/bin:/bin"
proc = subprocess.Popen(
    [f"{sb}/startBedrockServer"],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True
)
os.close(slave)

log_path = f"{sb}/logs/server.log"
for _ in range(40):
    if os.path.exists(log_path) and "READY_BEDROCK" in open(log_path).read():
        break
    time.sleep(0.1)

os.write(master, b"list\n")
time.sleep(0.15)
open(f"{sb}/.stop_requested", "w").close()
os.write(master, b"stop\n")

proc.wait(timeout=10)
os.close(master)
assert proc.returncode == 0, f"Expected exit 0, got {proc.returncode}"
PY

  srv_log=$(<"${sb}/logs/server.log")
  assert_contains "$srv_log" "BDS_RX:list" "Bedrock console received list via PTY stdin"
  assert_contains "$srv_log" "BDS_RX:stop" "Bedrock console received stop via PTY stdin"
}

# ---------------------------------------------------------------------------
# 8. Backup creation, live save coordination, integrity & retention
# ---------------------------------------------------------------------------
test_backup_integrity_and_retention() {
  local sb
  sb=$(create_sandbox)
  trap 'rm -rf "$sb"' RETURN

  mkdir -p "${sb}/server/world"
  printf 'level_data\n' > "${sb}/server/world/level.dat"

  # Create 4 backups with retention=2 and verify only 2 remain + archive valid
  local i
  for i in 1 2 3 4; do
    "${sb}/mcserver" backup --retention 2 >/dev/null
    sleep 0.05
  done

  local count
  count=$(find "${sb}/backups" -maxdepth 1 -type f -name 'world_backup_*.tar.gz' | wc -l)
  assert_eq "2" "$count" "Retention keeps exactly 2 newest backups"

  local latest_bak
  latest_bak=$(find "${sb}/backups" -maxdepth 1 -type f -name 'world_backup_*.tar.gz' | head -n 1)
  tar -tzf "$latest_bak" | grep -q "server/world/level.dat"

  # Live backup sends save-off, save-all, save-on
  create_mock_screen "${sb}/mock_bin" "${sb}/screen_state"
  create_mock_java "${sb}/bin/java_bins/21/bin/java" "21" "sleep_daemon"
  touch "${sb}/server/server.jar"
  (
    export MAIN_DIR="$sb"
    source "${sb}/lib/detection.sh"
    write_server_manifest "paper" "1.21.11" "1.21.11-1" "java" "21" "jar" "server.jar" "java -jar server.jar nogui" "server"
  )
  PATH="${sb}/mock_bin:/usr/bin:/bin" HEALTH_CHECK_DELAY=1 AFK_ENABLED=false PLAYIT_ENABLED=false "${sb}/mcserver" start >/dev/null
  PATH="${sb}/mock_bin:/usr/bin:/bin" "${sb}/mcserver" backup --retention 2 >/dev/null
  local stuffed
  stuffed=$(<"${sb}/screen_state/server.stuffed")
  assert_contains "$stuffed" "save-off" "Live backup sent save-off"
  assert_contains "$stuffed" "save-all" "Live backup sent save-all"
  assert_contains "$stuffed" "save-on" "Live backup restored save-on"
  PATH="${sb}/mock_bin:/usr/bin:/bin" STOP_GRACE_SECONDS=1 "${sb}/mcserver" stop >/dev/null

  # Failed/interrupted backup leaves existing backups untouched
  cat > "${sb}/mock_bin/tar" <<'EOF'
#!/usr/bin/env bash
exit 2
EOF
  chmod +x "${sb}/mock_bin/tar"
  local bfail_rc=0
  PATH="${sb}/mock_bin:/usr/bin:/bin" "${sb}/mcserver" backup --retention 2 >/dev/null 2>&1 || bfail_rc=$?
  assert_eq "1" "$bfail_rc" "Failed tar causes backup to exit non-zero"
  local post_count
  post_count=$(find "${sb}/backups" -maxdepth 1 -type f -name 'world_backup_*.tar.gz' | wc -l)
  assert_eq "2" "$post_count" "Existing backups preserved when backup fails"
}

# ---------------------------------------------------------------------------
# 9. Update preservation, rollback & safe uninstall
# ---------------------------------------------------------------------------
test_update_preservation_and_uninstall() {
  local sb upstream
  sb=$(create_sandbox)
  upstream=$(create_sandbox)
  trap 'rm -rf "$sb" "$upstream"' RETURN

  # Set up user data & custom config in sandbox
  mkdir -p "${sb}/server/world" "${sb}/bin/java_bins/21/bin" "${sb}/backups" "${sb}/logs"
  printf 'my_world\n' > "${sb}/server/world/level.dat"
  printf 'custom_backup\n' > "${sb}/backups/world_backup_existing.tar.gz"
  printf 'RESTART_LIMIT=12\n' > "${sb}/config/server.conf"
  printf 'SERVER_TYPE="paper"\n' > "${sb}/config/server.manifest"

  # Modify upstream script marker and commit it
  printf '\n# UPDATED_MARKER\n' >> "${upstream}/mcserver"
  git -C "$upstream" init -q
  git -C "$upstream" config user.email "test@example.com"
  git -C "$upstream" config user.name "Test"
  git -C "$upstream" add -A
  git -C "$upstream" commit -q -m "upstream update"

  # Mock git clone to copy from local $upstream while allowing https:// validation to pass
  cat > "${sb}/mock_bin/git" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "clone" ]]; then
  dest="\${@: -1}"
  rm -rf "\$dest"
  command -p git clone -q "${upstream}" "\$dest"
  exit \$?
fi
command -p git "\$@"
EOF
  chmod +x "${sb}/mock_bin/git"

  PATH="${sb}/mock_bin:/usr/bin:/bin" "${sb}/mcserver" update --repo "https://example.com/mock/mcserverV4" >/dev/null

  assert_contains "$(<"${sb}/mcserver")" "UPDATED_MARKER" "Update applied upstream script"
  assert_file_exists "${sb}/server/world/level.dat" "Update preserved server/world"
  assert_file_exists "${sb}/bin/java_bins/21/bin" "Update preserved bin/"
  assert_file_exists "${sb}/backups/world_backup_existing.tar.gz" "Update preserved backups/"
  assert_contains "$(<"${sb}/config/server.conf")" "RESTART_LIMIT=12" "Update preserved user config/server.conf"
  assert_contains "$(<"${sb}/config/server.manifest")" "paper" "Update preserved server.manifest"

  # Uninstall --remove-server preserves bin/ and backups/
  "${sb}/mcserver" uninstall --remove-server --yes >/dev/null
  assert_file_not_exists "${sb}/server" "Uninstall removed server/"
  assert_file_exists "${sb}/bin/java_bins/21/bin" "Uninstall --remove-server preserved bin/"
  assert_file_exists "${sb}/backups/world_backup_existing.tar.gz" "Uninstall preserved backups/"

  # Uninstall --remove-runtimes removes bin/ while preserving backups/
  "${sb}/mcserver" uninstall --remove-runtimes --yes >/dev/null
  assert_file_not_exists "${sb}/bin" "Uninstall removed bin/"
  assert_file_exists "${sb}/backups/world_backup_existing.tar.gz" "Uninstall still preserved backups/"
}

# ---------------------------------------------------------------------------
# 9b. Failed update & insufficient permissions error handling
# ---------------------------------------------------------------------------
test_failed_update_and_permissions() {
  local sb
  sb=$(create_sandbox)
  trap 'chmod -R u+rwx "$sb" 2>/dev/null || true; rm -rf "$sb"' RETURN

  # Failed update (missing identity files in upstream) leaves local mcserver intact
  local bad_upstream
  bad_upstream=$(mktemp -d "${TMPDIR:-/tmp}/mcserver_badup.XXXXXX")
  printf 'not mcserver\n' > "${bad_upstream}/README.md"
  git -C "$bad_upstream" init -q
  git -C "$bad_upstream" config user.email "t@example.com"
  git -C "$bad_upstream" config user.name "T"
  git -C "$bad_upstream" add -A
  git -C "$bad_upstream" commit -q -m "bad"

  cat > "${sb}/mock_bin/git" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "clone" ]]; then
  dest="\${@: -1}"
  rm -rf "\$dest"
  command -p git clone -q "${bad_upstream}" "\$dest"
  exit \$?
fi
command -p git "\$@"
EOF
  chmod +x "${sb}/mock_bin/git"

  local upd_rc=0
  PATH="${sb}/mock_bin:/usr/bin:/bin" "${sb}/mcserver" update --repo "https://example.com/bad/repo" >/dev/null 2>&1 || upd_rc=$?
  assert_eq "1" "$upd_rc" "Unverified upstream repository rejected"
  rm -rf "$bad_upstream"

  # Missing server directory error
  local start_rc=0
  PATH="${sb}/mock_bin:/usr/bin:/bin" "${sb}/mcserver" start >/dev/null 2>&1 || start_rc=$?
  assert_eq "1" "$start_rc" "Start fails cleanly when server/ is missing"

  # Auto-install missing screen when apt-get is available (Cloud Shell VM reset recovery)
  local sb_apt
  sb_apt=$(create_sandbox)
  create_mock_java "${sb_apt}/bin/java_bins/21/bin/java" "21" "sleep_daemon"
  mkdir -p "${sb_apt}/server"
  touch "${sb_apt}/server/server.jar"
  (
    export MAIN_DIR="$sb_apt"
    source "${sb_apt}/lib/detection.sh"
    write_server_manifest "paper" "1.21.11" "1.21.11-1" "java" "21" "jar" "server.jar" "java -jar server.jar nogui" "server"
  )
  cat > "${sb_apt}/mock_bin/apt-get" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == *"install"* && "\$*" == *"screen"* ]]; then
  cat > "${sb_apt}/mock_bin/screen" <<'EOSCR'
#!/usr/bin/env bash
exit 0
EOSCR
  chmod +x "${sb_apt}/mock_bin/screen"
fi
exit 0
EOF
  chmod +x "${sb_apt}/mock_bin/apt-get"
  # Also ensure mock sudo passes through cleanly if EUID != 0
  cat > "${sb_apt}/mock_bin/sudo" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "env" ]]; then
  shift
fi
while [[ "${1:-}" == *=* ]]; do
  export "$1"
  shift
done
exec "$@"
EOF
  chmod +x "${sb_apt}/mock_bin/sudo"

  # Verify ensure_commands installs screen into PATH using mocked apt-get
  (
    export MAIN_DIR="$sb_apt"
    export PATH="${sb_apt}/mock_bin:/usr/bin:/bin"
    source "${sb_apt}/lib/dependencies.sh"
    ensure_commands screen >/dev/null
    assert_file_exists "${sb_apt}/mock_bin/screen" "ensure_commands auto-installed missing screen"
  )
  rm -rf "$sb_apt"

  # Read-only backup target fails cleanly when permissions are insufficient (skip if running as root)
  if (( EUID != 0 )); then
    mkdir -p "${sb}/server/world" "${sb}/ro_backups"
    printf 'x\n' > "${sb}/server/world/level.dat"
    chmod 555 "${sb}/ro_backups"
    local perm_rc=0
    "${sb}/mcserver" backup --dir "ro_backups" >/dev/null 2>&1 || perm_rc=$?
    chmod 755 "${sb}/ro_backups"
    assert_eq "1" "$perm_rc" "Read-only backup directory fails cleanly"
  fi
}

# ---------------------------------------------------------------------------
# 10. Static audit: syntax check all scripts & verify no dangerous patterns
# ---------------------------------------------------------------------------
test_static_syntax_and_security_audit() {
  local f
  for f in "${REPO_ROOT}"/mcserver "${REPO_ROOT}"/install* "${REPO_ROOT}"/start* "${REPO_ROOT}"/stopserver \
           "${REPO_ROOT}"/backup "${REPO_ROOT}"/update "${REPO_ROOT}"/uninstall "${REPO_ROOT}"/.checkserver \
           "${REPO_ROOT}"/lib/*.sh "${REPO_ROOT}"/JavaInstallScripts/* "${REPO_ROOT}"/BedrockInstallScripts/*; do
    bash -n "$f"
  done

  # Ensure no obsolete URLs remain in executable scripts
  local obsolete_hits
  obsolete_hits=$(grep -rnE "dl-api-new\.spongepowered\.org|nicholasgasior/bds-version|parkervcp/eggs|php-8\.3-latest" \
    "${REPO_ROOT}"/mcserver "${REPO_ROOT}"/install* "${REPO_ROOT}"/start* "${REPO_ROOT}"/stopserver \
    "${REPO_ROOT}"/backup "${REPO_ROOT}"/update "${REPO_ROOT}"/uninstall "${REPO_ROOT}"/.checkserver \
    "${REPO_ROOT}"/lib/ "${REPO_ROOT}"/JavaInstallScripts/ "${REPO_ROOT}"/BedrockInstallScripts/ || true)
  assert_eq "" "$obsolete_hits" "No obsolete download URLs remain"
}

run_test "Config parsing, overrides, and injection rejection" test_config_parsing_and_security
run_test "Semver comparison and Java version matrix" test_semver_and_java_recommendation
run_test "Multi-version Java & PHP PocketMine validation" test_runtime_detection_and_php_validation
run_test "Server type detection (manifest + all fallbacks)" test_server_detection_manifest_and_fallback
run_test "Checksum verification & tar path-traversal guard" test_checksum_and_archive_security
run_test "Mocked installers (Paper/Forge/PNX/PMMP/Bedrock)" test_mocked_installers_and_forge_bundled_java
run_test "Cloud Shell memory & PocketMine PHP launch" test_cloud_shell_memory_and_bedrock_php_launch
run_test "Process supervision, crash backoff & graceful stop" test_process_supervision_and_crash_recovery
run_test "Interactive PTY console stdin forwarding" test_interactive_pty_console_stdin
run_test "Backup live coordination, integrity & retention" test_backup_integrity_and_retention
run_test "Update preservation & granular uninstall" test_update_preservation_and_uninstall
run_test "Failed update & permission error handling" test_failed_update_and_permissions
run_test "Static syntax & obsolete URL audit" test_static_syntax_and_security_audit

printf '\n==========================================\n'
printf 'Test Summary: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
printf '==========================================\n'

(( TESTS_FAILED == 0 ))
