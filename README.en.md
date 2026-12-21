# TeslaMate Manager

[中文](README.md) | **English**

A TeslaMate management tool (router admin page + CLI menu) for **iStoreOS / OpenWrt and generic NAS/Linux Docker deployments** of TeslaMate — keeps your existing containers and Docker volumes untouched while providing a deployment wizard, backup/restore, one-click upgrade & rollback (implemented; end-to-end on-device drill not yet done, see drill manual), Fake-IP checks, registry latency checks, Grafana password/localization tools, and sanitized diagnostics.

[CN Network & Proxy Guide (Chinese)](docs/国内网络与代理避坑.md) · [Upgrade & Rollback Runbook (Chinese)](docs/升级与回滚演练手册.md) · [Screenshot Checklist](docs/SCREENSHOT_CHECKLIST.md)

---

## Screenshots

### Interactive CLI Menu (generic NAS / SSH, CLI menu mockup)

![CLI Menu EN](docs/images/cli-menu-en.svg)

![CLI Menu ZH](docs/images/cli-menu-zh.svg)

### LuCI Web Panel (iStoreOS / OpenWrt)

> Deployed and verified on a real iStoreOS router. The 4 admin-page screenshots below are pending sanitized capture (see [docs/SCREENSHOT_CHECKLIST.md](docs/SCREENSHOT_CHECKLIST.md)):
> - `docs/images/luci-overview.png` — Overview (container status, links, token status, disk & registries)
> - `docs/images/luci-backup.png` — Backup & Restore (scheduled backups, integrity check, offsite rclone)
> - `docs/images/luci-upgrade.png` — Upgrade & Rollback (update check, PG major-version guard, pre-upgrade snapshot)
> - `docs/images/luci-wizard.png` — Deployment Wizard & Proxy Check (registry probe, Fake-IP check, CN dashboard pack)

---

## Supported Environments & Pre-Install Checklist

Check these three items before installing:

1. **Architecture**: `PKGARCH=all` (pure shell scripts + LuCI static frontend assets; works on x86_64, arm64, etc.).
2. **Package Format**:
   - iStoreOS `24.10.x` / OpenWrt `24.10.x` → **`.ipk`** (installed via `opkg`)
   - OpenWrt `25.12.x` and newer → **`.apk`** (installed via `apk`)
   - Synology / fnOS / UGREEN / generic Linux NAS (no LuCI) → **`teslamate-onekey-cli-<ver>.tar.gz`** (`tm-cli` interactive menu)
3. **Dependencies**:
   - Hard dependencies (declared in package metadata, lightweight): `luci-base`, `rpcd`, `curl`, `ca-bundle`, `openssl-util`, `tar`
   - Soft dependencies (optional, never forced): `docker`, `docker-compose`, `python3` (checked at runtime via `common/lib.sh --check-deps --json`); `rclone` (only for offsite backups, checked separately on the Offsite Backup tab / `common/offsite-backup.sh`)

| Component | Target / Reference | Notes |
|---|---|---|
| TeslaMate | `4.5.x` (ref `4.5.0`) | Maintenance & update hints only; does not alter official containers |
| Grafana | `13.3.x` (bundled in `teslamate/grafana:4.5.0`) | Local HTTP API password change & title localization |
| PostgreSQL | `17` | **Never upgrade across major versions in place**; use `pg_dump` / `pg_restore` |
| Package Version | `0.1.0-r1` (`AGPL-3.0-or-later`) | Unsigned build; verified via `SHA256SUMS.txt` |

---

## Quick Install & Uninstall

> **Status**: v0.1.0 is complete and verified on a real iStoreOS router. Not yet verified with a clean-VM full install (no virtualization runtime on the dev machine); new users should back up first and try the offline mode. **Alert notifications (real Webhook delivery) and Offsite Backups (rclone against real cloud storage)** have their logic implemented and passed static/dry-run checks, but have not yet been tested against live external services — please run Test / Dry-Run first. GitHub Release v0.1.0 is published (login required to download until the repo goes public).

### 0. Prerequisites: Get the Scripts or Packages onto Your Router

SSH into your router and obtain the files via either method:

- **Option A (recommended)**: Download `.ipk` / `.apk` + `SHA256SUMS.txt` (and `istoreos/install.sh`) from GitHub Releases into the same directory on your router.
- **Option B (clone from source)**:
  ```sh
  git clone https://github.com/louissslx/teslamate-manager.git
  cd teslamate-manager
  ```

> **Tip (fresh iStoreOS / OpenWrt 24.10)**: If hard dependencies such as `openssl-util` or `curl` are not installed yet, run `opkg update` first so local `.ipk` installation can resolve them.

### 1. iStoreOS / OpenWrt

**Online mode (auto-detects `opkg` / `apk` and strictly verifies `SHA256SUMS.txt`):**

```sh
# Online mode: available now that Release v0.1.0 is published (login required until the repo goes public):
# sh istoreos/install.sh --mode online --repo louissslx/teslamate-manager --tag latest
```

**Offline local package mode (with `SHA256SUMS.txt` verification):**

```sh
# iStoreOS 24.10 (.ipk) — run `opkg update` first on fresh systems if dependencies are missing
sh istoreos/install.sh --mode offline \
  --pkg ./luci-app-teslamate_0.1.0-r1_all.ipk \
  --sha256sums ./SHA256SUMS.txt

# OpenWrt 25.12 (.apk)
sh istoreos/install.sh --mode offline \
  --pkg ./luci-app-teslamate-0.1.0-r1.apk \
  --sha256sums ./SHA256SUMS.txt
```

**Offline source overlay mode (also used for quick rollback):**

