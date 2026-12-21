# TeslaMate Manager

> TeslaMate management for routers & NAS: one-click deploy · backup & restore · Chinese dashboards · time-of-use charts

[中文](README.md) | **English**

A TeslaMate management tool (router admin page + CLI menu) for **iStoreOS / OpenWrt and generic NAS/Linux Docker deployments** of TeslaMate — keeps your existing containers and Docker volumes untouched while providing a deployment wizard, backup/restore, on-demand one-click import of community Chinese dashboards (including time-of-use electricity pricing and charging stats), upgrade & rollback (restores both version and database; implemented, end-to-end on-device drill pending, see runbook), Fake-IP checks, registry latency checks, Grafana password/localization tools, and sanitized diagnostics.

[CN Network & Proxy Guide (Chinese)](docs/国内网络与代理避坑.md) · [Upgrade & Rollback Runbook (Chinese)](docs/升级与回滚演练手册.md) · [Feedback & Issues](https://github.com/louissslx/teslamate-manager/issues)

![LuCI Overview & Status (real-device screenshot, sanitized)](docs/images/luci-overview.png)

*Real LuCI panel screenshot (sanitized): container status, token status and Fake-IP self-check. Panel UI is bilingual (Chinese/English).*

**Installing TeslaMate is the easy part — running it is where this tool helps:**

- **Backups that survive mistakes**: scheduled backups with 7-day / 4-week / 3-month retention, lockable manual backups, encrypted migration packages.
- **Upgrades with a way back**: pre-upgrade backup, health checks, dual rollback (old image + database snapshot); PostgreSQL major-version jumps are blocked.
- **China-network friendly**: registry mirror probing, Fake-IP detection (guidance only, never rewrites your proxy config), Grafana localization & password tools.
- **One-click Chinese dashboards**: time-of-use pricing and other Chinese charts come from the community project [wjsall/teslamate-chinese-dashboards](https://github.com/wjsall/teslamate-chinese-dashboards) (AGPL-3.0-or-later). This project only provides on-demand import/management — **it does not claim authorship and does not redistribute upstream JSON**; see attribution at the end.

| Where it runs | Entry point | Download |
|---|---|---|
| iStoreOS / OpenWrt router | LuCI panel (inside router admin) | `.ipk` (24.10.x) / `.apk` (25.12+) |
| Synology / fnOS / UGREEN / generic NAS & Linux | `tm-cli` interactive menu (SSH) | `teslamate-onekey-cli-*.tar.gz` |

> No standalone web panel: on NAS the tool deliberately opens no extra web port — management is via the SSH menu, avoiding another brute-forceable entry point. LAN only; never expose ports 4000/3000 to the internet.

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
| Package Version | `0.1.1-r1` (`AGPL-3.0-or-later`) | Unsigned build; verified via `SHA256SUMS.txt` |

---

## Quick Install & Uninstall

> **Status**: v0.1.1 is complete and verified on a real iStoreOS router. Not yet verified with a clean-VM full install; new users should back up first and try the offline mode. **Alert notifications (real Webhook delivery) and Offsite Backups (rclone against real cloud storage)** have their logic implemented and passed static/dry-run checks, but have not yet been tested against live external services — please run Test / Dry-Run first. GitHub Release v0.1.1 is published — download it from [Releases](https://github.com/louissslx/teslamate-manager/releases).

### 0. Prerequisites: Get the Scripts or Packages onto Your Router

SSH into your router and obtain the files via either method:

- **Option A (recommended)**: Download `.ipk` / `.apk` + `SHA256SUMS.txt` from GitHub Releases, plus `install.sh` separately from the repo's `istoreos/` folder (it is not a Release asset), all into the same directory on your router. Commands below assume that layout.
- **Option B (clone from source)**:
  ```sh
  git clone https://github.com/louissslx/teslamate-manager.git
  cd teslamate-manager
  ```

> **Tip (fresh iStoreOS / OpenWrt 24.10)**: If hard dependencies such as `openssl-util` or `curl` are not installed yet, run `opkg update` first so local `.ipk` installation can resolve them.

### 1. iStoreOS / OpenWrt

**Online mode (auto-detects `opkg` / `apk` and strictly verifies `SHA256SUMS.txt`):**

```sh
curl -fsSL -o install.sh https://raw.githubusercontent.com/louissslx/teslamate-manager/main/istoreos/install.sh
sh ./install.sh --mode online --repo louissslx/teslamate-manager --tag latest
```

**Offline local package mode (with `SHA256SUMS.txt` verification):**

```sh
# iStoreOS 24.10 (.ipk) — run `opkg update` first on fresh systems if dependencies are missing
sh ./install.sh --mode offline \
  --pkg ./luci-app-teslamate_0.1.1-r1_all.ipk \
  --sha256sums ./SHA256SUMS.txt

# OpenWrt 25.12 (.apk)
sh ./install.sh --mode offline \
  --pkg ./luci-app-teslamate-0.1.1-r1.apk \
  --sha256sums ./SHA256SUMS.txt
```

**Offline source overlay mode (Option B, cloned source; also used for quick rollback):**

```sh
sh istoreos/install.sh --mode offline --source-dir /path/to/teslamate-manager
```

Verify installation and permissions afterwards:

```sh
sh /usr/share/teslamate-onekey/istoreos/verify-install.sh
```

### 2. Generic NAS / Linux CLI (No LuCI Required)

```sh
tar -xzf teslamate-onekey-cli-0.1.1.tar.gz
cd teslamate-onekey-cli-0.1.1
sh tm-cli
```

NAS users only need `teslamate-onekey-cli-0.1.1.tar.gz` + `SHA256SUMS.txt` from Releases; to remove, delete the extracted folder — Docker containers and backups are untouched.

### 3. Clean Uninstall (Preserves Config & Data)

Uninstall removes only plugin files and `/usr/share/teslamate-onekey`. It **never deletes** `/etc/config/teslamate`, `/etc/teslamate-onekey`, `/var/backups/teslamate-onekey`, or any Docker volume.

Run from the directory where you put `install.sh` (re-download it from the repo's `istoreos/` folder if deleted; the installed package does not include it):

```sh
# Interactive multi-step confirmation
sh ./install.sh --uninstall

# Or non-interactive uninstall (explicit token UNINSTALL required)
sh ./install.sh --uninstall --yes --confirm-token UNINSTALL
```

### 4. Verify Release Checksums (Unsigned Build)

Packages are built unsigned. Always verify `SHA256SUMS.txt` before installing:

```sh
sha256sum -c SHA256SUMS.txt
# If you downloaded only one package, "No such file" for the others is normal — your package showing OK is what counts
# Cloned the source with all three release packages in the directory? You can also use: sh scripts/sha256sums.sh verify SHA256SUMS.txt .
```

---

## Interface Preview

### Interactive CLI Menu (generic NAS / SSH, CLI menu mockup)

![CLI Menu EN](docs/images/cli-menu-en.svg)

### LuCI Web Panel (iStoreOS / OpenWrt, real screenshots, sanitized)

> Deployed and verified on a real iStoreOS router, featuring five tabs (Overview & Status, Backup & Schedule, Upgrade & Rollback, Settings & Dashboards, Token & Guide) plus the Deployment Wizard. Screenshots below are from a real device with LAN IPs, paths and timestamps masked.

**Deployment wizard (6-step state machine; existing deployments are adopted, never overwritten)**

![Deployment wizard](docs/images/luci-deploy-wizard.png)

**Backup & schedule (7-day / 4-week / 3-month retention, lockable manual backups)**

![Backup & schedule](docs/images/luci-backup.png)

**Offsite encrypted backups (rclone copy; not yet tested against a real cloud drive — dry-run first)**

![Offsite backup](docs/images/luci-offsite-backup.png)

**Upgrade & rollback (pre-upgrade backup + dual rollback; end-to-end on-device drill pending)**

![Upgrade & rollback](docs/images/luci-upgrade.png)

**One-click Chinese dashboard import (charts by wjsall/teslamate-chinese-dashboards; this project only handles import/management)**

![Chinese dashboard import](docs/images/luci-chinese-dashboards.png)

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

## Feedback, Issues & Sanitized Diagnostics

Found a bug or have a feature suggestion? Please open an issue on [GitHub Issues](https://github.com/louissslx/teslamate-manager/issues). **Never post tokens, passwords, private keys, or your `ENCRYPTION_KEY` in an issue.**

For troubleshooting, attach a sanitized diagnostic bundle (the script automatically redacts tokens, private keys, passwords, VINs, emails, precise GPS coordinates, and **public IP addresses**; **RFC1918 LAN IPs such as `192.168.x.x` / `10.x` / `172.16-31.x` and Fake-IPs are intentionally kept** for network troubleshooting):

```sh
sh /usr/share/teslamate-onekey/common/diag-bundle.sh --generate
```

> **Always inspect manually before uploading**: Review the archive to confirm no license plate, vehicle name, home address, real IP, domain, VIN, Tailscale address, or personal credentials remain.

---

## License, Maintenance & Attribution

- **License**: **`AGPL-3.0-or-later`** (see [LICENSE](LICENSE)). Upstream [TeslaMate](https://github.com/teslamate-org/teslamate) has also used `AGPL-3.0-or-later` since `v3.0.0`.
- **Unofficial & Ongoing Maintenance**: This is an independent community maintenance toolkit unaffiliated with Tesla, Inc. or the official TeslaMate team. Actively maintained with ongoing updates — please always back up your data before making changes.
- **Chinese Dashboard Pack Attribution**:
  - `common/cn-dashboards.sh` supports on-demand local import of **[wjsall/teslamate-chinese-dashboards](https://github.com/wjsall/teslamate-chinese-dashboards)** (community-enhanced dashboards including time-of-use charts, `AGPL-3.0-or-later`).
  - This repository **only distributes its own scripts, LuCI code, and a standalone EN→ZH title lookup table (`common/zh-pack/zh_map.json`)**. It **does not** redistribute modified upstream Grafana dashboard JSON files.

---

## Support This Project

This project is actively maintained with ongoing updates. If it saves you time, a **Star** is already a great way to support it.

If you would like to buy the author a coffee, voluntary donations are welcome via [Afdian](https://afdian.com/a/louisdamowang) (supports Alipay / WeChat Pay). Contributions help cover testing hardware and maintenance costs and support faster, ongoing updates.

> **Note**: Donations are completely optional and **do not** include dedicated support, priority scheduling, or custom feature guarantees. All features in this repository remain free and open source regardless of donations.
