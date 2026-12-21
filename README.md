# TeslaMate Manager · 特斯拉数据管理工具

> 特斯拉行车/充电记录管理：软路由 / NAS 一键部署 · 备份恢复 · 中文仪表盘 · 峰谷电价

**中文** | [English](README.en.md)

面向 **iStoreOS / OpenWrt 局域网与通用 NAS/Linux Docker 环境** 的 TeslaMate 管理工具（路由器后台页面 + 命令行菜单）——不重装现有容器、不动数据卷，提供部署向导、备份恢复、升级与回退（同时还原旧版本和数据库；代码已实现，真机端到端演练未做，见演练手册）、Fake-IP 检测、国内镜像源测速/可用性检测、Grafana 改密/汉化与自动打码脱敏诊断。

[国内网络与代理避坑](docs/国内网络与代理避坑.md) · [升级与回滚演练手册](docs/升级与回滚演练手册.md) · [截图清单](docs/SCREENSHOT_CHECKLIST.md)

---

## 功能截图

### CLI 交互菜单（通用 NAS / SSH，菜单示意图）

![CLI Menu ZH](docs/images/cli-menu-zh.svg)

![CLI Menu EN](docs/images/cli-menu-en.svg)

### LuCI 服务页（iStoreOS / OpenWrt）

> 已在 iStoreOS 软路由真机部署验证。以下 4 张后台页面截图待补拍脱敏版（截法见 [docs/SCREENSHOT_CHECKLIST.md](docs/SCREENSHOT_CHECKLIST.md)）：
> - `docs/images/luci-overview.png` — 概览页（容器状态、入口链接、令牌状态、磁盘与镜像）
> - `docs/images/luci-backup.png` — 备份与恢复页（定时备份、校验、异地备份配置）
> - `docs/images/luci-upgrade.png` — 升级与回滚页（版本检查、PG 跨版守卫、升级前快照）
> - `docs/images/luci-wizard.png` — 部署向导与代理检测页（镜像源测速/可用性检测、Fake-IP 检测、中文仪表盘包）

---

## 支持环境与安装三核对

安装前请核对以下三项：

1. **架构（Arch）**：`PKGARCH=all`（纯脚本 + LuCI 前端静态资源，无二进制架构限制，通用 x86_64 / arm64 等）。
2. **包格式（Format）**：
   - iStoreOS `24.10.x` / OpenWrt `24.10.x` → 下载 **`.ipk`**（`opkg` 安装）
   - OpenWrt `25.12.x` 及以后 → 下载 **`.apk`**（`apk` 安装）
   - 群晖 / 飞牛 / 绿联 / 通用 Linux NAS（无 LuCI）→ 下载 **`teslamate-onekey-cli-<ver>.tar.gz`**（`tm-cli` 交互菜单）
3. **依赖（Depends）**：
   - 硬依赖（包内声明，轻量）：`luci-base`、`rpcd`、`curl`、`ca-bundle`、`openssl-util`、`tar`
   - 软依赖（按需，不强拉）：`docker`、`docker-compose`、`python3`（运行时由 `common/lib.sh --check-deps --json` 检查提示）；`rclone`（仅异地备份需要，在异地备份页 / `common/offsite-backup.sh` 中单独检查）

| 组件 | 当前参考/适配版本 | 说明 |
|---|---|---|
| TeslaMate | `4.5.x`（参考 `4.5.0`） | 仅维护与升级提示，不强改官方容器 |
| Grafana | `13.3.x`（内置于 `teslamate/grafana:4.5.0`） | 通过本地 HTTP API 改密与汉化，不改官方镜像 |
| PostgreSQL | `17` | **严禁跨主版本直接升级镜像**，跨版须用 `pg_dump` / `pg_restore` 迁移 |
| 包版本 | `0.1.0-r1`（`AGPL-3.0-or-later`） | 免签名分发，发布附 `SHA256SUMS.txt` 强制校验 |

---

## 一键安装与卸载

> **状态**：v0.1.0 已完成并在 iStoreOS 软路由真机部署验证。尚未在干净虚拟机全流程真装验证（开发机无虚拟化运行时），新装用户请先备份、按离线模式试装。**告警通知（Webhook 真实推送）与异地备份（rclone 连接真实云盘）**已完成逻辑实现并通过静态/演练检查，但尚未连接真实外部通知渠道/云盘实测，使用前建议先点击测试/演练。GitHub Release v0.1.0 已发布（仓库公开前需登录下载）。

