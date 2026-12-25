#!/bin/sh
# 安装后自检与敏感配置 600 权限巡检（防 LuCI 静态文件 403 复发 + 安全模块 敏感配置 600 巡检）
# 用法:
#   sh verify-install.sh                                      全量安装与权限自检（全部通过 exit 0，任一失败 exit 1）
#   sh verify-install.sh --perm-audit-json [--compose-dir D]  仅巡检 .env/webhook/rclone 等敏感配置 600 权限并输出 JSON（供总览健康检查与 告警引擎 红点复用）
set -u

MODE="full"
ROOTFS="${TM_ROOTFS:-}"
COMPOSE_DIR="${COMPOSE_DIR:-}"
CONFIG_DIR_EXPLICIT=""
if [ -n "${ONEKEY_CONFIG_DIR:-}" ]; then
    CONFIG_DIR_EXPLICIT="${ONEKEY_CONFIG_DIR}"
fi
RCLONE_CONF_ARG="${RCLONE_CONFIG:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --perm-audit-json) MODE="perm_audit_json"; shift ;;
        --rootfs) [ $# -ge 2 ] && { ROOTFS="$2"; shift 2; } || shift ;;
        --compose-dir) [ $# -ge 2 ] && { COMPOSE_DIR="$2"; shift 2; } || shift ;;
        --config-dir) [ $# -ge 2 ] && { CONFIG_DIR_EXPLICIT="$2"; shift 2; } || shift ;;
        --rclone-conf) [ $# -ge 2 ] && { RCLONE_CONF_ARG="$2"; shift 2; } || shift ;;
        *) shift ;;
    esac
done

# 规范化 ROOTFS（去尾斜杠；仅 "/" 视为空）
ROOTFS="${ROOTFS%/}"
if [ -n "$CONFIG_DIR_EXPLICIT" ]; then
    CONFIG_DIR="$CONFIG_DIR_EXPLICIT"
else
    CONFIG_DIR="${ROOTFS}/etc/teslamate-onekey"
fi

json_esc() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g; s/\r//g' | tr '\n' ' '
}

get_file_perm() {
    f="$1"
    p="$(stat -c '%a' "$f" 2>/dev/null || true)"
    if [ -n "$p" ]; then
        printf '%s' "$p"
        return 0
    fi
    # 兜底：部分精简环境 stat 不支持 -c，尝试 -f %Lp (BSD/macOS)
    p="$(stat -f '%Lp' "$f" 2>/dev/null || true)"
    if [ -n "$p" ]; then
        printf '%s' "$p"
        return 0
    fi
    printf '?'
}

detect_compose_dir() {
    if [ -n "$COMPOSE_DIR" ] && [ -d "$COMPOSE_DIR" ]; then
        printf '%s' "$COMPOSE_DIR"
        return 0
    fi
    if command -v uci >/dev/null 2>&1; then
        c_uci="$(uci -q get teslamate.main.compose_dir 2>/dev/null || true)"
        if [ -n "$c_uci" ] && [ -d "$c_uci" ]; then
            printf '%s' "$c_uci"
            return 0
        fi
    fi
    if [ -f "${CONFIG_DIR}/onekey.env" ]; then
        c_env="$(sed -n 's/^COMPOSE_DIR=//p' "${CONFIG_DIR}/onekey.env" 2>/dev/null | head -n 1 | tr -d "\"'\r")"
        if [ -n "$c_env" ] && [ -d "$c_env" ]; then
            printf '%s' "$c_env"
            return 0
        fi
    fi
    for cand in /root/teslamate /opt/teslamate /mnt/sata1-1/teslamate /etc/teslamate; do
        if [ -f "${cand}/docker-compose.yml" ] || [ -f "${cand}/compose.yml" ] || [ -f "${cand}/.env" ]; then
            printf '%s' "$cand"
            return 0
        fi
    done
    printf ''
}

