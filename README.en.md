# TeslaMate Manager

[![Release](https://img.shields.io/github/v/release/louissslx/teslamate-manager)](https://github.com/louissslx/teslamate-manager/releases) [![License: AGPL-3.0-or-later](https://img.shields.io/badge/license-AGPL--3.0--or--later-blue.svg)](LICENSE) [![Platform: iStoreOS | OpenWrt | NAS](https://img.shields.io/badge/platform-iStoreOS%20%7C%20OpenWrt%20%7C%20NAS-lightgrey.svg)](#quick-install--uninstall)

> TeslaMate management for routers & NAS: one-click deploy · backup & restore · dashboard pack management · Chinese localization · time-of-use charts

[中文](README.md) | **English**

**A graphical TeslaMate operations tool for iStoreOS / OpenWrt routers and NAS boxes (Synology / fnOS / UGREEN / Linux).**

If you are tired of wrestling with TeslaMate's **Docker deployment, dashboard imports, scheduled backups, version upgrades, and mainland-China network / Fake-IP issues**, this tool turns those jobs into button clicks (a LuCI web page on routers, an interactive menu on NAS):

- **Safe takeover, old data untouched**: existing TeslaMate installs are adopted as-is — **existing containers are never reinstalled, data volumes are never touched, and your Tesla account password is never handled**.
- **Dashboard packs in one click**: preset Chinese full pack (incl. time-of-use charts) / English enhanced pack / official original; packs coexist without overwriting each other, with one-click title localization.
- **Backups & upgrades that don't blow up**: 7-day / 4-week / 3-month scheduled backups, encrypted migration bundles, and upgrades that back up first, pre-pull images, and verify the actual running version afterwards — no false successes.
- **Mainland-China network troubleshooting**: built-in registry reachability checks and read-only Fake-IP detection, with whitelist guidance for Nikki / OpenClash / PassWall.

Also included: tool self-update (official releases only, manual confirm required), Grafana password/localization tools, and sanitized diagnostics bundles.

![TeslaMate Manager LuCI overview](docs/images/luci-overview.png)

![Feature tour: overview, upgrade, dashboard packs, localization](docs/images/demo.gif)

[CN Network & Proxy Guide (Chinese)](docs/国内网络与代理避坑.md) · [Upgrade & Rollback Runbook (Chinese)](docs/升级与回滚演练手册.md) · [Feedback & Issues](https://github.com/louissslx/teslamate-manager/issues)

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
| TeslaMate | `4.6.x` (one-click upgrade 4.5.0 → 4.6.0 verified on device) | Maintenance & update hints only; does not alter official containers |
| Grafana | Bundled in `teslamate/grafana:4.6.0` | Local HTTP API password change & title localization |
| PostgreSQL | `17` | **Never upgrade across major versions in place**; use `pg_dump` / `pg_restore` |
| Package Version | `0.1.2-r1` (`AGPL-3.0-or-later`) | Unsigned build; verified via `SHA256SUMS.txt` |

---

## Quick Install & Uninstall

| Verification status | Items |
|---|---|
| ✅ **Verified on a real iStoreOS router** | LuCI page deployment, tool self-update entry, one-click upgrade (4.5.0 → 4.6.0, with post-upgrade verification of the actual running image version), double-rollback check-only drill, dashboard packs coexisting with per-pack uninstall isolation, no hard refresh after updates, automatic state refresh after actions |
| 🧪 **Logic ready, live test pending** | Clean-VM full install, OpenWrt 25.12 `.apk` live install, real double rollback (actually restoring old version + database), real Webhook delivery, rclone against real cloud storage (run Dry-Run / Test first) |

Downloads: [Releases](https://github.com/louissslx/teslamate-manager/releases). New users: back up first, then try installing.

### First, which one are you?

| Situation | What happens after install |
|---|---|
| **Already running TeslaMate** | The page detects it and enters protected mode: it only adopts the existing deployment — **no container reinstall, no volume changes**. Check "Overview & Status" first, then use backup / dashboard features as needed |
| **Fresh deployment** | Open the "Deployment Wizard" at the top of the page and follow steps 1–6 |

### 1. iStoreOS / OpenWrt router (recommended: 2-line online install)

SSH into your router and run (auto-detects `opkg` / `apk` and strictly verifies `SHA256SUMS.txt`):

```sh
curl -fsSL -o install.sh https://raw.githubusercontent.com/louissslx/teslamate-manager/main/istoreos/install.sh
sh ./install.sh --mode online --repo louissslx/teslamate-manager --tag latest
```

> Fresh system tip: if it complains about missing `curl` or `openssl-util`, run `opkg update` once, then re-run the two lines above.

Verify installation and permissions afterwards:

```sh
sh /usr/share/teslamate-onekey/istoreos/verify-install.sh
```

<details>
<summary>Restricted network? Expand for offline local-package / source install</summary>

Get the files onto your router first, either way:

- **Option A (offline local package)**: Download the `.ipk` / `.apk` for your version, `SHA256SUMS.txt` and `install.sh` from GitHub Releases; upload all three into the same directory on the router.
- **Option B (clone from source)**:
  ```sh
  git clone https://github.com/louissslx/teslamate-manager.git
  cd teslamate-manager
  ```

**Offline local package mode (with `SHA256SUMS.txt` verification):**

```sh
# iStoreOS 24.10 (.ipk) — run `opkg update` first on fresh systems if dependencies are missing
sh ./install.sh --mode offline \
  --pkg ./luci-app-teslamate_0.1.2-r1_all.ipk \
  --sha256sums ./SHA256SUMS.txt

# OpenWrt 25.12 (.apk)
sh ./install.sh --mode offline \
  --pkg ./luci-app-teslamate-0.1.2-r1.apk \
  --sha256sums ./SHA256SUMS.txt
```

**Offline source overlay mode (Option B, cloned source; also used for quick rollback):**

```sh
sh istoreos/install.sh --mode offline --source-dir /path/to/teslamate-manager
```

</details>

### 2. Synology / fnOS / UGREEN / Linux NAS (no LuCI required)

Download `teslamate-onekey-cli-0.1.2.tar.gz` + `SHA256SUMS.txt` from [Releases](https://github.com/louissslx/teslamate-manager/releases), extract and run:

```sh
tar -xzf teslamate-onekey-cli-0.1.2.tar.gz
cd teslamate-onekey-cli-0.1.2
sh tm-cli
```

To remove it, delete the extracted folder — Docker containers and backups are untouched.

### 3. First step after installing

- **Router users**: open your router admin page → left menu **Services → TeslaMate** (after a tool update, a normal browser window loads the new version — no hard refresh needed).
  - **Already running TeslaMate**: the page detects it and enters protected mode. Check "Overview & Status" to confirm all 4 containers are healthy, then try "Backup & Schedule" or import dashboards under "Settings & Dashboards".
  - **Fresh deployment**: expand the "Deployment Wizard" at the top of the page and follow steps 1–6.
- **NAS users**: run `sh tm-cli` for the interactive menu and pick `1` first to view system and container status.

### 4. Clean Uninstall (Preserves Config & Data)

Uninstall removes only plugin files and `/usr/share/teslamate-onekey`. It **never deletes** `/etc/config/teslamate`, `/etc/teslamate-onekey`, `/var/backups/teslamate-onekey`, or any Docker volume.

Run from the directory where you put `install.sh` (re-download it as in section 1 if deleted; the installed package does not include it):

```sh
# Interactive multi-step confirmation
sh ./install.sh --uninstall

# Or non-interactive uninstall (explicit token UNINSTALL required)
sh ./install.sh --uninstall --yes --confirm-token UNINSTALL
```

### 5. Verify Release Checksums (Unsigned Build)

This is a personal open-source project and its packages carry no official/commercial signature, so always verify `SHA256SUMS.txt` before installing to confirm your download is intact and unmodified:

```sh
sha256sum -c SHA256SUMS.txt
# If you downloaded only one package, "No such file" for the others is normal — your package showing OK is what counts
# Cloned the source with all three release packages in the directory? You can also use: sh scripts/sha256sums.sh verify SHA256SUMS.txt .
```

---

## Interface Preview

### LuCI Web Panel (real iStoreOS / OpenWrt screenshots; UI shown in Chinese)

| Overview & Status | Deployment Wizard (protected takeover) |
| :---: | :---: |
| ![Overview & Status](docs/images/luci-overview.png) | ![Deployment Wizard](docs/images/luci-deploy-wizard.png) |

| Backup & Schedule | Dashboard Packs & Localization |
| :---: | :---: |
| ![Backup & Schedule](docs/images/luci-backup.png) | ![Dashboard Packs](docs/images/luci-chinese-dashboards.png) |

<details>
<summary>Expand: Upgrade & Rollback, Offsite Backup (rclone), and the NAS CLI menu</summary>

| One-click Upgrade & Double Rollback | Offsite Backup (rclone) |
| :---: | :---: |
| ![Upgrade & Rollback](docs/images/luci-upgrade.png) | ![Offsite Backup](docs/images/luci-offsite-backup.png) |

![CLI Menu EN](docs/images/cli-menu-en.svg)

</details>

> The LuCI panel has five tabs (Overview & Status, Backup & Schedule, Upgrade & Rollback, Settings & Dashboards, Token & Guide) plus the Deployment Wizard, deployed and verified on a real iStoreOS router.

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
- **Dashboard Pack Attribution**:
  - `common/cn-dashboards.sh` imports **[wjsall/teslamate-chinese-dashboards](https://github.com/wjsall/teslamate-chinese-dashboards)** locally on demand by default (community-enhanced dashboards including time-of-use charts, `AGPL-3.0-or-later`); another `owner/repo` with the same layout can be entered instead, and titles/attribution/folder naming follow that repository, with its license governed by the upstream repo. Presets also include the English enhanced pack [jheredianet/Teslamate-CustomGrafanaDashboards](https://github.com/jheredianet/Teslamate-CustomGrafanaDashboards) (MIT) and the official teslamate-org/teslamate; packs coexist without overwriting each other. CLI: `tm-cli dashboards [status|check|preview|import|verify|uninstall] --repo owner/repo`. After a tool update the page URL carries a build stamp, so opening it loads the new version without a hard refresh.
  - This repository **only distributes its own scripts, LuCI code, and a standalone EN→ZH title lookup table (`common/zh-pack/zh_map.json`)**. It **does not** redistribute modified upstream Grafana dashboard JSON files.

---

## Support This Project

This project is actively maintained with ongoing updates. If it saves you time, a **Star** is already a great way to support it.

If you would like to buy the author a coffee, voluntary donations are welcome via [Afdian](https://afdian.com/a/louisdamowang) (supports Alipay / WeChat Pay). Contributions help cover testing hardware and maintenance costs and support faster, ongoing updates.

> **Note**: Donations are completely optional and **do not** include dedicated support, priority scheduling, or custom feature guarantees. All features in this repository remain free and open source regardless of donations.