### 0. 准备工作：把安装脚本或安装包放到路由器上

开始前，先通过 SSH 登录路由器，按下面任一方式把文件拿到路由器本地：

- **方式 A（有 Release 后推荐）**：从 GitHub Releases 下载对应格式的 `.ipk` / `.apk` 与 `SHA256SUMS.txt`（以及仓库中的 `istoreos/install.sh`），上传到路由器同一目录。
- **方式 B（直接拉取仓库源码）**：
  ```sh
  git clone https://github.com/louissslx/teslamate-manager.git
  cd teslamate-manager
  ```

> **提示（iStoreOS / OpenWrt 24.10 新装环境）**：如果路由器尚未安装 `openssl-util`、`curl` 等硬依赖，请先执行一次 `opkg update`，避免安装本地 `.ipk` 时提示找不到依赖。

### 1. iStoreOS / OpenWrt 安装（推荐）

**在线模式（自动识别 `opkg` / `apk` 并强制校验 `SHA256SUMS.txt`）：**

```sh
# 在线模式：Release v0.1.0 已发布后可用：
# sh istoreos/install.sh --mode online --repo louissslx/teslamate-manager --tag latest
```

**离线本地包模式（配合 `SHA256SUMS.txt` 校验）：**

```sh
# iStoreOS 24.10 (.ipk) — 若首次安装缺依赖，请先执行 opkg update
sh istoreos/install.sh --mode offline \
  --pkg ./luci-app-teslamate_0.1.0-r1_all.ipk \
  --sha256sums ./SHA256SUMS.txt

# OpenWrt 25.12 (.apk)
sh istoreos/install.sh --mode offline \
  --pkg ./luci-app-teslamate-0.1.0-r1.apk \
  --sha256sums ./SHA256SUMS.txt
```

**离线源码覆盖模式（也用于快速回滚）：**

```sh
sh istoreos/install.sh --mode offline --source-dir /path/to/teslamate-manager
```

安装完成后运行自检：

```sh
sh /usr/share/teslamate-onekey/istoreos/verify-install.sh
```

### 2. 通用 NAS / Linux CLI 安装（无需 LuCI）

```sh
tar -xzf teslamate-onekey-cli-0.1.0.tar.gz
cd teslamate-onekey-cli-0.1.0
sh tm-cli
```

### 3. 干净卸载（保留用户配置与数据）

卸载只移除插件代码与 `/usr/share/teslamate-onekey`，**绝不删除** `/etc/config/teslamate`、`/etc/teslamate-onekey`、备份目录 `/var/backups/teslamate-onekey` 与任何 Docker 数据卷。

```sh
# 交互式多重确认卸载
sh istoreos/install.sh --uninstall

# 或非交互确认卸载（须显式传入确认口令 UNINSTALL）
sh istoreos/install.sh --uninstall --yes --confirm-token UNINSTALL
```

### 4. Release 附件校验（免签名 + SHA256）

本包采用免签名构建，请务必在安装前核对 `SHA256SUMS.txt`：

```sh
sh scripts/sha256sums.sh verify SHA256SUMS.txt .
# 或使用系统工具直接校验
sha256sum -c SHA256SUMS.txt
```

---

## 仅限局域网使用安全声明

- **严禁公网映射**：TeslaMate（默认 `4000`）与 Grafana（默认 `3000`）请仅绑定局域网地址（`LAN_IP`），切勿直接映射到公网；如需远程访问，请通过 WireGuard / Tailscale 等加密内网方式接入。
- **数据库与 MQTT 不暴露宿主机端口**：`common/docker-compose.yml` 参考模板中 PostgreSQL 与 Mosquitto 仅在 Docker 内网通信。
- **独立离线保管 `ENCRYPTION_KEY`**：`backup.sh` 仅做数据库逻辑备份（`pg_dump`），**不包含** `ENCRYPTION_KEY`。丢失该密钥会导致数据库中保存的特斯拉令牌无法解密。
- **账号与凭据边界**：本工具不经手、不存储特斯拉账号密码；令牌、Grafana API Key、Webhook 与 rclone 配置统一存于 `/etc/teslamate-onekey/`（目录 `700`、文件 `600`），严禁放入 `/www` 等 Web 目录。
- **页面权限与 403 排查**：LuCI 静态文件/menu/ACL 必须 `644`，目录与 RPCD/CGI 脚本必须 `755`；若页面报 403，请执行 `sh /usr/share/teslamate-onekey/istoreos/verify-install.sh` 核查。
- **不擅自改代理配置**：Fake-IP 检测脚本只做容器内探测与文字指引，不修改 Nikki / OpenClash / PassWall 配置文件。

