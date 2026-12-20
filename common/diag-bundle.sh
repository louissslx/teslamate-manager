#!/bin/sh
# TeslaMate 脱敏诊断包预览与打包脚本（二期第二批）
# 用途：将脱敏后的系统状态、版本、容器健康、权限自检、依赖自检与日志摘要打包下载，
#       便于发给维护者或用户自己的 AI 助手协助排障。
# 安全约束：
# 1. 绝不打包 .env 原文、数据库文件、密钥、令牌明文、车辆坐标与 VIN
# 2. 所有文本文件写入前均经过 tm_sanitize_stream 统一脱敏，打包前再次做敏感关键字复核
# 3. 诊断包落盘在 /tmp/teslamate-onekey-diag（目录 700，文件 600），仅保留最近 5 份

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

ACTION="preview"
CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
DIAG_DIR="${TM_DIAG_DIR:-/tmp/teslamate-onekey-diag}"
VERIFY_SCRIPT="${VERIFY_SCRIPT:-/usr/share/teslamate-onekey/istoreos/verify-install.sh}"
LOG_LINES=120
JSON_OUTPUT=0
WORK_DIR=""

cleanup() {
    [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

emit_err() {
    msg="$1"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"error":"%s","checked_at":"%s"}\n' \
            "$(tm_json_escape "$msg")" "$(date '+%Y-%m-%d %H:%M:%S')"
    else
        printf '[ERROR] %s\n' "$msg" >&2
    fi
    exit 1
}

do_preview() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    cat <<EOF
{
  "ok": true,
  "action": "preview",
  "checked_at": "${checked_at}",
  "audience_note": "本诊断包已完成自动脱敏，适合发给维护者或粘贴给你自己的 AI 助手协助排障；发送前仍建议你快速核对一遍。",
  "included_items": [
    "system-info.txt：宿主机内核/发行版、磁盘空间、时间与 Docker 版本",
    "deps-check.json：宿主机依赖自检结果（docker/compose/python3/curl/openssl/tar/cron）",
    "containers-health.txt：TeslaMate/Grafana/Postgres/Mosquitto 容器状态、镜像版本与健康检查（不含环境变量密钥）",
    "verify-install.txt：LuCI 静态文件、脚本与目录权限自检结果（644/755/700/600）",
    "fakeip-check.json：容器内 Tesla 域名解析与 HTTPS 连通性只读探测结果",
    "logs/*.log：各容器最近 ${LOG_LINES} 行日志摘要（已逐行脱敏）",
    "README-DIAG.txt：脱敏规则说明与排障指引"
  ],
  "excluded_items": [
    "绝不包含 .env / grafana.env / onekey.env 原文",
    "绝不包含 ENCRYPTION_KEY、数据库密码、Grafana 令牌或 Tesla 令牌明文",
    "绝不包含 PostgreSQL 数据库文件或车辆历史行程/充电明细",
    "绝不包含用户真实公网 IP、家庭精确经纬度、邮箱或 17 位车辆 VIN"
  ],
  "redaction_rules": [
    "密钥与密码赋值（ENCRYPTION_KEY / DATABASE_PASS / GRAFANA_TOKEN / PASSWORD / PASSPHRASE 等）→ [REDACTED]",
    "令牌（glsa_* / qts-* / JWT eyJ* / Authorization Bearer & Basic）→ [REDACTED_*]",
    "URL 内嵌凭据（http(s)://user:pass@host）→ [REDACTED_AUTH]@",
    "17 位 Tesla VIN（5YJ / 7SA / LRW / XP7 / SFZ 开头）→ [REDACTED_VIN]",
    "电子邮箱地址 → [REDACTED_EMAIL]",
    "精确经纬度坐标（latitude / longitude / lat / lng）→ [REDACTED_COORD]",
    "公网 IPv4 地址 → [REDACTED_PUBLIC_IP]（保留 RFC1918 局域网段、127.x 与 Fake-IP 段 198.18.x/28.x 便于网络排障）"
  ]
}
EOF
}

