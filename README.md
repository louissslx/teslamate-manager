# TeslaMate iStoreOS Panel

[English](README.en.md)

在 iStoreOS / OpenWrt 软路由后台管理 TeslaMate 的服务页：一键部署、状态查看、定时备份、中文仪表盘导入、加密包导出导入、改端口、改 Grafana 密码、诊断包。

> 自用项目，偶尔更新，问题不保证回复。源码整理中，正式发布前请勿用于生产。

## 功能
- 一键部署 TeslaMate（官方镜像，随机强密钥，端口只绑局域网）
- 状态面板：容器、版本、令牌状态、备份列表
- 每日定时备份，保留策略自动清理旧备份
- wjsall 中文仪表盘包一键导入与更新检查
- 加密包导出/导入（换机迁移，含密钥与全部数据）
- 改 4000/3000 端口、改 Grafana 密码
- 脱敏诊断包（不含密钥账号，可发维护者或喂自己的 AI）
- Fake-IP 检测与白名单复制指引

## 出处与许可证
- TeslaMate 本体：https://github.com/teslamate-org/teslamate （AGPL-3.0）
- 中文仪表盘：https://github.com/wjsall/teslamate-chinese-dashboards （AGPL-3.0，本项目只做一键导入，不打包分发其文件）
- 本项目：AGPL-3.0-or-later

## 说明
特斯拉令牌需用户本人用 Tesla Auth 等工具生成后粘贴，本项目不代输特斯拉账号密码。
