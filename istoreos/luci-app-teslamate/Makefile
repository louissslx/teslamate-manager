# OpenWrt / iStoreOS 通用标准包定义（支持 24.10 .ipk 与 25.12 .apk，架构无关 all）
# 源码单一真源：common/ 留在仓库根目录，本 Makefile 通过显式白名单安装到
# $(1)/usr/share/teslamate-onekey/common，并将双语 JSON 同步到 LuCI 静态目录。
# 安全原则：
#   1. 绝不将真实 .env / 密钥 / rclone.conf / webhook / 内部报告打入包内
#   2. 敏感目录 /etc/teslamate-onekey 与 /var/backups/teslamate-onekey 仅在 postinst 以 700 创建
#   3. 卸载/升级不覆盖用户配置（conffiles 保护 /etc/config/teslamate 与 uid_map.json）

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-teslamate
PKG_VERSION:=0.1.2
PKG_RELEASE:=1
PKG_LICENSE:=AGPL-3.0-or-later

# 国际化说明：前端双语唯一真源为 common/locales/{zh,en}.json（不做 po->lmo），
# Makefile 仅保留菜单/包标题英文兜底，不新增 po 目录。
# 注意：不能 include luci.mk——它无条件重定义 Package/$(PKG_NAME)/install
# （仅 cp -pR htdocs/root），会覆盖下方自定义 install，导致 common/locales
# 等 34 个载荷文件缺失且脚本权限被源文件 644 带偏（实证）。
# 改用 package.mk 手工定义包元数据，install 规则由本文件唯一掌控。
include $(TOPDIR)/include/package.mk

define Package/luci-app-teslamate
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI support for TeslaMate LAN Maintenance
  # 硬依赖：仅声明轻量必需组件；docker / python3 / rclone 等大件不强拉，
  # 由运行时 deps_check 与 postinst 软提示。
  DEPENDS:=+luci-base +rpcd +curl +ca-bundle +openssl-util +tar
  PKGARCH:=all
endef

define Package/luci-app-teslamate/description
  TeslaMate LAN maintenance page for iStoreOS/OpenWrt: status, backup,
  Chinese dashboards, port/password changes and deployment wizard.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

define Build/Compile
endef

# 源码定位：默认仓库原地结构（common/ 不复制两份）；SDK 构建时亦可通过变量覆盖
TM_COMMON_DIR ?= $(if $(wildcard $(CURDIR)/common/lib.sh),$(CURDIR)/common,$(CURDIR)/../../common)
TM_VERIFY_SCRIPT ?= $(if $(wildcard $(CURDIR)/verify-install.sh),$(CURDIR)/verify-install.sh,$(CURDIR)/../verify-install.sh)

# 显式白名单（与 scripts/package-manifest.tsv 保持单一契约，禁止通配符误打包敏感/内部文件）
TM_COMMON_ROOT_SCRIPTS := \
	lib.sh \
	task-runner.sh \
	backup.sh \
	backup-manage.sh \
	restore.sh \
	check-update.sh \
	self-update.sh \
	fakeip-check.sh \
	grafana-password.sh \
	token-status.sh \
	upgrade.sh \
	rollback.sh \
	cn-dashboards.sh \
	bundle.sh \
	port-change.sh \
	diag-bundle.sh \
	docker-disk.sh \
	alert-engine.sh \
	alert-hook.sh \
	tm-cli.sh \
	registry-check.sh \
	wizard.sh \
	offsite-backup.sh

define Package/luci-app-teslamate/conffiles
/etc/config/teslamate
/usr/share/teslamate-onekey/common/zh-pack/uid_map.json
/usr/share/teslamate-onekey/common/registries.conf
endef

