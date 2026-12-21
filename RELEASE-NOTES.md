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
