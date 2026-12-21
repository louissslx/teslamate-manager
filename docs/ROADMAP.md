# 计划 / Roadmap

## 已经能用 / Working today
- 路由器后台管理页面 + 一键部署 / Router admin page with one-click deploy
- 中英文双语界面 / Bilingual Chinese and English interface
- 标准插件打包，兼容新旧两种包格式（.ipk / .apk），GitHub Release（v0.1.1）已发布并持续更新 / Standard packaging for both package formats; GitHub Release (v0.1.1) published and actively updated
- NAS 和服务器命令行版 / Command-line version for NAS and servers
- 分步部署引导，下载源自动切换 / Step-by-step deploy guide with download-source fallback
- 定时备份、旧备份清理、异地备份（逻辑与演练已就绪，真连云盘未实测）/ Scheduled backups, cleanup, off-site backups (logic & dry-run ready; real cloud storage not yet live-tested)
- 中文图表一键导入 / One-click Chinese dashboards import
- 加密迁移文件导出导入 / Encrypted migration export and import
- 改端口、改密码、告警通知（逻辑与演练已就绪，真实 Webhook 推送未实测）、诊断文件 / Ports, password, alerts (logic & dry-run ready; real Webhook delivery not yet live-tested), diagnostics

## 还没验证 / Not yet verified
- 干净虚拟机完整安装验证 / Full install test on clean virtual machines
- 一键升级与回滚真机端到端演练 / End-to-end on-device upgrade & rollback drill
- 告警通知（Webhook 真实发送到钉钉/企业微信/Bark/Telegram 等外部渠道）/ Real Webhook alert delivery to external notification channels
- 异地备份（rclone 连接真实云盘/S3/WebDAV 执行远端上传）/ Off-site backup via rclone against real cloud storage

## 暂缓 / Deferred
- 独立网页管理界面：安全维护成本高，NAS 和服务器先用命令行菜单
- Standalone web admin page: high security maintenance cost; NAS and servers use the command-line menu for now
