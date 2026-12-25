# TeslaMate Manager · 特斯拉数据管理工具

> 特斯拉行车/充电记录管理：软路由 / NAS 一键部署 · 备份恢复 · 仪表盘包管理 · 中文汉化 · 峰谷电价

**中文** | [English](README.en.md)

面向 **iStoreOS / OpenWrt 局域网与通用 NAS/Linux Docker 环境** 的 TeslaMate 管理工具（路由器后台页面 + 命令行菜单）——不重装现有容器、不动数据卷，提供部署向导、备份恢复、仪表盘包管理（预设中文全功能包/英文增强包/官方原版，多包共存、导入预览、同 UID 冲突默认跳过、单包卸载、自动汉化可关，LuCI 与 CLI 同步）、升级与回退（同时还原旧版本和数据库，升级后核对容器实际版本防假成功）、工具自更新（只查官方正式版，手动确认才装，校验码对不上绝不装）、Fake-IP 检测、国内镜像源测活（放宽超时并自动重试，慢代理不再误报不可达）、Grafana 改密/汉化与自动打码脱敏诊断。页面地址带构建号，工具更新后普通窗口打开即新版、不用强制刷新；导入/卸载等操作完成后页面状态自动重新采集。

[国内网络与代理避坑](docs/国内网络与代理避坑.md) · [升级与回滚演练手册](docs/升级与回滚演练手册.md) · [问题反馈（Issues）](https://github.com/louissslx/teslamate-manager/issues)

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
| TeslaMate | `4.6.x`（真机验证 `4.5.0` → `4.6.0` 一键升级） | 仅维护与升级提示，不强改官方容器 |
| Grafana | 内置于 `teslamate/grafana:4.6.0` | 通过本地 HTTP API 改密与汉化，不改官方镜像 |
| PostgreSQL | `17` | **严禁跨主版本直接升级镜像**，跨版须用 `pg_dump` / `pg_restore` 迁移 |
| 包版本 | `0.1.2-r1`（`AGPL-3.0-or-later`） | 免签名分发，发布附 `SHA256SUMS.txt` 强制校验 |

---

## 一键安装与卸载

> **状态**：v0.1.2 为当前版本，已在 iStoreOS 软路由真机完整验证：工具自更新入口、一键升级 TeslaMate 4.5.0 → 4.6.0（升级后核对容器实际版本）、双回滚演练（只检不改）校验通过、仪表盘包多包共存与单包卸载隔离、更新后页面免强制刷新、操作后状态自动刷新。尚未在干净虚拟机全流程真装验证，新装用户请先备份、按离线模式试装。**告警通知（Webhook 真实推送）与异地备份（rclone 连接真实云盘）**已完成逻辑实现并通过静态/演练检查，但尚未连接真实外部通知渠道/云盘实测，使用前建议先点击测试/演练；真实回滚（真还原旧版本与数据库）尚未在真机端到端演练，OpenWrt 25.12 .apk 包尚未真机实装。可在 [Releases](https://github.com/louissslx/teslamate-manager/releases) 下载。

### 0. 准备工作：把安装脚本或安装包放到路由器上

开始前，先通过 SSH 登录路由器，按下面任一方式把文件拿到路由器本地：

- **方式 A（推荐）**：从 GitHub Releases 下载对应格式的 `.ipk` / `.apk` 与 `SHA256SUMS.txt`（以及仓库中的 `istoreos/install.sh`），上传到路由器同一目录（`install.sh` 在仓库 `istoreos/` 目录里单独下载，Release 附件里没有它；下面命令按三件套在同一目录写）。
- **方式 B（直接拉取仓库源码）**：
  ```sh
  git clone https://github.com/louissslx/teslamate-manager.git
  cd teslamate-manager
  ```

> **提示（iStoreOS / OpenWrt 24.10 新装环境）**：如果路由器尚未安装 `openssl-util`、`curl` 等硬依赖，请先执行一次 `opkg update`，避免安装本地 `.ipk` 时提示找不到依赖。

### 1. iStoreOS / OpenWrt 安装（推荐）

**在线模式（自动识别 `opkg` / `apk` 并强制校验 `SHA256SUMS.txt`）：**

```sh
curl -fsSL -o install.sh https://raw.githubusercontent.com/louissslx/teslamate-manager/main/istoreos/install.sh
sh ./install.sh --mode online --repo louissslx/teslamate-manager --tag latest
```

**离线本地包模式（配合 `SHA256SUMS.txt` 校验）：**

```sh
# iStoreOS 24.10 (.ipk) — 若首次安装缺依赖，请先执行 opkg update
sh ./install.sh --mode offline \
  --pkg ./luci-app-teslamate_0.1.2-r1_all.ipk \
  --sha256sums ./SHA256SUMS.txt

# OpenWrt 25.12 (.apk)
sh ./install.sh --mode offline \
  --pkg ./luci-app-teslamate-0.1.2-r1.apk \
  --sha256sums ./SHA256SUMS.txt
```

**离线源码覆盖模式（方式 B 拉源码时用，也用于快速回滚）：**

```sh
sh istoreos/install.sh --mode offline --source-dir /path/to/teslamate-manager
```

安装完成后运行自检：

```sh
sh /usr/share/teslamate-onekey/istoreos/verify-install.sh
```

### 2. 通用 NAS / Linux CLI 安装（无需 LuCI）

```sh
tar -xzf teslamate-onekey-cli-0.1.2.tar.gz
cd teslamate-onekey-cli-0.1.2
sh tm-cli
```

NAS 用户从 Releases 下载 `teslamate-onekey-cli-0.1.2.tar.gz` 与 `SHA256SUMS.txt` 即可；不用了删掉解压目录就行，不影响 Docker 容器和已有备份。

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

### CLI 交互菜单（通用 NAS / SSH，菜单示意图）

![CLI Menu ZH](docs/images/cli-menu-zh.svg)

### LuCI 服务页（iStoreOS / OpenWrt）

> 已在 iStoreOS 软路由真机部署验证，提供「总览与状态」「备份与定时」「升级与回滚」「设置与仪表盘」「令牌与指引」五个标签页以及部署向导。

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
- **仪表盘包致谢**：
  - 本项目仪表盘包导入功能（`common/cn-dashboards.sh`）默认按需在本机导入 **[wjsall/teslamate-chinese-dashboards](https://github.com/wjsall/teslamate-chinese-dashboards)**（含峰谷电价等社区增强图表，许可证：`AGPL-3.0-or-later`）；也可填其他 `owner/repo` 导入结构相同的仪表盘包，页面标题/出处/文件夹署名会随仓库变化，非默认包许可证以原仓库为准。预设还包括英文增强包 [jheredianet/Teslamate-CustomGrafanaDashboards](https://github.com/jheredianet/Teslamate-CustomGrafanaDashboards)（MIT）与官方原版 teslamate-org/teslamate；多包共存互不覆盖，CLI 用法 `tm-cli dashboards [status|check|preview|import|verify|uninstall] --repo owner/repo`。工具更新后页面地址带构建号，直接打开即新版不用强制刷新。
  - 本仓库**仅分发自研脚本、LuCI 代码与独立标题中英文对照表（`common/zh-pack/zh_map.json`）**，**不包含也不再分发任何修改后的上游仪表盘 JSON 文件**。

---

## 支持这个项目

本项目持续更新维护。如果它帮你省下了折腾时间，欢迎点个 **Star** 让更多车主看到。

如果你愿意请作者喝杯咖啡，也可以通过 [爱发电](https://afdian.com/a/louisdamowang) 自愿打赏。收到的支持会用于测试设备、服务器等投入，帮助项目更快、更持续地更新迭代。

> **说明**：打赏纯属自愿感谢，**不包含**专属技术支持、优先排期或定制开发承诺；项目全部功能免费开源，不打赏也完全不影响使用。
