# TeslaMate Manager v0.1.2

## 中文

### 本次更新亮点

- **升级更稳，杜绝假成功**：升级前先备份并预拉新镜像，成功才动现有容器；升级后核对容器实际运行版本；分步中文进度与慢网提示；回滚同步改回旧镜像标签。已在 iStoreOS 真机验证 4.5.0 → 4.6.0 一键升级。
- **仪表盘包管理升级**：预设中文全功能包（wjsall，含峰谷电价）/ 英文增强包（jheredianet）/ 官方原版三套，支持多包共存、导入前预览、同 UID 冲突默认跳过（高级可覆盖）、单包卸载与自动汉化开关，LuCI / CLI / NAS 同步。
- **工具自更新入口**：LuCI / CLI / NAS 三端均可检查官方正式新版，手动确认 + SHA256 校验通过才安装，绝不静默更新。
- **慢网 / 代理测活修复**：镜像源测活放宽超时并自动重试，慢代理不再被误报不可达。
- **免强制刷新**：页面文件名带构建号，更新后普通窗口打开即新版，自更新后自动刷新；导入/卸载等操作完成后页面状态自动重新采集，旧数据会明确标出。

真机验证（iStoreOS 软路由）：自更新入口、一键升级 TeslaMate 4.5.0 → 4.6.0、双回滚演练（只检不改）校验通过、仪表盘包共存与卸载隔离、免强制刷新、自动刷新均已实测。

### 下载哪个包？

- `luci-app-teslamate_0.1.2-r1_all.ipk` → **iStoreOS / OpenWrt 24.10.x**（更早版本未验证）
- `luci-app-teslamate-0.1.2-r1.apk` → **OpenWrt 25.12 及更新**
- `teslamate-onekey-cli-0.1.2.tar.gz` → **群晖 / 飞牛 / 绿联 / 通用 Linux NAS**（命令行版）
- `SHA256SUMS.txt` → 文件完整性校验和
- `install.sh` → **iStoreOS / OpenWrt 一键安装 / 卸载脚本**（离线或在线模式通用）

> **关于免签名与未实测项**：本工具为个人开源项目，安装包未做官方/商业签名——这不等于文件有问题，而是没有花钱买签名证书；请用 `SHA256SUMS.txt` 校验文件完整性（确认下载没被改过、没下坏）后再安装。以下 5 项已完成逻辑实现与静态/演练检查，但尚未真机端到端实测，使用前建议先试运行并备份：干净虚拟机全流程真装、告警 Webhook 真实推送、rclone 连接真实云盘、真实回滚（真还原旧版本与数据库）、OpenWrt 25.12 `.apk` 真机实装。