cleanup_old_diags() {
    count=0
    for f in $(ls -1t "${DIAG_DIR}"/teslamate_diag_*.tar.gz 2>/dev/null || true); do
        count=$((count + 1))
        if [ "$count" -gt 5 ]; then
            rm -f "$f" "${f}.sha256" 2>/dev/null || true
        fi
    done
}

do_generate() {
    command -v tar >/dev/null 2>&1 || emit_err "缺少 tar 依赖，无法生成诊断包"

    umask 077
    mkdir -p "$DIAG_DIR"
    chmod 700 "$DIAG_DIR"
    cleanup_old_diags

    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tm-diag-work.XXXXXX")"
    chmod 700 "$WORK_DIR"
    ts="$(date '+%Y%m%d_%H%M%S')"
    root_name="teslamate_diag_${ts}"
    stage="${WORK_DIR}/${root_name}"
    mkdir -p "${stage}/logs"

    # 1. README 说明
    cat <<'EOF' > "${stage}/README-DIAG.txt"
TeslaMate 一键维护包 — 脱敏诊断包
================================================
用途：本诊断包已自动对令牌、密码、密钥、公网 IP、精确经纬度、邮箱与 17 位 VIN 打码，
      可直接发给维护者或粘贴给你自己的 AI 助手协助排障。
提醒：发送前仍建议你快速翻看一遍文本文件，确认无其他自定义敏感信息。
EOF

    # 2. 系统与版本信息（全量过 tm_sanitize_stream）
    {
        printf 'generated_at=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf 'uname=%s\n' "$(uname -a 2>/dev/null || echo 'unknown')"
        if [ -f /etc/openwrt_release ]; then
            printf '\n--- /etc/openwrt_release ---\n'
            cat /etc/openwrt_release 2>/dev/null || true
        fi
        printf '\n--- disk usage ---\n'
        df -h 2>/dev/null || true
        printf '\n--- docker version ---\n'
        if command -v docker >/dev/null 2>&1; then
            docker --version 2>/dev/null || true
            docker compose version 2>/dev/null || true
        else
            printf 'docker: not installed\n'
        fi
    } | tm_sanitize_stream > "${stage}/system-info.txt"

    # 3. 依赖自检
    tm_check_deps_json | tm_sanitize_stream > "${stage}/deps-check.json"

    # 4. 容器健康摘要（绝不使用 docker inspect 全量导出，防止泄露 Env 里的密钥！）
    {
        if command -v docker >/dev/null 2>&1; then
            printf '=== docker ps -a (name | image | status) ===\n'
            docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null || true
        else
            printf 'docker unavailable\n'
        fi
    } | tm_sanitize_stream > "${stage}/containers-health.txt"

    # 5. 权限自检结果
    {
        v_script="$VERIFY_SCRIPT"
        if [ ! -f "$v_script" ] && [ -f "${SCRIPT_DIR}/../istoreos/verify-install.sh" ]; then
            v_script="${SCRIPT_DIR}/../istoreos/verify-install.sh"
        fi
        if [ -f "$v_script" ]; then
            sh "$v_script" 2>&1 || true
        else
            printf 'verify-install.sh not found\n'
        fi
    } | tm_sanitize_stream > "${stage}/verify-install.txt"

    # 6. Fake-IP 只读探测（可选）
    if [ -f "${SCRIPT_DIR}/fakeip-check.sh" ]; then
        sh "${SCRIPT_DIR}/fakeip-check.sh" --config "$CONFIG_FILE" --json 2>&1 | tm_sanitize_stream > "${stage}/fakeip-check.json" || true
    fi

    # 7. 各容器最近日志摘要（全部严格过 tm_sanitize_stream）
    if command -v docker >/dev/null 2>&1; then
        for cname in $(docker ps -a --format '{{.Names}}' 2>/dev/null | grep -iE 'teslamate|grafana|postgres|database|mosquitto' || true); do
            safe_c="$(printf '%s' "$cname" | tr -cd 'A-Za-z0-9._-')"
            [ -n "$safe_c" ] || continue
            docker logs --tail "$LOG_LINES" "$cname" 2>&1 | tm_sanitize_stream > "${stage}/logs/${safe_c}.log" || true
        done
    fi

    # 8. 打包前脱敏二次复核（确认无明显明文凭据残留）
    leak_hits="$(grep -rnE '(glsa_[A-Za-z0-9_-]{12,}|qts-[A-Za-z0-9._-]{16,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,})' "$stage" 2>/dev/null || true)"
    if [ -n "$leak_hits" ]; then
        emit_err "安全拦截：脱敏复核检测到疑似残留令牌特征，已中止打包"
    fi

    out_name="${root_name}.tar.gz"
    out_path="${DIAG_DIR}/${out_name}"
    tar -czf "$out_path" -C "$WORK_DIR" "$root_name"
    chmod 600 "$out_path"

    fsize="$(wc -c < "$out_path" | tr -d ' ')"
    sha_val="未知"
    if command -v sha256sum >/dev/null 2>&1; then
        sha_val="$(sha256sum "$out_path" | awk '{print $1}')"
        printf '%s  %s\n' "$sha_val" "$out_name" > "${out_path}.sha256"
        chmod 600 "${out_path}.sha256"
    fi

    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"action":"generate","checked_at":"%s","file":"%s","size_bytes":%s,"sha256":"%s","redaction_verified":true,"audience_note":"本诊断包已完成脱敏与复核，可用于发给维护者或粘贴给你自己的 AI 助手协助排障。","message":"脱敏诊断包生成成功，请点击下载"}\n' \
            "$checked_at" "$(tm_json_escape "$out_name")" "$fsize" "$(tm_json_escape "$sha_val")"
    else
        printf '[OK] 脱敏诊断包已生成: %s (%s bytes)\n' "$out_path" "$fsize"
    fi
}