```sh
sh istoreos/install.sh --mode offline --source-dir /path/to/teslamate-manager
```

Verify installation and permissions afterwards:

```sh
sh /usr/share/teslamate-onekey/istoreos/verify-install.sh
```

### 2. Generic NAS / Linux CLI (No LuCI Required)

```sh
tar -xzf teslamate-onekey-cli-0.1.0.tar.gz
cd teslamate-onekey-cli-0.1.0
sh tm-cli
```

### 3. Clean Uninstall (Preserves Config & Data)

Uninstall removes only plugin files and `/usr/share/teslamate-onekey`. It **never deletes** `/etc/config/teslamate`, `/etc/teslamate-onekey`, `/var/backups/teslamate-onekey`, or any Docker volume.

```sh
# Interactive multi-step confirmation
sh istoreos/install.sh --uninstall

# Or non-interactive uninstall (explicit token UNINSTALL required)
sh istoreos/install.sh --uninstall --yes --confirm-token UNINSTALL
```

### 4. Verify Release Checksums (Unsigned Build)

Packages are built unsigned. Always verify `SHA256SUMS.txt` before installing:

```sh
sh scripts/sha256sums.sh verify SHA256SUMS.txt .
# Or with standard sha256sum
sha256sum -c SHA256SUMS.txt
```

---

## LAN-Only Security Statement

- **Do NOT expose to the public internet**: Bind TeslaMate (default `4000`) and Grafana (default `3000`) to your `LAN_IP` only. Use WireGuard / Tailscale for remote access.
- **Database & MQTT stay internal**: The reference `common/docker-compose.yml` does not publish PostgreSQL or Mosquitto ports to the host.
- **Back up `ENCRYPTION_KEY` offline**: `backup.sh` runs logical `pg_dump` backups and **does not** include `ENCRYPTION_KEY`. Losing it makes stored Tesla tokens unrecoverable.
- **Credentials & permissions**: This tool never handles or stores Tesla account passwords. Local secrets (Grafana token, webhook, rclone config) live under `/etc/teslamate-onekey/` (`700` dir, `600` files) and must never be placed under `/www`.
- **LuCI 403 troubleshooting**: Static files/menu/ACL must be `644`; directories and RPCD/CGI scripts must be `755`. Run `sh /usr/share/teslamate-onekey/istoreos/verify-install.sh` to audit permissions.
- **Read-only proxy diagnostics**: `fakeip-check.sh` only probes DNS/HTTPS inside containers and prints guidance; it never modifies Nikki / OpenClash / PassWall configs.

---

## FAQ

### Q1. Docker image pulls time out in mainland China networks?
Use the built-in mirror probe (`common/registries.conf` + `common/registry-check.sh`) from the deployment wizard (or run `sh /usr/share/teslamate-onekey/common/registry-check.sh` directly) to select a reachable mirror before pulling. See [docs/国内网络与代理避坑.md (Chinese)](docs/国内网络与代理避坑.md).

### Q2. Fake-IP detected or Tesla API unreachable?
Transparent proxy tools (Nikki / OpenClash / PassWall) may return Fake-IPs (`198.18.0.0/15`). Run:

```sh
sh /usr/share/teslamate-onekey/common/fakeip-check.sh
```

It diagnoses container DNS/HTTPS connectivity and displays whitelist guidance without editing your proxy configuration.

### Q3. Why does upgrade block PostgreSQL major-version jumps (e.g., 15/16 → 17)?
PostgreSQL data directories are incompatible across major versions. `common/upgrade.sh` enforces a major-version guard to prevent unbootable or corrupted databases; migrate via `pg_dump` → fresh volume → `pg_restore`. See [docs/升级与回滚演练手册.md (Chinese)](docs/升级与回滚演练手册.md).

### Q4. How does the deployment wizard handle existing installations?
When `common/wizard.sh` detects existing TeslaMate containers or volumes, it enters **protected takeover mode** (adopts the existing deployment without overwriting or recreating existing volumes).

---

## Filing Issues with Sanitized Diagnostics

Generate a sanitized diagnostic bundle before opening an issue (`common/lib.sh` automatically redacts tokens, private keys, passwords, VINs, emails, precise GPS coordinates, and **public IP addresses**; **RFC1918 LAN IPs such as `192.168.x.x` / `10.x` / `172.16-31.x` and Fake-IPs are intentionally kept** for network troubleshooting):

```sh
sh /usr/share/teslamate-onekey/common/diag-bundle.sh --generate
```

> **Always inspect manually before uploading**: Review the archive to confirm no license plate, vehicle name, home address, real IP, domain, VIN, Tailscale address, or personal credentials remain.

---

## License, Maintenance & Attribution

- **License**: **`AGPL-3.0-or-later`** (see [LICENSE](LICENSE)). Upstream [TeslaMate](https://github.com/teslamate-org/teslamate) has also used `AGPL-3.0-or-later` since `v3.0.0`.
- **Unofficial & Best-Effort Maintenance**: This is an independent community maintenance toolkit unaffiliated with Tesla, Inc. or the official TeslaMate team. Maintained on a **best-effort, spare-time basis** — always back up your data before making changes.
- **Chinese Dashboard Pack Attribution**:
  - `common/cn-dashboards.sh` supports on-demand local import of **[wjsall/teslamate-chinese-dashboards](https://github.com/wjsall/teslamate-chinese-dashboards)** (community-enhanced dashboards including time-of-use charts, `AGPL-3.0-or-later`).
  - This repository **only distributes its own scripts, LuCI code, and a standalone EN→ZH title lookup table (`common/zh-pack/zh_map.json`)**. It **does not** redistribute modified upstream Grafana dashboard JSON files.