# 注意：自定义 Package/luci-app-teslamate/install 会替换 luci.mk 默认安装逻辑，
# 因此必须在此显式落位全部 root/、htdocs/、locales 静态副本、verify-install.sh 与 common/，
# 并用 INSTALL_DIR(755) / INSTALL_BIN(755) / INSTALL_DATA(644) 严格锁死权限位（防 uhttpd 403）。
define Package/luci-app-teslamate/install
	@test -f "$(TM_COMMON_DIR)/lib.sh" || { echo "ERROR: TM_COMMON_DIR missing lib.sh: $(TM_COMMON_DIR)" >&2; exit 1; }
	@test -f "$(TM_VERIFY_SCRIPT)" || { echo "ERROR: TM_VERIFY_SCRIPT missing: $(TM_VERIFY_SCRIPT)" >&2; exit 1; }

# 1. 创建目标目录（全部 755，确保 uhttpd 与脚本可穿越）
	$(INSTALL_DIR) \
		$(1)/etc/config \
		$(1)/usr/libexec/rpcd \
		$(1)/usr/share/luci/menu.d \
		$(1)/usr/share/rpcd/acl.d \
		$(1)/www/cgi-bin \
		$(1)/www/luci-static/resources/view/teslamate/locales \
		$(1)/usr/share/teslamate-onekey/istoreos \
		$(1)/usr/share/teslamate-onekey/common \
		$(1)/usr/share/teslamate-onekey/common/zh-pack \
		$(1)/usr/share/teslamate-onekey/common/locales

# 2. LuCI root/ 文件（UCI/Menu/ACL 644；RPCD/CGI 755）
	$(INSTALL_DATA) $(CURDIR)/root/etc/config/teslamate $(1)/etc/config/teslamate
	$(INSTALL_DATA) $(CURDIR)/root/usr/share/luci/menu.d/luci-app-teslamate.json $(1)/usr/share/luci/menu.d/luci-app-teslamate.json
	$(INSTALL_DATA) $(CURDIR)/root/usr/share/rpcd/acl.d/luci-app-teslamate.json $(1)/usr/share/rpcd/acl.d/luci-app-teslamate.json
	$(INSTALL_BIN) $(CURDIR)/root/usr/libexec/rpcd/luci.teslamate $(1)/usr/libexec/rpcd/luci.teslamate
	$(INSTALL_BIN) $(CURDIR)/root/www/cgi-bin/teslamate-transfer $(1)/www/cgi-bin/teslamate-transfer

# 3. LuCI htdocs/ 与前端双语 JSON 静态副本（644，避免前端 fetch locales/*.json 404/403）
	$(INSTALL_DATA) $(CURDIR)/htdocs/luci-static/resources/view/teslamate/overview-v012.js $(1)/www/luci-static/resources/view/teslamate/overview-v012.js
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/locales/zh.json" $(1)/www/luci-static/resources/view/teslamate/locales/zh.json
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/locales/en.json" $(1)/www/luci-static/resources/view/teslamate/locales/en.json

# 4. 安装后自检脚本（755）
	$(INSTALL_BIN) "$(TM_VERIFY_SCRIPT)" $(1)/usr/share/teslamate-onekey/istoreos/verify-install.sh

# 5. common/ 维护脚本（全部 755）
	$(foreach s,$(TM_COMMON_ROOT_SCRIPTS),$(INSTALL_BIN) "$(TM_COMMON_DIR)/$(s)" "$(1)/usr/share/teslamate-onekey/common/$(s)" || exit 1;)
	$(INSTALL_BIN) "$(TM_COMMON_DIR)/zh-pack/apply-zh.sh" $(1)/usr/share/teslamate-onekey/common/zh-pack/apply-zh.sh
	$(INSTALL_BIN) "$(TM_COMMON_DIR)/locales/check-locales.sh" $(1)/usr/share/teslamate-onekey/common/locales/check-locales.sh

# 6. common/ 数据与只读模板（全部 644；docker-compose.yml 与 .env.example 仅作只读模板，不碰用户 compose 目录）
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/zh-pack/zh_map.json" $(1)/usr/share/teslamate-onekey/common/zh-pack/zh_map.json
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/zh-pack/uid_map.json" $(1)/usr/share/teslamate-onekey/common/zh-pack/uid_map.json
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/locales/zh.json" $(1)/usr/share/teslamate-onekey/common/locales/zh.json
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/locales/en.json" $(1)/usr/share/teslamate-onekey/common/locales/en.json
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/docker-compose.yml" $(1)/usr/share/teslamate-onekey/common/docker-compose.yml
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/.env.example" $(1)/usr/share/teslamate-onekey/common/.env.example
	$(INSTALL_DATA) "$(TM_COMMON_DIR)/registries.conf" $(1)/usr/share/teslamate-onekey/common/registries.conf