---

## 常见问题（FAQ）

### Q1. 国内环境拉取镜像失败或超时？
项目内置 `common/registries.conf` 与 `common/registry-check.sh` 国内镜像源测速与可用性检测逻辑。运行部署向导（或直接执行 `sh /usr/share/teslamate-onekey/common/registry-check.sh`），按实测可达性选择可用源后再拉取镜像。详见 [docs/国内网络与代理避坑.md](docs/国内网络与代理避坑.md)。

### Q2. 提示 Fake-IP 或无法连接特斯拉 API？
部分旁路由/代理工具（Nikki / OpenClash / PassWall）会将域名解析为 `198.18.0.0/15` 等 Fake-IP，导致容器内 HTTPS 连接异常。可运行：

```sh
sh /usr/share/teslamate-onekey/common/fakeip-check.sh
```

脚本会检测容器内 DNS 与 HTTPS 连通性，并输出对应代理软件的直连/白名单指引（不自动改写你的代理配置）。

### Q3. 为什么升级时拒绝从 PostgreSQL 15/16 直接升到 17？
PostgreSQL 大版本之间数据目录格式不兼容，直接切换镜像会导致数据库无法启动甚至损坏。`common/upgrade.sh` 已内置 PG 主版本跨版守卫：检测到主版本变更会直接拦截，并提示通过 `pg_dump` → 新卷初始化 → `pg_restore` 完成迁移。详见 [docs/升级与回滚演练手册.md](docs/升级与回滚演练手册.md)。

### Q4. 如何使用部署向导接管已有 TeslaMate？
向导 `common/wizard.sh` 在检测到已有容器或 Docker 数据卷时，会自动进入「保护模式：只接管现有部署，不覆盖数据」，禁止覆盖或重建已有卷。

---

## 提 Issue 附脱敏诊断包指引

反馈问题时，请先生成脱敏诊断包（脚本会自动打码脱敏，移除令牌、私钥、密码、VIN、邮箱、精确经纬度与公网 IP；为便于网络排障，**会保留局域网地址（192.168/10/172.16-31）与 Fake-IP**）：

```sh
sh /usr/share/teslamate-onekey/common/diag-bundle.sh --generate
```

> **上传前务必人工复核**：请解压检查生成压缩包内的日志与配置摘要，确认不包含你的车牌、车辆名称、家庭地址、真实 IP、域名、VIN、Tailscale 地址或任何个人凭据后再贴到 Issue。

---

## 开源协议、维护说明与致谢

- **开源协议**：本项目遵循 **`AGPL-3.0-or-later`**（详见 [LICENSE](LICENSE)）。上游 [TeslaMate](https://github.com/teslamate-org/teslamate) 自 `v3.0.0` 起同样使用 `AGPL-3.0-or-later`。
- **非官方与维护随缘说明**：本项目为个人自研与自用衍生开源工具，与 Tesla, Inc. 及 TeslaMate 官方团队无任何隶属、背书或合作关系；业余维护，**更新与 Issue 回复随缘**，使用前请务必做好备份并自行评估风险。
- **中文仪表盘包致谢**：
  - 本项目中文仪表盘包导入功能（`common/cn-dashboards.sh`）支持按需在本机导入 **[wjsall/teslamate-chinese-dashboards](https://github.com/wjsall/teslamate-chinese-dashboards)**（含峰谷电价等社区增强图表，许可证：`AGPL-3.0-or-later`）。
  - 本仓库**仅分发自研脚本、LuCI 代码与独立标题中英文对照表（`common/zh-pack/zh_map.json`）**，**不包含也不再分发任何修改后的上游仪表盘 JSON 文件**。
