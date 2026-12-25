# TeslaMate Manager v0.1.2

## 中文

修复与新增：镜像源测活放宽超时并自动重试（慢代理不再误报不可达）、升级先预拉新镜像成功才动现有容器、升级分步中文进度与慢网提示、工具本身自更新（只查官方正式版，手动确认才装，校验码对不上绝不装）、升级后核对容器实际版本防假成功、回滚同步改回旧镜像标签。仪表盘包管理：预设中文/英文增强/官方三包、多包共存、导入预览、同 UID 冲突默认跳过（高级可覆盖）、单包卸载、自动汉化开关，LuCI/CLI/NAS 同步；页面文件名带构建号，更新后不用强制刷新即新版，自更新后自动刷新；导入/卸载等操作完成后页面状态自动重新采集，旧数据会明确标出。

真机验证（iStoreOS 软路由）：自更新入口、一键升级 TeslaMate 4.5.0 → 4.6.0、双回滚演练（只检不改）校验通过、仪表盘包共存与卸载隔离、免强制刷新、自动刷新均已实测。

- `luci-app-teslamate_0.1.2-r1_all.ipk`：iStoreOS / OpenWrt 24.10.x（更早版本未验证）
- `luci-app-teslamate-0.1.2-r1.apk`：OpenWrt 25.12 及更新
- `teslamate-onekey-cli-0.1.2.tar.gz`：NAS / 服务器命令行版
- `SHA256SUMS.txt`：校验和

说明：包未签名；干净虚拟机全流程真装、告警 Webhook 真实推送、rclone 连接真实云盘、真实回滚（真还原旧版本与数据库）端到端演练、OpenWrt 25.12 .apk 包真机实装尚未实测，使用前建议先试运行并备份。

反馈与建议：遇到 Bug 或有功能建议欢迎前往 [GitHub Issues](https://github.com/louissslx/teslamate-manager/issues) 反馈（可附脱敏诊断包，切勿发送令牌、密码或密钥）。本项目持续更新维护。

## English

Fixes and additions: registry reachability check with longer timeouts and automatic retries (slow proxies no longer reported unreachable), upgrade pre-pulls new images before touching running containers, step-by-step upgrade progress with slow-network hints, tool self-update (official releases only, manual confirm required, checksum mismatch blocks install), post-upgrade verification of the actual running image version, and rollback restoring the old image tags. Dashboard pack manager: Chinese/English-enhanced/official presets, coexisting packs, import preview, same-UID conflicts skipped by default (advanced overwrite), per-pack uninstall, auto-localization toggle, synced across LuCI/CLI/NAS; build-stamped page filename so updates load without a hard refresh, with auto-reload after self-update; page state re-collects automatically after import/uninstall and similar actions, with stale data clearly marked.

Verified on a real iStoreOS router: self-update entry, one-click TeslaMate upgrade 4.5.0 → 4.6.0, double-rollback drill (check-only) passed, dashboard pack coexistence and uninstall isolation, no-hard-refresh updates, and automatic state refresh.

- `luci-app-teslamate_0.1.2-r1_all.ipk`: iStoreOS / OpenWrt 24.10.x (earlier versions not verified)
- `luci-app-teslamate-0.1.2-r1.apk`: OpenWrt 25.12 and newer
- `teslamate-onekey-cli-0.1.2.tar.gz`: NAS / server CLI
- `SHA256SUMS.txt`: checksums

Note: packages are unsigned; clean-VM full install, real Webhook delivery, rclone against real cloud storage, a real rollback (actually restoring the old version and database) drilled end-to-end, and live-installing the OpenWrt 25.12 .apk package on hardware are not yet tested — try a dry run and back up first.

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
