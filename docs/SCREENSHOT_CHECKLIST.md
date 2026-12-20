# 仓库截图清单与截取说明（发布准备）

> 脱敏要求：所有截图必须使用假数据/干净环境，禁止出现真实路径、账号、车牌、车辆名、地点、局域网 IP、域名、Tailscale 地址或任何密钥令牌。

## 已完成截图（干净假环境实截）

| 文件 | 尺寸目标 | 状态 | 说明 |
|---|---|---|---|
| `docs/images/cli-menu-zh.png` | 宽约 1600px PNG | ✅ 已截取 | `tm-cli.sh` 中文交互菜单（假环境 `TM_ROOTFS`/假 `docker` 渲染，零真实路径/账号） |
| `docs/images/cli-menu-en.png` | 宽约 1600px PNG | ✅ 已截取 | `tm-cli.sh` 英文交互菜单（`TM_LANG=en`，假环境渲染，零真实路径/账号） |

## 待真机/虚拟机补拍截图（LuCI 四图）

当前本地环境无可用虚拟化或真实 iStoreOS/OpenWrt 宿主机，以下 4 张截图**不硬凑伪造**，待真机验收时按下面方法补拍：

| 文件 | 对应页面/Tab | 建议尺寸 | 脱敏检查点 |
|---|---|---|---|
| `docs/images/luci-overview.png` | 服务 → TeslaMate → 概览 | 宽 ~1600px（桌面端） | 隐藏真实 LAN IP / 域名 / 车牌 / 账号；用示例 `192.0.2.10` 或打码 |
| `docs/images/luci-backup.png` | 服务 → TeslaMate → 备份与恢复 | 宽 ~1600px | 遮蔽真实备份文件名中的敏感路径、rclone 远端名称与 Bucket |
| `docs/images/luci-upgrade.png` | 服务 → TeslaMate → 升级与回滚 | 宽 ~1600px | 确认无真实令牌/Webhook 地址，展示 PG 跨版守卫或升级前快照提示 |
| `docs/images/luci-wizard.png` | 服务 → TeslaMate → 部署向导 / 代理检测 | 宽 ~1600px | 确认 Fake-IP 检测结果与镜像源测活无真实公网出口 IP |

### 真机补拍步骤

1. 在 iStoreOS `24.10`（或 OpenWrt `25.12`）测试机安装 `luci-app-teslamate` 并运行 `sh /usr/share/teslamate-onekey/istoreos/verify-install.sh` 确认权限通过。
2. 浏览器打开 **服务 → TeslaMate**，窗口宽度调整至 `1600px` 左右，禁用浏览器书签栏/扩展敏感信息。
3. 使用系统截图工具或浏览器开发者工具（`Capture screenshot`）依次截取上述 4 个 Tab，保存至 `docs/images/` 对应文件名。
4. 截取后人工放大检查四边及日志区域，确认无真实 IP、域名、用户名、令牌、车牌或地点后再提交仓库。