# 收集需强制 600 权限的敏感配置文件（仅输出实际存在且去重后的路径，每行一条）
collect_secret_files() {
    seen="|"
    add_if_exists() {
        p="$1"
        [ -n "$p" ] && [ -e "$p" ] || return 0
        case "$seen" in
            *"|${p}|"*) return 0 ;;
        esac
        seen="${seen}${p}|"
        printf '%s\n' "$p"
    }

    # 1. /etc/teslamate-onekey/*.env 与受限配置（含 webhook/alert/rclone 配置）
    for f in \
        "${CONFIG_DIR}"/*.env \
        "${CONFIG_DIR}/webhook.conf" \
        "${CONFIG_DIR}/webhook.json" \
        "${CONFIG_DIR}/alert.conf" \
        "${CONFIG_DIR}/alert.json" \
        "${CONFIG_DIR}/alert-state.json" \
        "${CONFIG_DIR}/rclone.conf" \
        "${CONFIG_DIR}/cn-dashboards-state.json" \
        "${CONFIG_DIR}/wizard-state.json" \
        "${CONFIG_DIR}/backup-status.json"; do
        add_if_exists "$f"
    done

    # 2. Docker Compose 旁 .env
    cdir="$(detect_compose_dir)"
    if [ -n "$cdir" ]; then
        add_if_exists "${cdir}/.env"
    fi

    # 3. rclone 常见配置路径（及显式指定路径）
    add_if_exists "$RCLONE_CONF_ARG"
    add_if_exists "/root/.config/rclone/rclone.conf"
    if [ -n "${HOME:-}" ] && [ "${HOME}" != "/root" ]; then
        add_if_exists "${HOME}/.config/rclone/rclone.conf"
    fi
}

run_perm_audit_json() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    checked_count=0
    failed_count=0
    items_json=""
    files_list="$(collect_secret_files)"

    if [ -n "$files_list" ]; then
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            checked_count=$((checked_count + 1))
            actual="$(get_file_perm "$f")"
            item_ok="false"
            if [ "$actual" = "600" ]; then
                item_ok="true"
            else
                failed_count=$((failed_count + 1))
            fi
            fix_cmd="chmod 600 ${f}"
            entry="$(printf '{"path":"%s","expected":"600","actual":"%s","ok":%s,"fix_cmd":"%s"}' \
                "$(json_esc "$f")" "$(json_esc "$actual")" "$item_ok" "$(json_esc "$fix_cmd")")"
            if [ -z "$items_json" ]; then
                items_json="$entry"
            else
                items_json="${items_json},${entry}"
            fi
        done <<EOF
$files_list
EOF
    fi

    all_ok="true"
    alert_red_dot="false"
    alert_code=""
    if [ "$failed_count" -gt 0 ]; then
        all_ok="false"
        alert_red_dot="true"
        alert_code="perm_600_violation"
    fi

    printf '{"ok":true,"available":true,"checked_at":"%s","all_ok":%s,"alert_red_dot":%s,"alert_code":"%s","checked_count":%s,"failed_count":%s,"items":[%s]}\n' \
        "$checked_at" "$all_ok" "$alert_red_dot" "$alert_code" "$checked_count" "$failed_count" "$items_json"
    exit 0
}

if [ "$MODE" = "perm_audit_json" ]; then
    run_perm_audit_json
fi

fail=0
check() { # 路径 应有权限
    if [ ! -e "$1" ]; then
        printf '[FAIL] 缺失: %s\n' "$1"; fail=1; return
    fi
    actual="$(get_file_perm "$1")"
    if [ "$actual" = "$2" ]; then
        printf '[OK] %s %s\n' "$2" "$1"
    else
        printf '[FAIL] %s 权限 %s，应为 %s（修复: chmod %s %s）\n' "$1" "$actual" "$2" "$2" "$1"
        fail=1
    fi
}

# LuCI 静态文件、菜单、ACL、RPCD、CGI、UCI
# view 文件名带页面构建号（缓存失效），按 menu 路径核对实际文件
view_path="$(sed -n 's/.*"path": *"teslamate\/\(overview-[A-Za-z0-9._-]*\)".*/\1/p' "${ROOTFS}/usr/share/luci/menu.d/luci-app-teslamate.json" 2>/dev/null | head -1)"
if [ -n "$view_path" ]; then
    check "${ROOTFS}/www/luci-static/resources/view/teslamate/${view_path}.js" 644