endef

define Package/luci-app-teslamate/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
mkdir -p /etc/teslamate-onekey /var/backups/teslamate-onekey
chmod 700 /etc/teslamate-onekey /var/backups/teslamate-onekey
# 缓存失效：view 改名带页面构建号 + menu 路径同步，浏览器无旧缓存可命中
# 构建号只许 [A-Za-z0-9_-]：LuCI require 把类名里的 . 换成 /，带点构建号会拼错
# URL 白屏（overview-0.1.2-x -> overview-0/1/2-x.js）；非法时不改名、保留
# overview-v012.js 与原 menu 路径一致，页面至少能打开，并明说警告。
page_build="$$(sed -n 's/^TM_PAGE_BUILD="\([^"]*\)".*/\1/p' /usr/share/teslamate-onekey/common/lib.sh 2>/dev/null | head -1)"
case "$$page_build" in
""|*[!A-Za-z0-9_-]*)
	echo "[luci-app-teslamate] 警告：页面构建号非法或缺失（'$$page_build'，只许字母/数字/连字符/下划线），跳过缓存失效改名，页面保留 overview-v012.js。"
	page_build=""
	;;
esac
if [ -n "$$page_build" ] && [ -f /www/luci-static/resources/view/teslamate/overview-v012.js ]; then
	js_build="$$(sed -n "s/.*TM_PAGE_BUILD_JS = '\([^']*\)'.*/\1/p" /www/luci-static/resources/view/teslamate/overview-v012.js 2>/dev/null | head -1)"
	if [ "$$js_build" != "$$page_build" ]; then
		echo "[luci-app-teslamate] 警告：页面构建号不一致 lib.sh=$$page_build 前端=$$js_build，旧页面提示条可能刷不掉，请同步后重装。"
	fi
	mv /www/luci-static/resources/view/teslamate/overview-v012.js "/www/luci-static/resources/view/teslamate/overview-$$page_build.js"
	for old in /www/luci-static/resources/view/teslamate/overview*.js; do
		[ "$$old" = "/www/luci-static/resources/view/teslamate/overview-$$page_build.js" ] || rm -f "$$old"
	done
	sed -i "s#teslamate/overview-[A-Za-z0-9._-]*#teslamate/overview-$$page_build#" /usr/share/luci/menu.d/luci-app-teslamate.json 2>/dev/null || true
fi
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null || true
if [ -x /etc/init.d/rpcd ]; then
	/etc/init.d/rpcd restart >/dev/null 2>&1 || true
fi
if ! command -v docker >/dev/null 2>&1; then
	echo "[luci-app-teslamate] 提示：未检测到 docker，容器运维功能需安装 Docker 后使用（可在面板 deps_check 查看）。"
fi
if ! command -v python3 >/dev/null 2>&1; then
	echo "[luci-app-teslamate] 提示：未检测到 python3，仪表盘汉化/改密等扩展功能需安装 python3 后使用。"
fi
exit 0
endef

# postinst 改名生成的 overview-<构建号>.js 不在包文件清单里，卸载时包管理器删不掉，
# 靠 postrm 清残留 + 清 LuCI 缓存。升级时旧包 postrm 也可能被调用，此时新版 menu
# 文件还在，绝不能删新版 view——以 menu 文件不存在为真卸载判据。
define Package/luci-app-teslamate/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
if [ ! -f /usr/share/luci/menu.d/luci-app-teslamate.json ]; then
	rm -f /www/luci-static/resources/view/teslamate/overview*.js
	rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null || true
fi
exit 0
endef

$(eval $(call BuildPackage,luci-app-teslamate))