detect_pkg_format() {
    if command -v apk >/dev/null 2>&1; then
        printf 'apk (OpenWrt 25+/Alpine)'
    elif command -v opkg >/dev/null 2>&1; then
        printf 'opkg (OpenWrt/iStoreOS 24.10)'
    elif command -v dpkg >/dev/null 2>&1; then
        printf 'dpkg/apt'
    elif command -v rpm >/dev/null 2>&1; then
        printf 'rpm'
    else
        printf 'unknown'
    fi
}

do_summary() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    pkg_fmt="$(detect_pkg_format)"

    raw_summary="$(
        printf '=== TeslaMate 脱敏排障摘要 (Sanitized Diagnostic Summary) ===\n'
        printf '生成时间: %s\n' "$checked_at"

        printf '\n[1. 系统与包格式]\n'
        printf 'uname: %s\n' "$(uname -a 2>/dev/null || echo 'unknown')"
        printf 'pkg_format: %s\n' "$pkg_fmt"
        if [ -f /etc/openwrt_release ]; then
            sed -n 's/^DISTRIB_DESCRIPTION=/openwrt_release: /p; s/^DISTRIB_RELEASE=/openwrt_ver: /p; s/^DISTRIB_ARCH=/openwrt_arch: /p' /etc/openwrt_release 2>/dev/null || true
        fi
        if command -v docker >/dev/null 2>&1; then
            printf 'docker: %s\n' "$(docker --version 2>/dev/null || echo 'unknown')"
            printf 'compose: %s\n' "$(docker compose version 2>/dev/null || echo 'unknown')"
        else
            printf 'docker: not installed\n'
        fi
        printf 'disk_root: %s\n' "$(df -h / 2>/dev/null | tail -n 1 || echo 'unknown')"

        printf '\n[2. 依赖自检]\n'
        deps_json="$(tm_check_deps_json 2>/dev/null || printf '{"ok":false}')"
        printf '%s\n' "$deps_json"

        printf '\n[3. 容器状态]\n'
        if command -v docker >/dev/null 2>&1; then
            ps_out="$(docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}' 2>/dev/null | grep -iE 'teslamate|grafana|postgres|database|mosquitto' || true)"
            if [ -n "$ps_out" ]; then
                printf '%s\n' "$ps_out"
            else
                printf '(未检测到相关容器或 Docker 未响应)\n'
            fi
        else
            printf '(docker 不可用)\n'
        fi

        printf '\n[4. 敏感配置 600 权限巡检]\n'
        v_script="$VERIFY_SCRIPT"
        if [ ! -f "$v_script" ] && [ -f "${SCRIPT_DIR}/../istoreos/verify-install.sh" ]; then
            v_script="${SCRIPT_DIR}/../istoreos/verify-install.sh"
        fi
        if [ -f "$v_script" ]; then
            sh "$v_script" --perm-audit-json 2>/dev/null || printf '{"ok":false}\n'
        else
            printf '(verify-install.sh 未找到)\n'
        fi

        printf '\n[5. 最近报错摘录 (最多 30 行)]\n'
        if command -v docker >/dev/null 2>&1; then
            err_hits=""
            for cname in $(docker ps -a --format '{{.Names}}' 2>/dev/null | grep -iE 'teslamate|grafana|postgres|database|mosquitto' || true); do
                c_errs="$(docker logs --tail 80 "$cname" 2>&1 | grep -iE 'error|fatal|panic|fail|exception|timeout|refused|denied|oom|crash' | tail -n 8 || true)"
                if [ -n "$c_errs" ]; then
                    err_hits="${err_hits}--- ${cname} ---