else
    printf '[FAIL] menu 未指向带构建号的 view 文件\n'
    fail=1
fi
# menu 路径必须与 lib.sh 构建号一致，且构建号不许带点
# （LuCI require 把 . 换成 /，带点路径会请求子目录 URL 导致白屏）
page_build="$(sed -n 's/^TM_PAGE_BUILD="\([^"]*\)".*/\1/p' "${ROOTFS}/usr/share/teslamate-onekey/common/lib.sh" 2>/dev/null | head -1)"
case "$page_build" in
    ""|*[!A-Za-z0-9_-]*)
        printf '[FAIL] 页面构建号非法或缺失: %s（只许字母/数字/连字符/下划线，禁止带点）\n' "${page_build:-<空>}"
        fail=1
        ;;
    *)
        if [ "$view_path" != "overview-${page_build}" ]; then
            printf '[FAIL] menu view 路径 %s 与构建号 overview-%s 不一致（缓存失效改名未生效）\n' "${view_path:-<空>}" "$page_build"
            fail=1
        else
            printf '[OK] menu view 路径与页面构建号一致: %s\n' "$view_path"
        fi
        ;;
esac
check "${ROOTFS}/www/luci-static/resources/view/teslamate" 755
check "${ROOTFS}/www/luci-static/resources/view/teslamate/locales" 755
check "${ROOTFS}/www/luci-static/resources/view/teslamate/locales/zh.json" 644
check "${ROOTFS}/www/luci-static/resources/view/teslamate/locales/en.json" 644
check "${ROOTFS}/www/cgi-bin/teslamate-transfer" 755
check "${ROOTFS}/usr/share/luci/menu.d/luci-app-teslamate.json" 644
check "${ROOTFS}/usr/share/rpcd/acl.d/luci-app-teslamate.json" 644
check "${ROOTFS}/usr/libexec/rpcd/luci.teslamate" 755
check "${ROOTFS}/etc/config/teslamate" 644

# 密钥与备份目录
check "${CONFIG_DIR}" 700
check "${ROOTFS}/var/backups/teslamate-onekey" 700

# common 脚本（全部 755）
check "${ROOTFS}/usr/share/teslamate-onekey/common" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/lib.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/task-runner.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/backup.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/backup-manage.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/restore.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/check-update.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/fakeip-check.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/grafana-password.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/token-status.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/upgrade.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/rollback.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/cn-dashboards.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/bundle.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/port-change.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/diag-bundle.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/docker-disk.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/alert-engine.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/alert-hook.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/tm-cli.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/registry-check.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/wizard.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/offsite-backup.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/self-update.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/istoreos/verify-install.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/zh-pack/apply-zh.sh" 755
check "${ROOTFS}/usr/share/teslamate-onekey/common/locales/check-locales.sh" 755

# 数据、双语 JSON 与 打包模块 新增只读模板（全部 644）
check "${ROOTFS}/usr/share/teslamate-onekey/common/zh-pack/zh_map.json" 644
check "${ROOTFS}/usr/share/teslamate-onekey/common/zh-pack/uid_map.json" 644
check "${ROOTFS}/usr/share/teslamate-onekey/common/locales/zh.json" 644
check "${ROOTFS}/usr/share/teslamate-onekey/common/locales/en.json" 644
check "${ROOTFS}/usr/share/teslamate-onekey/common/docker-compose.yml" 644
check "${ROOTFS}/usr/share/teslamate-onekey/common/.env.example" 644
check "${ROOTFS}/usr/share/teslamate-onekey/common/registries.conf" 644

# 密钥与受限配置文件（.env / webhook / rclone / 状态文件）如存在必须 600
secret_files="$(collect_secret_files)"
if [ -n "$secret_files" ]; then
    while IFS= read -r f; do
        [ -n "$f" ] && check "$f" 600
    done <<EOF
$secret_files
EOF
fi

[ "$fail" -eq 0 ] && printf '[OK] 全部通过\n' || printf '[FAIL] 有项目未通过，按上面修复命令处理后重跑\n'
exit "$fail"
