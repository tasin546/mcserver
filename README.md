<div align="center">

# mcserverV4 — Minecraft Cloud Server Toolkit

**Host & manage Minecraft Java, Proxies, and Bedrock servers for free on Linux & Google Cloud Shell — no credit card or port forwarding required.**

[![Version](https://img.shields.io/badge/version-4.0.0-brightgreen?style=for-the-badge)](https://github.com/Tasin546/mcserver)
[![Bash](https://img.shields.io/badge/Bash-5.x-4EAA25?style=for-the-badge&logo=gnubash&logoColor=white)](https://www.gnu.org/software/bash/)
[![Java](https://img.shields.io/badge/Java-17%20%7C%2021%20%7C%2025-ED8B00?style=for-the-badge&logo=openjdk&logoColor=white)](https://adoptium.net/)
[![Platform](https://img.shields.io/badge/OS-Debian%20%7C%20Ubuntu%20%7C%20Cloud%20Shell-blue?style=for-the-badge&logo=ubuntu&logoColor=white)](https://cloud.google.com/shell)
[![License](https://img.shields.io/badge/License-GPLv3-lightgrey?style=for-the-badge)](LICENSE)

[Quick Start](#-quick-start) • [Supported Servers](#-supported-server-software) • [CLI Commands](#-cli-commands) • [Configuration](#-configuration) • [Backups](#-backups--restoration) • [Cloud Shell](#-google-cloud-shell-notes)

</div>

---

## ✨ Why mcserverV4?

- **11 Server Engines Out of the Box** — Java (`Vanilla`, `Paper`, `Fabric`, `Forge`, `Spigot`, `SpongeVanilla`), Proxies (`Velocity`, `BungeeCord`), and Bedrock (`Vanilla Bedrock`, `PowerNukkitX`, `PocketMine-MP`).
- **Smart Multi-Java Management** — Automatically selects and installs **Eclipse Adoptium Java 17, 21, or 25 LTS** (supporting both `x86_64` and `aarch64`) per Minecraft version (`26.1+` -> Java 25, `1.20.5–1.21.11` -> Java 21, `1.17–1.20.4` -> Java 17).
- **Zero Port Forwarding** — Built-in **Playit.gg** tunnel integration so friends can join immediately without router access or a dedicated IP.
- **Manifest-Driven Runtime Detection** — Accurately distinguishes Java, native Bedrock, PowerNukkitX (Java), and PocketMine-MP (validated PHP 8.2+ with required extensions).
- **Crash Recovery & PID Supervision** — Tracks exact server PIDs inside GNU `screen`, restarts on crash with exponential backoff, and shuts down gracefully (`stop` for servers, `end` for proxies).
- **Live & Verified Backups** — Coordinates `save-off` / `save-all` / `save-on` on running Java worlds, verifies `.tar.gz` integrity before rotating, and keeps your latest 5 backups by default.
- **Hardened & Cloud Shell Tuned** — Strict key/value config parsing (no shell `eval`), HTTPS-only checksum-verified downloads, conservative RAM allocation, and a lightweight keep-alive heartbeat.

---

## 🚀 Quick Start

```bash
git clone https://github.com/Tasin546/mcserver
cd mcserver
chmod +x mcserver install installJava installBedrock startserver stopserver backup update uninstall
./mcserver install
./mcserver start
```

> **Tip:** Prefer one-liners? `./mcserver install` supports fully non-interactive flags:
> ```bash
> ./mcserver install --type paper --non-interactive                 # Latest Paper (MC 26.3 + Java 25)
> ./mcserver install --type paper --version 1.21.11 --java 21 --non-interactive
> ./mcserver install --type velocity --non-interactive --skip-playit
> ./mcserver install --type vanilla_bedrock --non-interactive
> ./mcserver install --type powernukkitx --non-interactive
> ./mcserver install --type pocketmine --non-interactive
> ```

---

## 🎮 Supported Server Software

### Java Edition & Proxies

| Server Type (`--type`) | Description | Upstream Source | Auto Java |
|---|---|---|---|
| `vanilla_java` | Official Mojang Server | Mojang `version_manifest_v2.json` (SHA-1) | `17` / `21` / `25` |
| `paper` | High-performance plugin server | PaperMC Fill v3 API (SHA-256) | `17` / `21` / `25` |
| `fabric` | Lightweight mod loader | Fabric Meta v2 API | `17` / `21` / `25` |
| `forge` | Classic & modern mod loader | Forge Maven Promotions (SHA-1) | `17` / `21` / `25` |
| `spigot` | Compiled plugin server | SpigotMC `BuildTools.jar` | `17` / `21` / `25` |
| `sponge` | SpongeVanilla API | Sponge Downloads API v2 (SHA-1) | `21` / `25` |
| `velocity` | Modern high-performance proxy | PaperMC Fill v3 API (SHA-256) | `25` (`4.x`) / `21` (`3.x`) |
| `bungeecord` | Classic multi-server proxy | md-5 Jenkins CI | `21` |

### Bedrock Edition & Compatible Engines

| Server Type (`--type`) | Description | Runtime | Architecture |
|---|---|---|---|
| `vanilla_bedrock` | Official Mojang Bedrock Dedicated Server | Native `bedrock_server` | `x86_64` |
| `powernukkitx` | Bedrock server with Java plugin API | Bundled Adoptium Java `21` | `x86_64` / `aarch64` |
| `pocketmine` | PocketMine-MP 5.x (PHP plugin API) | `pmmp/PHP-Binaries` PHP `>= 8.2` | `x86_64` |

---

## 🛠️ CLI Commands

Use the unified `./mcserver` CLI or any of the classic compatibility scripts:

| Command | Classic Alias | What It Does |
|---|---|---|
| `./mcserver install [opts]` | `./install` | Interactive or automated server + runtime setup |
| `./mcserver start` | `./startserver` | Starts `server`, `afk`, and `playit` screen sessions |
| `./mcserver stop` | `./stopserver` | Gracefully stops server & tracked background services |
| `./mcserver restart` | — | Gracefully stops and restarts all services |
| `./mcserver status` | — | Shows state, MC/runtime version, uptime, RAM, screens & crashes |
| `./mcserver backup [opts]` | `./backup` | Creates & verifies a timestamped world archive |
| `./mcserver update [opts]` | `./update` | Safely updates toolkit scripts (preserves `server/`, `bin/`, `backups/`) |
| `./mcserver uninstall [opts]` | `./uninstall` | Granular removal of `server/` and/or `bin/` (preserves `backups/`) |
| `./mcserver config` | — | Validates and prints effective configuration |

### Connecting & Screen Consoles

```bash
./mcserver status        # View overall status, uptime, RAM & recent crashes
screen -r playit         # Get your Playit.gg claim link / public address
screen -r server         # Attach to the live Minecraft console
screen -r afk            # View keep-alive heartbeat logs
```
> Press **`Ctrl + A`**, then **`D`** to detach from a `screen` session without stopping the server.

---

## ⚙️ Configuration

Edit [`config/server.conf`](config/server.conf) or pass environment variable overrides (e.g. `JAVA_MAX_MEMORY=2048 ./mcserver start`). Settings are validated and parsed strictly as `KEY=VALUE` pairs—never executed as shell code.

<details>
<summary><strong>View all <code>config/server.conf</code> options</strong></summary>

| Setting | Default | Description |
|---|---|---|
| `SERVER_TYPE` | `""` | Optional server type override; empty reads `config/server.manifest` |
| `MINECRAFT_VERSION` | `latest` | Target version (`latest`, `snapshot`, or exact version) |
| `JAVA_VERSION` | `auto` | `auto`, `25`, `21`, `17`, `11`, or `8` |
| `JAVA_MIN_MEMORY` | `auto` | Initial heap in MB (`auto` adapts to host/Cloud Shell) |
| `JAVA_MAX_MEMORY` | `auto` | Max heap in MB (`auto` reserves OS headroom) |
| `JVM_ARGS` | `""` | Extra space-separated JVM flags |
| `RESTART_LIMIT` | `5` | Consecutive crash limit before halting auto-restart |
| `RESTART_DELAY` | `10` | Initial restart delay in seconds (exponential backoff) |
| `RESTART_MAX_DELAY` | `120` | Maximum backoff delay in seconds |
| `STABLE_UPTIME_SECONDS` | `60` | Uptime required to reset the crash counter |
| `BACKUP_RETENTION` | `5` | Number of verified backups to retain |
| `BACKUP_DIRECTORY` | `backups` | Destination directory for world archives |
| `LOG_LEVEL` | `INFO` | `DEBUG`, `INFO`, `WARN`, or `ERROR` |
| `LOG_MAX_SIZE_KB` | `5120` | Log rotation threshold per log file (KB) |
| `PLAYIT_ENABLED` | `true` | Auto-start Playit.gg tunnel on `./mcserver start` |
| `AFK_ENABLED` | `true` | Auto-start keep-alive heartbeat on `./mcserver start` |
| `AFK_INTERVAL_SECONDS` | `240` | Keep-alive heartbeat interval in seconds |
| `UPDATE_REPO_URL` | `https://github.com/Tasin546/mcserver` | HTTPS Git repository used by `./mcserver update` |

</details>

---

## 💾 Backups & Restoration

```bash
./mcserver backup
./mcserver backup --dir my_backups --retention 10
```

- **Live-Consistent Java Backups:** Sends `save-off` and `save-all` before archiving, and always restores `save-on` via a `trap` even if interrupted.
- **Integrity Verified:** Archives are staged in a temp file, validated with `tar -tzf`, and moved atomically—failed backups never delete older valid backups.
- **Restore a Backup:**
  ```bash
  ./mcserver stop
  tar -xzf backups/world_backup_<timestamp>.tar.gz -C .
  ./mcserver start
  ```

---

## 🔄 Updating

- **Update toolkit scripts** (preserves `server/`, `bin/`, `backups/`, `logs/`, `config/server.conf`, and `config/server.manifest`, with automatic script backup and rollback on failure):
  ```bash
  ./mcserver update --check
  ./mcserver update
  ```
- **Update Minecraft server software** (preserves worlds and backs up existing JAR/configs):
  ```bash
  ./mcserver stop
  ./mcserver backup
  ./mcserver install --type paper --version 26.3 --non-interactive
  ./mcserver start
  ```

---

## ☁️ Google Cloud Shell Notes

- **Weekly Quota:** Google Cloud Shell enforces a **50 hours/week** usage limit.
- **Session Lifetime:** Processes run in user-space `screen` sessions (no `systemd` required). The `afk` heartbeat helps keep active browser sessions alive, **but processes will stop if the Cloud Shell VM shuts down or your browser session expires**.
- **Public Access:** Direct inbound ports are blocked in Cloud Shell; use **Playit.gg** (`screen -r playit`) for your public server address.
- **Memory Tuning:** Cloud Shell environments automatically reserve extra OS headroom and set `Xms` to 50% of `Xmx` to reduce OOM risk.

---

## 🔒 Security, Logs & Testing

- **Security:** `https://`-only downloads, SHA-256/SHA-1 verification where available, archive path-traversal guards, PID-verified process termination, and strict non-executing config/manifest parsing.
- **Logs (`logs/`):** Separated into `server.log`, `crash.log`, `install.log`, `backup.log`, `update.log`, `keepalive.log`, and `manager.log` with automatic size-based rotation.
- **Automated Tests:** Run the isolated sandbox test suite (never modifies live server data):
  ```bash
  ./tests/run_tests.sh
  ```

<details>
<summary><strong>Requirements & Troubleshooting</strong></summary>

- **OS:** Debian 11+/12+ or Ubuntu 20.04+/22.04+/24.04+ (Bash 5.x). Core packages (`curl`, `wget`, `tar`, `jq`, `screen`, `unzip`, `git`) are auto-installed via `apt-get` if missing.
- **PocketMine-MP PHP:** Uses `pmmp/PHP-Binaries` (`server/bin/php7/bin/php`) and verifies `pmmpthread`, `leveldb`, `igbinary`, `yaml`, `phar`, `sockets`, `openssl`, `curl`, `gmp`, `mbstring`, `zip`, `zlib`, `ctype`, `date`, `hash`, `json`, `pcre`, `reflection`, `spl`.
- **Startup Crash:** Run `./mcserver status` and inspect `logs/server.log` + `logs/crash.log`. Verify `JAVA_VERSION` matches your Minecraft version (`25` for `26.x`, `21` for `1.20.5–1.21.11`, `17` for `1.17–1.20.4`).
- **Duplicate Instance Error:** Run `./mcserver status` or `./mcserver stop` before starting again.

</details>

---

<div align="center">

Licensed under [GPLv3](LICENSE) • Maintained by **[Tasin546](https://github.com/Tasin546)** • Original Concept by **[LordOfWizard](https://github.com/lordofwizard)**

</div>