${c_errs}
"
                fi
            done
            if [ -n "$err_hits" ]; then
                printf '%s' "$err_hits" | head -n 30
            else
                printf '(最近容器日志未发现明显报错关键字)\n'
            fi
        else
            printf '(docker 不可用，跳过日志摘录)\n'
        fi

        printf '\n--- 已通过 common/lib.sh 自动脱敏（不含 .env/密钥/令牌/公网IP/VIN/坐标/邮箱） ---\n'
    )"

    sanitized="$(printf '%s\n' "$raw_summary" | tm_sanitize_stream)"

    # 二次脱敏复核：拦截任何残留令牌/密钥特征
    leak_hits="$(printf '%s\n' "$sanitized" | grep -E '(glsa_[A-Za-z0-9_-]{12,}|qts-[A-Za-z0-9._-]{16,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}|(AKIA|ASIA)[0-9A-Z]{16}|SEC[0-9a-fA-F]{24,}|api\.telegram\.org/bot[0-9]{6,15}:[A-Za-z0-9_-]{20,})' 2>/dev/null || true)"
    if [ -n "$leak_hits" ]; then
        emit_err "安全拦截：脱敏摘要复核检测到疑似残留凭据特征，已中止输出"
    fi

    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"action":"summary","checked_at":"%s","pkg_format":"%s","redaction_verified":true,"summary_text":"%s"}\n' \
            "$checked_at" "$(tm_json_escape "$pkg_fmt")" "$(tm_json_escape "$sanitized")"
    else
        printf '%s\n' "$sanitized"
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
        --preview) ACTION="preview"; shift ;;
        --generate) ACTION="generate"; shift ;;
        --summary-text) ACTION="summary"; JSON_OUTPUT=0; shift ;;
        --summary-json) ACTION="summary"; JSON_OUTPUT=1; shift ;;
        --config) [ $# -ge 2 ] || emit_err "缺少 --config 参数"; CONFIG_FILE="$2"; shift 2 ;;
        --diag-dir) [ $# -ge 2 ] || emit_err "缺少 --diag-dir 参数"; DIAG_DIR="$2"; shift 2 ;;
        --lines) [ $# -ge 2 ] || emit_err "缺少 --lines 参数"; LOG_LINES="$2"; shift 2 ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help)
            printf '用法: diag-bundle.sh [--preview|--generate|--summary-text|--summary-json] [--diag-dir <目录>] [--lines <行数>] [--json]\n'
            exit 0
            ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

case "$ACTION" in
    preview) do_preview ;;
    generate) do_generate ;;
    summary) do_summary ;;
    *) emit_err "不支持的操作: $ACTION" ;;
esac