反馈与建议：遇到 Bug 或有功能建议欢迎前往 [GitHub Issues](https://github.com/louissslx/teslamate-manager/issues) 反馈（可附脱敏诊断包，切勿发送令牌、密码或密钥）。本项目持续更新维护。

## English

### Highlights

- **Safer upgrades, no false successes**: backs up first and pre-pulls new images before touching running containers; verifies the actual running image version after upgrade; step-by-step progress with slow-network hints; rollback restores the old image tags. One-click upgrade 4.5.0 → 4.6.0 verified on a real iStoreOS router.
- **Dashboard pack manager**: preset Chinese full pack (wjsall, incl. time-of-use charts) / English enhanced pack (jheredianet) / official original; packs coexist, with import preview, same-UID conflicts skipped by default (advanced overwrite), per-pack uninstall, and an auto-localization toggle — synced across LuCI / CLI / NAS.
- **Tool self-update**: LuCI / CLI / NAS can all check for official releases; installs only after manual confirmation and SHA256 verification — never silently.
- **Slow-network / proxy reachability fix**: registry checks use longer timeouts with automatic retries, so slow proxies are no longer reported unreachable.
- **No hard refresh**: the page filename carries a build stamp, so updates load in a normal window and self-update reloads automatically; page state re-collects after import/uninstall and similar actions, with stale data clearly marked.

Verified on a real iStoreOS router: self-update entry, one-click TeslaMate upgrade 4.5.0 → 4.6.0, double-rollback drill (check-only) passed, dashboard pack coexistence and uninstall isolation, no-hard-refresh updates, and automatic state refresh.

### Which file should I download?

- `luci-app-teslamate_0.1.2-r1_all.ipk` → **iStoreOS / OpenWrt 24.10.x** (earlier versions not verified)
- `luci-app-teslamate-0.1.2-r1.apk` → **OpenWrt 25.12 and newer**
- `teslamate-onekey-cli-0.1.2.tar.gz` → **Synology / fnOS / UGREEN / generic Linux NAS** (CLI)
- `SHA256SUMS.txt` → file integrity checksums
- `install.sh` → **one-click install / uninstall script for iStoreOS / OpenWrt** (online or offline mode)

> **About unsigned packages and untested items**: this is a personal open-source project and its packages carry no official/commercial signature — that doesn't mean the files are suspect, just that no paid signing certificate is involved; verify `SHA256SUMS.txt` (confirming your download is intact and unmodified) before installing. The following 5 items have their logic implemented and passed static/dry-run checks but are not yet tested end-to-end on hardware — try a dry run and back up first: clean-VM full install, real Webhook delivery, rclone against real cloud storage, a real rollback (actually restoring the old version and database), and live-installing the OpenWrt 25.12 `.apk` package.

Feedback & bugs: please open an issue on [GitHub Issues](https://github.com/louissslx/teslamate-manager/issues) (attach a sanitized diagnostics bundle if possible; never share tokens, passwords, or keys). Actively maintained with ongoing updates.

---

# TeslaMate Manager v0.1.1

## 中文

TeslaMate 管理工具补丁版本：修复 25.12 安装校验、迁移包上传短读、异地上传异步队列与 VIN 脱敏等问题。

- `luci-app-teslamate_0.1.1-r1_all.ipk`：iStoreOS / OpenWrt 24.10.x（更早版本未验证）
- `luci-app-teslamate-0.1.1-r1.apk`：OpenWrt 25.12 及更新
- `teslamate-onekey-cli-0.1.1.tar.gz`：NAS / 服务器命令行版
- `SHA256SUMS.txt`：校验和

功能：部署向导、中文仪表盘一键导入、备份保留与锁定、加密包导出导入、改端口、改 Grafana 密码、诊断包、告警、中英双语。

说明：包未签名；干净虚拟机全流程真装、告警 Webhook 真实推送、rclone 连接真实云盘、升级回退真机演练尚未实测，使用前建议先试运行并备份；iStoreOS 真机已部署验证。

反馈与建议：遇到 Bug 或有功能建议欢迎前往 [GitHub Issues](https://github.com/louissslx/teslamate-manager/issues) 反馈（可附脱敏诊断包，切勿发送令牌、密码或密钥）。本项目持续更新维护。

## English

Patch release: fixes 25.12 install verification, migration-bundle upload truncation, offsite-upload async queue, and VIN redaction.

- `luci-app-teslamate_0.1.1-r1_all.ipk`: iStoreOS / OpenWrt 24.10.x (earlier versions not verified)
- `luci-app-teslamate-0.1.1-r1.apk`: OpenWrt 25.12 and newer
- `teslamate-onekey-cli-0.1.1.tar.gz`: NAS / server CLI
- `SHA256SUMS.txt`: checksums

Features: deployment wizard, one-click Chinese dashboards import, backup retention & pinning, encrypted export/import, port change, Grafana password change, diagnostics bundle, alerts, bilingual UI.

Note: packages are unsigned; clean-VM full install, real Webhook delivery, rclone against real cloud storage, and on-device upgrade/rollback drill are not yet tested — try a dry run and back up first. Verified on real iStoreOS hardware.

Feedback & bugs: please open an issue on [GitHub Issues](https://github.com/louissslx/teslamate-manager/issues) (attach a sanitized diagnostics bundle if possible; never share tokens, passwords, or keys). Actively maintained with ongoing updates.
