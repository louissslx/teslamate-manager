# TeslaMate Manager · 特斯拉数据管理工具

> 告别手敲 Docker 命令：iStoreOS / OpenWrt 图形面板 & NAS 菜单一键部署、排错、备份、升级 TeslaMate（支持导入中文峰谷电价仪表盘）

**中文** | [English](README.en.md)

面向 **iStoreOS / OpenWrt 软路由与通用 NAS / Linux Docker 环境** 的免费开源 TeslaMate 管理工具（路由器 LuCI 后台页面 + SSH 交互菜单）。无需手敲复杂命令，不重装现有容器、不动已有数据卷，一站式完成部署接管、状态排错、定时备份、安全升级与中文仪表盘导入。

[国内网络与代理避坑](docs/国内网络与代理避坑.md) · [升级与回滚演练手册](docs/升级与回滚演练手册.md) · [问题反馈（Issues）](https://github.com/louissslx/teslamate-manager/issues)

![LuCI 总览与状态（真机截图，已脱敏）](docs/images/luci-overview.png)

*LuCI 服务页真机截图（已脱敏）：快捷入口、容器状态总览与敏感配置 600 权限巡检。*

**为什么用它？把折腾命令变成点点鼠标：**

- **告别手敲指令，图形化一键部署 / 接管**：6 步向导自动测速、生成配置；已有 TeslaMate 部署自动进入保护模式，**只接管不覆盖原有数据**。
- **容器状态与排错一目了然**：不再对着黑框猜“为什么连不上车”，面板直接看容器存活、国内镜像源测速、Fake-IP 代理冲突自检（只给指引不改代理配置）与一键脱敏诊断。
- **防丢备份与可回退升级**：定时备份 7 日 / 4 周 / 3 月保留、手动备份可锁定防误删、加密迁移包换机导入；升级前自动备份、健康检查与双回滚，拦截 PostgreSQL 跨主版本误升。
- **一键导入中文峰谷电价仪表盘**：按需拉取社区项目 [wjsall/teslamate-chinese-dashboards](https://github.com/wjsall/teslamate-chinese-dashboards)（AGPL-3.0-or-later），本项目只提供导入与管理，**不冒充原创、不再分发上游 JSON**，署名见文末致谢。

| 你装在哪 | 用什么入口 | 下载 |
|---|---|---|
| iStoreOS / OpenWrt 软路由 | LuCI 服务页（路由器后台内） | `.ipk`（24.10.x）/ `.apk`（25.12+） |
| 群晖 / 飞牛 / 绿联 / 通用 NAS、Linux 服务器 | `tm-cli` 命令行交互菜单（SSH） | `teslamate-onekey-cli-*.tar.gz` |

> 无独立网页面板：NAS 端不另开端口开网页，管理走 SSH 菜单，避免多一个可被爆破的入口。仅限局域网使用，勿把 4000/3000 映射到公网。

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
| 包版本 | `0.1.1-r1`（`AGPL-3.0-or-later`） | 免签名分发，发布附 `SHA256SUMS.txt` 强制校验 |

---

## 一键安装与卸载

> **当前验证状态（诚实标注）**：v0.1.1 已完成并在 iStoreOS 软路由真机部署验证日常管理与备份；尚未在干净虚拟机完成全流程真装验证，新装用户请先备份。**升级双回滚**（同时还原旧镜像版本和数据库快照）代码已实现但尚未在真机完成端到端演练（见[演练手册](docs/升级与回滚演练手册.md)）；**告警通知（Webhook 真实推送）与异地备份（rclone 连接真实云盘）**已完成逻辑实现并通过静态/演练检查，但尚未连接真实外部通知渠道/云盘实测，使用前请先点击测试/演练。GitHub Release v0.1.1 已发布，可在 [Releases](https://github.com/louissslx/teslamate-manager/releases) 下载。

### 1. iStoreOS / OpenWrt 两行在线一键安装（推荐）

SSH 登录路由器后直接执行（自动识别 `opkg` / `apk` 并强制校验 `SHA256SUMS.txt`）：

```sh
curl -fsSL -o install.sh https://raw.githubusercontent.com/louissslx/teslamate-manager/main/istoreos/install.sh
sh ./install.sh --mode online --repo louissslx/teslamate-manager --tag latest
```

> **提示（iStoreOS / OpenWrt 24.10 新装环境）**：如果路由器尚未安装 `openssl-util`、`curl` 等硬依赖，请先执行一次 `opkg update`，避免安装 `.ipk` 时提示找不到依赖。

安装完成后运行自检：

```sh
sh /usr/share/teslamate-onekey/istoreos/verify-install.sh
```

<details>
<summary>网络受限备选：离线三件套本地包安装 / 源码覆盖模式</summary>

#### 方式 A：离线本地包模式（配合 `SHA256SUMS.txt` 校验）

从 [Releases](https://github.com/louissslx/teslamate-manager/releases) 下载对应格式的 `.ipk` / `.apk` 与 `SHA256SUMS.txt`，并从仓库 `istoreos/` 目录单独下载 `install.sh`（Release 附件中不含 `install.sh`），三者上传到路由器同一目录后执行：

```sh
# iStoreOS 24.10 (.ipk) — 若首次安装缺依赖，请先执行 opkg update
sh ./install.sh --mode offline \
  --pkg ./luci-app-teslamate_0.1.1-r1_all.ipk \
  --sha256sums ./SHA256SUMS.txt

# OpenWrt 25.12 (.apk)
sh ./install.sh --mode offline \
  --pkg ./luci-app-teslamate-0.1.1-r1.apk \
  --sha256sums ./SHA256SUMS.txt
```

#### 方式 B：离线源码覆盖模式（也用于快速回滚）

```sh
git clone https://github.com/louissslx/teslamate-manager.git
cd teslamate-manager
sh istoreos/install.sh --mode offline --source-dir /path/to/teslamate-manager
```

</details>

### 2. 通用 NAS / Linux CLI 安装（无需 LuCI）

```sh
tar -xzf teslamate-onekey-cli-0.1.1.tar.gz
cd teslamate-onekey-cli-0.1.1
sh tm-cli
```

NAS 用户从 Releases 下载 `teslamate-onekey-cli-0.1.1.tar.gz` 与 `SHA256SUMS.txt` 即可；不用了删掉解压目录就行，不影响 Docker 容器和已有备份。

### 3. 干净卸载（保留用户配置与数据）

卸载只移除插件代码与 `/usr/share/teslamate-onekey`，**绝不删除** `/etc/config/teslamate`、`/etc/teslamate-onekey`、备份目录 `/var/backups/teslamate-onekey` 与任何 Docker 数据卷。

在当初放 `install.sh` 的目录里运行（删了就从仓库 `istoreos/` 重新下载一份；装好的包里不带这个脚本）：

```sh
# 交互式多重确认卸载
sh ./install.sh --uninstall

# 或非交互确认卸载（须显式传入确认口令 UNINSTALL）
sh ./install.sh --uninstall --yes --confirm-token UNINSTALL
```

### 4. Release 附件校验（免签名 + SHA256）

本包采用免签名构建，请务必在安装前核对 `SHA256SUMS.txt`：

```sh
sha256sum -c SHA256SUMS.txt
# 只下载了其中一个包时，其他文件提示 No such file 是正常的，你下的那个包显示 OK 就行
# 拉了源码且目录内三个发布包齐全时，也可以用：sh scripts/sha256sums.sh verify SHA256SUMS.txt .
```

---

## 界面预览

> 已在 iStoreOS 软路由真机部署验证，提供「总览与状态」「备份与定时」「升级与回滚」「设置与仪表盘」「令牌与指引」五个标签页以及部署向导。以下均为真机截图，统一采用裁切与 100% 实色遮盖/示例数据脱敏（禁用马赛克），已遮蔽真实局域网 IP、路径与采集时间。

### 核心功能（LuCI 图形向导与中文仪表盘）

**部署向导（6 步状态机，已有部署只接管不覆盖数据）**

![部署向导](docs/images/luci-deploy-wizard.png)

**中文仪表盘包一键导入（图表来自 wjsall/teslamate-chinese-dashboards，本项目只做导入管理）**

![中文仪表盘包导入](docs/images/luci-chinese-dashboards.png)

<details>
<summary>展开查看更多功能截图（定时备份 / 升级与双回滚 / 异地备份 / NAS CLI 交互菜单）</summary>

**备份与定时（7 日 / 4 周 / 3 月保留，手动备份可锁定）**

![备份与定时](docs/images/luci-backup.png)

**升级与回滚（升级前备份 + 双回滚，真机端到端演练未做）**

![升级与回滚](docs/images/luci-upgrade.png)

**异地加密包备份（rclone copy，未真连云盘实测，使用前先演练）**

![异地备份](docs/images/luci-offsite-backup.png)

**CLI 交互菜单（通用 NAS / SSH，矢量菜单示意图）**

![CLI Menu ZH](docs/images/cli-menu-zh.svg)

</details>

---

## 仅限局域网使用安全声明

- **严禁公网映射**：TeslaMate（默认 `4000`）与 Grafana（默认 `3000`）请仅绑定局域网地址（`LAN_IP`），切勿直接映射到公网；如需远程访问，请通过 WireGuard / Tailscale 等加密内网方式接入。
- **数据库与 MQTT 不暴露宿主机端口**：`common/docker-compose.yml` 参考模板中 PostgreSQL 与 Mosquitto 仅在 Docker 内网通信。
- **独立离线保管 `ENCRYPTION_KEY`**：`backup.sh` 仅做数据库逻辑备份（`pg_dump`），**不包含** `ENCRYPTION_KEY`。丢失该密钥会导致数据库中保存的特斯拉令牌无法解密。
- **账号与凭据边界**：本工具不经手、不存储特斯拉账号密码；本工具所需的本地凭据（Grafana 令牌/API Key、Webhook 与 rclone 配置）统一存于 `/etc/teslamate-onekey/`（目录 `700`、文件 `600`），严禁放入 `/www` 等 Web 目录。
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

## 问题反馈与脱敏诊断包指引

遇到 Bug 或有功能建议，欢迎前往 [GitHub Issues](https://github.com/louissslx/teslamate-manager/issues) 反馈，**切勿在 Issue 中贴出任何令牌、密码、私钥或 `ENCRYPTION_KEY`**。

提交排障问题时，建议附上脱敏诊断包（脚本会自动打码脱敏，移除令牌、私钥、密码、VIN、邮箱、精确经纬度与公网 IP；为便于网络排障，**会保留局域网地址（192.168/10/172.16-31）与 Fake-IP**）：

```sh
sh /usr/share/teslamate-onekey/common/diag-bundle.sh --generate
```

> **上传前务必人工复核**：请解压检查生成压缩包内的日志与配置摘要，确认不包含你的车牌、车辆名称、家庭地址、真实 IP、域名、VIN、Tailscale 地址或任何个人凭据后再贴到 Issue。

---

## 开源协议、维护说明与致谢

- **开源协议**：本项目遵循 **`AGPL-3.0-or-later`**（详见 [LICENSE](LICENSE)）。上游 [TeslaMate](https://github.com/teslamate-org/teslamate) 自 `v3.0.0` 起同样使用 `AGPL-3.0-or-later`。
- **非官方与持续维护说明**：本项目为个人开源工具，与 Tesla, Inc. 及 TeslaMate 官方团队无任何隶属、背书或合作关系；项目持续积极更新与迭代，使用前请务必做好备份并自行评估风险。
- **中文仪表盘包致谢**：
  - 本项目中文仪表盘包导入功能（`common/cn-dashboards.sh`）支持按需在本机导入 **[wjsall/teslamate-chinese-dashboards](https://github.com/wjsall/teslamate-chinese-dashboards)**（含峰谷电价等社区增强图表，许可证：`AGPL-3.0-or-later`）。
  - 本仓库**仅分发自研脚本、LuCI 代码与独立标题中英文对照表（`common/zh-pack/zh_map.json`）**，**不包含也不再分发任何修改后的上游仪表盘 JSON 文件**。

---

## 支持这个项目

本项目持续更新维护。如果它帮你省下了折腾时间，欢迎点个 **Star** 让更多车主看到。

如果你愿意请作者喝杯咖啡，也可以通过 [爱发电](https://afdian.com/a/louisdamowang) 自愿打赏。收到的支持会用于测试设备、服务器等投入，帮助项目更快、更持续地更新迭代。

> **说明**：打赏纯属自愿感谢，**不包含**专属技术支持、优先排期或定制开发承诺；项目全部功能免费开源，不打赏也完全不影响使用。
