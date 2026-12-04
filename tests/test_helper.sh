#!/usr/bin/env bash
# =============================================================================
# tests/test_helper.sh — Isolated sandbox and mock helpers for mcserverV4 tests
# =============================================================================

TESTS_PASSED=0
TESTS_FAILED=0
CURRENT_TEST_NAME=""

REPO_ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

create_sandbox() {
  local sb
  sb=$(mktemp -d "${TMPDIR:-/tmp}/mcserver_test.XXXXXX")
  mkdir -p "${sb}/lib" "${sb}/config" "${sb}/JavaInstallScripts" "${sb}/BedrockInstallScripts" "${sb}/mock_bin" "${sb}/logs"
  cp -a "${REPO_ROOT}/lib/." "${sb}/lib/"
  cp -a "${REPO_ROOT}/config/server.conf" "${sb}/config/server.conf"
  cp -a "${REPO_ROOT}/JavaInstallScripts/." "${sb}/JavaInstallScripts/"
  cp -a "${REPO_ROOT}/BedrockInstallScripts/." "${sb}/BedrockInstallScripts/"
  for f in mcserver install installJava installBedrock startserver stopserver startJavaServer startBedrockServer startAfk startPlayIt backup update uninstall .checkserver; do
    cp -p "${REPO_ROOT}/${f}" "${sb}/${f}"
  done
  chmod +x "${sb}"/mcserver "${sb}"/install* "${sb}"/start* "${sb}"/stopserver "${sb}"/backup "${sb}"/update "${sb}"/uninstall "${sb}"/.checkserver
  chmod +x "${sb}"/lib/*.sh "${sb}"/JavaInstallScripts/* "${sb}"/BedrockInstallScripts/*
  printf '%s\n' "$sb"
}

create_mock_java() {
  local dest_bin="$1"
  local major="$2"
  local behavior="${3:-success}"
  mkdir -p "$(dirname "$dest_bin")"
  cat > "$dest_bin" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "-version" ]]; then
  echo 'openjdk version "${major}.0.1" 2026-10-01' >&2
  exit 0
fi
echo "MOCK_JAVA_EXEC major=${major} args=\$*" >> "\${MOCK_TRACE_FILE:-/dev/null}"
case "${behavior}" in
  forge_run_sh)
    # Simulate Forge --installServer creating run.sh and unix_args.txt
    mkdir -p libraries/net/minecraftforge/forge/26.3-66.1.9
    touch libraries/net/minecraftforge/forge/26.3-66.1.9/unix_args.txt
    printf '#!/usr/bin/env bash\njava @user_jvm_args.txt @libraries/net/minecraftforge/forge/26.3-66.1.9/unix_args.txt "\$@"\n' > run.sh
    chmod +x run.sh
    exit 0
    ;;
  fabric_install)
    touch fabric-server-launch.jar server.jar
    exit 0
    ;;
  crash_immediately)
    exit 1
    ;;
  sleep_daemon)
    trap 'exit 0' TERM INT
    while true; do sleep 0.2; done
    ;;
  *)
    exit 0
    ;;
esac
EOF
  chmod +x "$dest_bin"
}

create_mock_php() {
  local dest_bin="$1"
  local version="${2:-8.4.1}"
  local mode="${3:-valid}"
  local maj_min="${version%.*}"
  mkdir -p "$(dirname "$dest_bin")"
  cat > "$dest_bin" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "-r" ]]; then
  if [[ "\${2:-}" == *"PHP_MAJOR_VERSION"* ]]; then
    echo "${maj_min}"
  else
    echo "${version}"
  fi
  exit 0
fi
if [[ "\${1:-}" == "-m" ]]; then
  cat <<'MODS'
curl
ctype
date
gmp
hash
igbinary
json
leveldb
mbstring
openssl
pcre
phar
reflection
sockets
spl
yaml
zip
zlib
MODS
  if [[ "${mode}" != "missing_pmmpthread" ]]; then
    echo "pmmpthread"
  fi
  exit 0
fi
echo "MOCK_PHP_EXEC args=\$*" >> "\${MOCK_TRACE_FILE:-/dev/null}"
if [[ "${mode}" == "sleep_daemon" ]]; then
  trap 'exit 0' TERM INT
  while true; do sleep 0.2; done
fi
exit 0
EOF
  chmod +x "$dest_bin"
}

create_mock_screen() {
  local mock_bin="$1"
  local state_dir="$2"
  mkdir -p "$state_dir"
  cat > "${mock_bin}/screen" <<EOF
#!/usr/bin/env bash
STATE_DIR="${state_dir}"
if [[ "\${1:-}" == "-ls" ]]; then
  found=0
  for f in "\${STATE_DIR}"/*.pid; do
    [[ -e "\$f" ]] || continue
    name=\$(basename "\$f" .pid)
    pid=\$(<"\$f")
    if kill -0 "\$pid" 2>/dev/null; then
      printf '\t%s.%s\t(Detached)\n' "\$pid" "\$name"
      found=1
    fi
  done
  (( found == 1 )) && exit 0 || exit 1
fi
if [[ "\${1:-}" == "-wipe" ]]; then
  exit 0
fi
if [[ "\${1:-}" == "-S" ]]; then
  SESS="\$2"
  shift 2
  if [[ "\${1:-}" == "-d" && "\${2:-}" == "-m" ]]; then
    shift 2
    nohup "\$@" >/dev/null 2>&1 &
    echo \$! > "\${STATE_DIR}/\${SESS}.pid"
    exit 0
  fi
  if [[ "\${1:-}" == "-p" && "\${3:-}" == "-X" && "\${4:-}" == "stuff" ]]; then
    printf '%s\n' "\${5}" >> "\${STATE_DIR}/\${SESS}.stuffed"
    exit 0
  fi
  if [[ "\${1:-}" == "-X" && "\${2:-}" == "quit" ]]; then
    if [[ -f "\${STATE_DIR}/\${SESS}.pid" ]]; then
      spid=\$(<"\${STATE_DIR}/\${SESS}.pid")
      kill -TERM "\$spid" 2>/dev/null || true
      rm -f "\${STATE_DIR}/\${SESS}.pid"
    fi
    exit 0
  fi
fi
exit 0
EOF
  chmod +x "${mock_bin}/screen"
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local msg="${3:-values should be equal}"
  if [[ "$expected" != "$actual" ]]; then
    printf '  [FAIL] %s: expected=%q actual=%q\n' "$msg" "$expected" "$actual" >&2
    return 1
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="${3:-output should contain substring}"
  if [[ "$haystack" != *"$needle"* ]]; then
    printf '  [FAIL] %s: missing %q\n' "$msg" "$needle" >&2
    return 1
  fi
}

assert_file_exists() {
  local path="$1"
  local msg="${2:-file should exist}"
  if [[ ! -e "$path" ]]; then
    printf '  [FAIL] %s: missing %s\n' "$msg" "$path" >&2
    return 1
  fi
}

assert_file_not_exists() {
  local path="$1"
  local msg="${2:-file should not exist}"
  if [[ -e "$path" ]]; then
    printf '  [FAIL] %s: unexpected %s\n' "$msg" "$path" >&2
    return 1
  fi
}

run_test() {
  local name="$1"
  shift
  CURRENT_TEST_NAME="$name"
  local rc=0
  set +e
  (
    set -Eeuo pipefail
    "$@"
  )
  rc=$?
  set -e
  if (( rc == 0 )); then
    TESTS_PASSED=$(( TESTS_PASSED + 1 ))
    printf '[PASS] %s\n' "$name"
  else
    TESTS_FAILED=$(( TESTS_FAILED + 1 ))
    printf '[FAIL] %s\n' "$name"
  fi
}
