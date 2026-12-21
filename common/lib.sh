#!/bin/sh
# TeslaMate 一键维护工具通用地基库
# 提供：JSON 转义、精细日志脱敏、防路径穿越、互斥锁、安全环境读取、依赖自检
# 注意：本文件供其他脚本 source（.）使用，也支持直接执行 --check-deps --json 做依赖自检

# 不在库顶层强设 set -eu，由调用方决定；直接运行时再设

tm_json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g; s/\r//g' | awk '
        BEGIN { ORS="" }
        { if (NR > 1) print "\\n"; print $0 }
    '
}

# 精细日志脱敏：掩码密码、令牌、密钥、JWT、Grafana/Tesla Token、企业微信/钉钉/Telegram/Bark/S3/Webhook/rclone 凭据、VIN、邮箱、精确经纬度、URL凭据、公网 IP
# 保留 RFC1918 局域网地址(10/172.16-31/192.168)、127.x、0.0.0.0 与 Fake-IP(198.18-19.x/28.x) 以便排障
tm_sanitize_stream() {
    sed -E \
        -e 's|(api\.telegram\.org/bot)[0-9]{6,15}:[A-Za-z0-9_-]{20,}|\1[REDACTED_TG_BOT_TOKEN]|gi' \
        -e 's/(^|[^A-Za-z0-9_])([0-9]{8,12}:[A-Za-z0-9_-]{25,})/\1[REDACTED_TG_BOT_TOKEN]/g' \
        -e 's|(https?://api\.day\.app/)[^/[:space:]"'"'"'?#]+|\1[REDACTED_BARK_KEY]|gi' \
        -e 's/([?&](key|access_token|secret|sign|token)=)[^&[:space:]"'"'"']+/\1[REDACTED]/gi' \
        -e 's/(^|[^A-Za-z0-9_])(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9_]|$)/\1[REDACTED_S3_ACCESS_KEY]\3/g' \
        -e 's/(^|[^A-Za-z0-9_])SEC[0-9a-fA-F]{24,}([^A-Za-z0-9_]|$)/\1[REDACTED_DINGTALK_SECRET]\2/g' \
        -e 's/((^|[^A-Za-z0-9_])[A-Za-z0-9_]*(password|passwd|passphrase|token|secret|api_key|access_key|access_key_id|secret_key|secret_access_key|encryption_key|database_pass|webhook_url|webhook_key|bark_key|bark_url|bot_token|account_key|sas_url|rclone_pass)[[:space:]]*=[[:space:]]*")[^"]*"/\1[REDACTED]"/gi' \
        -e 's/((^|[^A-Za-z0-9_])[A-Za-z0-9_]*(password|passwd|passphrase|token|secret|api_key|access_key|access_key_id|secret_key|secret_access_key|encryption_key|database_pass|webhook_url|webhook_key|bark_key|bark_url|bot_token|account_key|sas_url|rclone_pass)[[:space:]]*=[[:space:]]*'"'"')[^'"'"']*'"'"'/\1[REDACTED]'"'"'/gi' \
        -e 's/((^|[^A-Za-z0-9_])[A-Za-z0-9_]*(password|passwd|passphrase|token|secret|api_key|access_key|access_key_id|secret_key|secret_access_key|encryption_key|database_pass|webhook_url|webhook_key|bark_key|bark_url|bot_token|account_key|sas_url|rclone_pass)[[:space:]]*=[[:space:]]*)[^[:space:]"'"'"',;&]+/\1[REDACTED]/gi' \
        -e 's/(^[[:space:]]*pass[[:space:]]*=[[:space:]]*")[^"]*"/\1[REDACTED]"/gi' \
        -e 's/(^[[:space:]]*pass[[:space:]]*=[[:space:]]*'"'"')[^'"'"']*'"'"'/\1[REDACTED]'"'"'/gi' \
        -e 's/(^[[:space:]]*pass[[:space:]]*=[[:space:]]*)[^[:space:]"'"'"',;&]+/\1[REDACTED]/gi' \
        -e 's/("[A-Za-z0-9_]*(password|passwd|passphrase|oldPassword|newPassword|token|secret|api_key|access_key|access_key_id|secret_key|secret_access_key|encryption_key|webhook_url|webhook_key|bark_key|bark_url|bot_token|account_key|sas_url)"[[:space:]]*:[[:space:]]*")[^"]*"/\1[REDACTED]"/gi' \
        -e 's#((https?|ftps?|sftp|s3|postgres(ql)?|redis|mqtts?|amqps?)://)[^/@[:space:]:]+:[^/@[:space:]]+@#\1[REDACTED_AUTH]@#gi' \
        -e 's/(Authorization:[[:space:]]*(Bearer|Basic)[[:space:]]+)[A-Za-z0-9._+/=-]+/\1[REDACTED]/gi' \
        -e 's/((X-Api-Key|X-Auth-Token|X-Access-Token|X-Webhook-Secret|X-Dingtalk-Secret)[[:space:]]*:[[:space:]]*)[^[:space:]"'"'"']+/\1[REDACTED]/gi' \
        -e 's/(Bearer[[:space:]]+)[A-Za-z0-9._+/=-]{8,}/\1[REDACTED]/g' \
        -e 's/glsa_[A-Za-z0-9_-]{12,}/[REDACTED_GRAFANA_TOKEN]/g' \
        -e 's/qts-[A-Za-z0-9._-]{16,}/[REDACTED_TESLA_TOKEN]/g' \
        -e 's/eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/[REDACTED_JWT]/g' \
        -e 's/(^|[^A-Za-z0-9_])(5YJ|7SA|LRW|XP7|SFZ)[A-HJ-NPR-Z0-9]{14}([^A-Za-z0-9_]|$)/\1[REDACTED_VIN]\3/g' \
        -e 's/(^|[^A-Za-z0-9_])(5YJ|7SA|LRW|XP7|SFZ)[A-HJ-NPR-Z0-9]{14}([^A-Za-z0-9_]|$)/\1[REDACTED_VIN]\3/g' \
        -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/[REDACTED_EMAIL]/g' \
        -e 's/((latitude|longitude|lat|lng)["'"'"'=:[:space:]]+)-?[0-9]{1,3}\.[0-9]{3,}/\1[REDACTED_COORD]/gi' \
    | awk '
        function is_safe_ip(ip,   a, n) {
            n = split(ip, a, ".")
            if (n != 4) return 1
            for (i = 1; i <= 4; i++) {
                if (a[i] + 0 > 255) return 1
            }
            o1 = a[1] + 0; o2 = a[2] + 0
            if (o1 == 0 || o1 == 10 || o1 == 127 || o1 == 28) return 1
            if (o1 == 192 && o2 == 168) return 1
            if (o1 == 172 && o2 >= 16 && o2 <= 31) return 1
            if (o1 == 198 && (o2 == 18 || o2 == 19)) return 1
            if (o1 == 169 && o2 == 254) return 1
            return 0
        }
        {
            line = $0
            out = ""
            while (match(line, /[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/)) {
                cand = substr(line, RSTART, RLENGTH)
                pre = substr(line, 1, RSTART - 1)
                post = substr(line, RSTART + RLENGTH)
                # 避免误伤版本号（如 v4.5.0.1 或前/后紧跟数字/点）
                prev_ch = (RSTART > 1) ? substr(line, RSTART - 1, 1) : ""
                next_ch = (length(post) > 0) ? substr(post, 1, 1) : ""
                if (prev_ch ~ /[0-9.vV]/ || next_ch ~ /[0-9.]/) {
                    out = out pre cand
                } else if (is_safe_ip(cand)) {
                    out = out pre cand
                } else {
                    out = out pre "[REDACTED_PUBLIC_IP]"
                }
                line = post
            }
            print out line
        }
    '
}

tm_sanitize_text() {
    printf '%s' "$1" | tm_sanitize_stream
}

tm_validate_positive_int() {
    case "${1:-}" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

# 防路径穿越：校验纯文件名（不含 / \ .. 空白）
tm_validate_safe_filename() {
    fname="${1:-}"
    [ -n "$fname" ] || return 1
    case "$fname" in
        */*|*\\*|*..*|*[[:space:]]*) return 1 ;;
    esac
    printf '%s' "$fname" | grep -Eq '^[A-Za-z0-9._-]+$'
}

# 校验目录不在 Web 根目录下
tm_assert_not_web_dir() {
    dir="${1:-}"
    case "$dir" in
        /www|/www/*|*/www|*/www/*) return 1 ;;
    esac
    if [ -d "$dir" ]; then
        real_d="$(cd "$dir" 2>/dev/null && pwd -P || printf '%s' "$dir")"
        case "$real_d" in
            /www|/www/*) return 1 ;;
        esac
    fi
    return 0
}

# 校验文件权限严格为 600 或 400
tm_check_secret_perm() {
    file="$1"
    [ -f "$file" ] || return 0
    perm="$(stat -c '%a' "$file" 2>/dev/null || ls -l "$file" 2>/dev/null | awk '{print $1}')"
    case "$perm" in
        600|400|-rw-------|-r--------) return 0 ;;
        *) return 1 ;;
    esac
}

# 跨手动与定时任务互斥锁（mkdir 原子锁 + PID 死锁清理，兼容无 flock 的精简 BusyBox 环境）
TM_LOCK_DIR_HELD=""

tm_acquire_lock() {
    lock_name="${1:-backup}"
    lock_base="${TM_LOCK_BASE:-/tmp/teslamate-onekey-locks}"
    mkdir -p "$lock_base" 2>/dev/null || true
    chmod 700 "$lock_base" 2>/dev/null || true
    lock_dir="${lock_base}/${lock_name}.lock.d"

    if mkdir "$lock_dir" 2>/dev/null; then
        printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
        date '+%Y-%m-%d %H:%M:%S' > "${lock_dir}/created_at" 2>/dev/null || true
        TM_LOCK_DIR_HELD="$lock_dir"
        return 0
    fi

    # 检查持锁进程是否已退出（清理陈旧死锁）
    if [ -f "${lock_dir}/pid" ]; then
        old_pid="$(cat "${lock_dir}/pid" 2>/dev/null || true)"
        if tm_validate_positive_int "$old_pid" && ! kill -0 "$old_pid" 2>/dev/null; then
            rm -rf "$lock_dir" 2>/dev/null || true
            if mkdir "$lock_dir" 2>/dev/null; then
                printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
                date '+%Y-%m-%d %H:%M:%S' > "${lock_dir}/created_at" 2>/dev/null || true
                TM_LOCK_DIR_HELD="$lock_dir"
                return 0
            fi
        fi
    fi
    return 1
}

tm_release_lock() {
    if [ -n "${TM_LOCK_DIR_HELD:-}" ] && [ -d "$TM_LOCK_DIR_HELD" ]; then
        rm -rf "$TM_LOCK_DIR_HELD" 2>/dev/null || true
    fi
    TM_LOCK_DIR_HELD=""
}

tm_is_locked() {
    lock_name="${1:-backup}"
    lock_base="${TM_LOCK_BASE:-/tmp/teslamate-onekey-locks}"
    lock_dir="${lock_base}/${lock_name}.lock.d"
    [ -d "$lock_dir" ] || return 1
    if [ -f "${lock_dir}/pid" ]; then
        old_pid="$(cat "${lock_dir}/pid" 2>/dev/null || true)"
        if tm_validate_positive_int "$old_pid" && kill -0 "$old_pid" 2>/dev/null; then
            return 0
        fi
        return 1
    fi
    return 0
}

# 查找可用 python3 / python
tm_find_python() {
    for cand in python3 python; do
        if command -v "$cand" >/dev/null 2>&1 && "$cand" --version >/dev/null 2>&1; then
            printf '%s' "$cand"
            return 0
        fi
    done
    return 1
}

# 依赖自检：诚实报告宿主机工具是否可用及受影响功能
tm_check_deps_json() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    has_docker="false"; command -v docker >/dev/null 2>&1 && has_docker="true"
    has_compose="false"
    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        has_compose="true"
    elif command -v docker-compose >/dev/null 2>&1; then
        has_compose="true"
    fi
    has_python="false"; tm_find_python >/dev/null 2>&1 && has_python="true"
    has_curl="false"; command -v curl >/dev/null 2>&1 && has_curl="true"
    has_wget="false"; command -v wget >/dev/null 2>&1 && has_wget="true"
    has_openssl="false"; command -v openssl >/dev/null 2>&1 && has_openssl="true"
    has_sha256="false"; command -v sha256sum >/dev/null 2>&1 && has_sha256="true"
    has_tar="false"; command -v tar >/dev/null 2>&1 && has_tar="true"
    has_cron="false"
    if [ -x /etc/init.d/cron ] || command -v crontab >/dev/null 2>&1 || [ -d /etc/crontabs ]; then
        has_cron="true"
    fi

    missing=""
    add_missing() {
        item="$1"
        if [ -z "$missing" ]; then
            missing="$item"
        else
            missing="${missing}, ${item}"
        fi
    }
    [ "$has_docker" = "true" ] || add_missing "docker（无法查看容器状态、备份、升级或读取日志）"
    [ "$has_python" = "true" ] || add_missing "python3（无法执行仪表盘汉化、Grafana API 改密与中文仪表盘包导入）"
    if [ "$has_curl" != "true" ] && [ "$has_wget" != "true" ]; then
        add_missing "curl/wget（无法检查官方更新与健康检查）"
    fi
    [ "$has_openssl" = "true" ] || add_missing "openssl（无法生成高强度随机密钥或加密迁移包）"
    [ "$has_tar" = "true" ] || add_missing "tar（无法打包加密迁移包或诊断包）"
    [ "$has_compose" = "true" ] || add_missing "docker compose（无法执行一键升级、改端口与镜像回滚）"
    [ "$has_cron" = "true" ] || add_missing "cron（无法落地定时自动备份）"

    all_ok="true"
    [ -z "$missing" ] || all_ok="false"

    printf '{"ok":true,"all_ready":%s,"checked_at":"%s","deps":{"docker":%s,"docker_compose":%s,"python3":%s,"curl":%s,"wget":%s,"openssl":%s,"sha256sum":%s,"tar":%s,"cron":%s},"missing_summary":"%s"}\n' \
        "$all_ok" \
        "$checked_at" \
        "$has_docker" \
        "$has_compose" \
        "$has_python" \
        "$has_curl" \
        "$has_wget" \
        "$has_openssl" \
        "$has_sha256" \
        "$has_tar" \
        "$has_cron" \
        "$(tm_json_escape "${missing:-无缺失，核心依赖完整}")"
}

# 支持直接运行自检：sh lib.sh --check-deps --json
case "${1:-}" in
    --check-deps)
        set -eu
        tm_check_deps_json
        ;;
esac
