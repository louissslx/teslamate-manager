#!/bin/sh
# TeslaMate 一键维护工具通用地基库
# 提供：JSON 转义、精细日志脱敏、防路径穿越、互斥锁、安全环境读取、依赖自检
# 注意：本文件供其他脚本 source（.）使用，也支持直接执行 --check-deps --json 做依赖自检

# 不在库顶层强设 set -eu，由调用方决定；直接运行时再设

# 工具版本号单一来源：tm-cli / self-update / LuCI status 均取此值，禁止各处写死。
# 改版时同步核对：istoreos/luci-app-teslamate/Makefile 的 PKG_VERSION、
# scripts/build-cli-tarball.sh 的兜底版本（该脚本打包前三处对账，不一致报错）。
TM_TOOL_VERSION="0.1.2"
# 页面构建号：每次发版/改前端必须递增。install/postinst 据此生成带构建号的 view 文件名
# 与 menu 路径，浏览器从未缓存过新 URL，更新后不用强制刷新即是新版。
# 铁律：只许 [A-Za-z0-9_-]，绝不能带点——LuCI instantiateView 把 view 路径的 / 换成 .，
# L.require 再把 . 换回 / 拼 URL，带点构建号会被拆成子目录路径导致 404 白屏
# （overview-0.1.2-x -> 请求 overview-0/1/2-x.js）。版本号写成 0-1-2 形式。
TM_PAGE_BUILD="0-1-2-20261225-gemini1"

# JSON 字符串转义：引号/反斜杠/Tab/CR/LF/退格/换页/其余控制字符全部转义，
# 保证含控制字符的日志与报错拼出的仍是合法 JSON（awk 逐字节处理，UTF-8 原样保留）
tm_json_escape() {
    printf '%s' "$1" | awk '
        BEGIN {
            ORS = ""
            for (i = 0; i < 32; i++) ctrl[sprintf("%c", i)] = i
        }
        {
            if (NR > 1) print "\\n"
            for (j = 1; j <= length($0); j++) {
                c = substr($0, j, 1)
                if (c == "\\") print "\\\\"
                else if (c == "\"") print "\\\""
                else if (c == "\t") print "\\t"
                else if (c == "\r") print "\\r"
                else if (c == "\010") print "\\b"
                else if (c == "\014") print "\\f"
                else if (c in ctrl) printf "\\u%04x", ctrl[c]
                else print c
            }
        }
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

# 校验 Docker 镜像标签合法性（整串 case 匹配，换行/控制字符/空格/斜杠一律拒绝，防注入 .env/compose）
tm_validate_image_tag() {
    _tm_v="${1:-}"
    case "$_tm_v" in
        ''|*[!A-Za-z0-9_.-]*) return 1 ;;
        [!A-Za-z0-9_]*) return 1 ;;
    esac
    [ "${#_tm_v}" -le 128 ] || return 1
    return 0
}

# 校验目标版本号（X.Y.Z，可带 -后缀 或 .后缀；整串解析，不用 grep 逐行匹配，防换行注入）
tm_validate_version() {
    _tm_v="${1:-}"
    case "$_tm_v" in
        ''|*[!A-Za-z0-9.-]*) return 1 ;;
    esac
    [ "${#_tm_v}" -le 32 ] || return 1
    _tm_rest="$_tm_v"
    _tm_maj="${_tm_rest%%.*}"
    [ "$_tm_maj" != "$_tm_rest" ] || return 1
    _tm_rest="${_tm_rest#*.}"
    _tm_min="${_tm_rest%%.*}"
    [ "$_tm_min" != "$_tm_rest" ] || return 1
    _tm_rest="${_tm_rest#*.}"
    _tm_pat="${_tm_rest%%[-.]*}"
    case "$_tm_maj" in ''|*[!0-9]*) return 1 ;; esac
    case "$_tm_min" in ''|*[!0-9]*) return 1 ;; esac
    case "$_tm_pat" in ''|*[!0-9]*) return 1 ;; esac
    _tm_suf="${_tm_rest#"$_tm_pat"}"
    if [ -n "$_tm_suf" ]; then
        case "$_tm_suf" in
            [-.][A-Za-z0-9]*) : ;;
            *) return 1 ;;
        esac
        case "${_tm_suf#?}" in
            ''|*[!A-Za-z0-9]*) return 1 ;;
        esac
    fi
    return 0
}

# 运行命令并脱敏输出，同时如实返回命令退出码（BusyBox ash 无 pipefail，禁止 cmd | sanitize 吞失败）
# 输出先落临时文件，查退出码后再脱敏打到 stderr；stdin 透传给命令（如 pg_restore < 备份）
tm_run_sanitized() {
    _tm_run_tmp="$(mktemp "${TMPDIR:-/tmp}/tm_run.XXXXXX" 2>/dev/null)" || _tm_run_tmp=""
    if [ -z "$_tm_run_tmp" ]; then
        _tm_run_tmp="${TMPDIR:-/tmp}/tm_run.$$"
        : > "$_tm_run_tmp" || return 1
        chmod 600 "$_tm_run_tmp" 2>/dev/null || true
    fi
    _tm_run_rc=0
    "$@" > "$_tm_run_tmp" 2>&1 || _tm_run_rc=$?
    tm_sanitize_stream < "$_tm_run_tmp" >&2 || true
    rm -f "$_tm_run_tmp"
    return "$_tm_run_rc"
}

# 等待一个或多个 HTTP 健康端点就绪（共享总超时上限，文案与实际一致）
# 用法: tm_wait_http_health <超时秒> <url> [url...]；返回 0 就绪 / 1 超时 / 2 缺 curl 与 wget 无法验证
tm_wait_http_health() {
    _tm_h_timeout="${1:-90}"
    shift
    tm_validate_positive_int "$_tm_h_timeout" && [ "$_tm_h_timeout" -ge 1 ] || return 1
    [ $# -ge 1 ] || return 1
    _tm_h_client=""
    if command -v curl >/dev/null 2>&1; then
        _tm_h_client="curl"
    elif command -v wget >/dev/null 2>&1; then
        _tm_h_client="wget"
    else
        return 2
    fi
    _tm_h_deadline=$(( $(date +%s) + _tm_h_timeout ))
    _tm_h_pending=""
    for _tm_h_url in "$@"; do
        _tm_h_pending="${_tm_h_pending} ${_tm_h_url}"
    done
    while [ -n "${_tm_h_pending# }" ]; do
        _tm_h_still=""
        # shellcheck disable=SC2086
        for _tm_h_url in $_tm_h_pending; do
            _tm_h_remain=$(( _tm_h_deadline - $(date +%s) ))
            [ "$_tm_h_remain" -gt 0 ] || return 1
            _tm_h_t=3
            [ "$_tm_h_remain" -lt 3 ] && _tm_h_t="$_tm_h_remain"
            if [ "$_tm_h_client" = "curl" ]; then
                curl -fsS --max-time "$_tm_h_t" "$_tm_h_url" >/dev/null 2>&1 && continue
            else
                wget -qO- -T "$_tm_h_t" "$_tm_h_url" >/dev/null 2>&1 && continue
            fi
            _tm_h_still="${_tm_h_still} ${_tm_h_url}"
        done
        _tm_h_pending="$_tm_h_still"
        [ -n "${_tm_h_pending# }" ] || return 0
        _tm_h_remain=$(( _tm_h_deadline - $(date +%s) ))
        [ "$_tm_h_remain" -gt 0 ] || return 1
        if [ "$_tm_h_remain" -lt 3 ]; then
            sleep "$_tm_h_remain"
        else
            sleep 3
        fi
    done
    return 0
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


# --- compose 镜像版本读写（升级/回滚共用，修写死标签假成功）---
# 只认三种可安全改版的写法，其余安全拒绝并明示（不改任何文件）：
#   1) 标签段变量：repo:${VAR} / repo:${VAR:-默认} / ${REPO:-repo}:${TAG:-默认}（改 .env 变量）
#   2) 写死标签且仓库无变量：repo:4.5.0 / localhost:5000/repo:4.5.0（改 compose 标签）
#   3) 无标签且无变量：repo / localhost:5000/repo（追加 :版本，端口冒号不当标签冒号）
# 拒绝：整镜像变量 ${IMG}、仓库变量+写死标签 ${REGISTRY}/repo:4.5.0、digest repo@sha256:...、
#       标签段变量与文字混合 repo:${VAR}-alpine、${VAR:+x} 等无法用变量值控制标签的写法。
# CRLF compose 可识别：解析时剥 CR，改写时逐行保留原 CR。

# 解析符号链接到真实文件（mv 原子替换时不把符号链接本身换成普通文件）
tm__resolve_symlink() {
    _tm_rs_path="$1"
    _tm_rs_n=0
    while [ -L "$_tm_rs_path" ] && [ "$_tm_rs_n" -lt 10 ]; do
        _tm_rs_target="$(readlink "$_tm_rs_path" 2>/dev/null)" || break
        [ -n "$_tm_rs_target" ] || break
        case "$_tm_rs_target" in
            /*) _tm_rs_path="$_tm_rs_target" ;;
            *) _tm_rs_path="$(dirname -- "$_tm_rs_path")/${_tm_rs_target}" ;;
        esac
        _tm_rs_n=$(( _tm_rs_n + 1 ))
    done
    printf '%s' "$_tm_rs_path"
}

# 取文件权限八进制（取不到返回空）
tm__file_perm() {
    stat -c '%a' "$1" 2>/dev/null || printf ''
}

# 镜像写法解析（awk 扫描，${} 内的冒号/斜杠不算分隔符）
# 输出一行 tab 分隔：kind repo tag var default reason op
# kind: tag_var|literal|no_tag|refuse；reason 仅 refuse 时有值
tm__parse_image() {
    printf '%s' "$1" | awk '
        { img = $0 }
        END {
            n = length(img)
            kind = "refuse"; repo = ""; tag = ""; var = ""; def = ""; reason = "bad_form"; op = ""
            if (n == 0) { print kind "\t" repo "\t" tag "\t" var "\t" def "\t" reason "\t" op; exit }
            depth = 0; last_slash = 0; has_dollar = 0; digest_at = 0; bad = 0
            i = 1
            while (i <= n) {
                c = substr(img, i, 1); c2 = substr(img, i, 2)
                if (depth == 0 && c == "$") {
                    has_dollar = 1
                    if (c2 == "${") { depth = 1; i += 2; continue }
                    i++; continue
                }
                if (depth > 0) {
                    if (c2 == "${") { depth++; i += 2; continue }
                    if (c == "}") depth--
                    i++; continue
                }
                if (c == "/") last_slash = i
                else if (c == "@" && !digest_at) digest_at = i
                else if (c == " " || c == "\t") bad = 1
                i++
            }
            if (depth != 0) bad = 1
            # 标签冒号：最后一个深度0斜杠之后的首个深度0冒号（端口冒号在斜杠前，不算）
            depth = 0; tag_colon = 0; extra_colon = 0
            i = 1
            while (i <= n) {
                c = substr(img, i, 1); c2 = substr(img, i, 2)
                if (depth == 0 && c2 == "${") { depth = 1; i += 2; continue }
                if (depth > 0) {
                    if (c2 == "${") { depth++; i += 2; continue }
                    if (c == "}") depth--
                    i++; continue
                }
                if (c == ":" && i > last_slash) {
                    if (!tag_colon) tag_colon = i; else extra_colon = 1
                }
                i++
            }
            if (bad || extra_colon) {
                print kind "\t" repo "\t" tag "\t" var "\t" def "\t" reason "\t" op; exit
            }
            if (digest_at) {
                reason = "digest"; repo = substr(img, 1, digest_at - 1)
                print kind "\t" repo "\t" tag "\t" var "\t" def "\t" reason "\t" op; exit
            }
            if (!tag_colon) {
                if (has_dollar) {
                    reason = "whole_var"
                } else {
                    kind = "no_tag"; repo = img; reason = ""
                }
                print kind "\t" repo "\t" tag "\t" var "\t" def "\t" reason "\t" op; exit
            }
            repo = substr(img, 1, tag_colon - 1)
            tag = substr(img, tag_colon + 1)
            if (repo == "" || tag == "") {
                reason = "bad_form"
                print kind "\t" repo "\t" tag "\t" var "\t" def "\t" reason "\t" op; exit
            }
            # 标签段是否为恰好一个变量表达式
            is_var = 0
            if (substr(tag, 1, 2) == "${" && substr(tag, length(tag), 1) == "}") {
                d = 0; closes_at_end = 0
                j = 1
                while (j <= length(tag)) {
                    tc = substr(tag, j, 1); tc2 = substr(tag, j, 2)
                    if (tc2 == "${") { d++; j += 2; continue }
                    if (tc == "}") {
                        d--
                        if (d == 0) { closes_at_end = (j == length(tag)); break }
                    }
                    j++
                }
                if (closes_at_end) {
                    inner = substr(tag, 3, length(tag) - 3)
                    if (match(inner, /^[A-Za-z_][A-Za-z0-9_]*/)) {
                        var = substr(inner, 1, RLENGTH)
                        rest = substr(inner, RLENGTH + 1)
                        if (rest == "") { is_var = 1; op = "" }
                        else if (substr(rest, 1, 2) == ":-" || substr(rest, 1, 2) == ":=") {
                            is_var = 1; op = substr(rest, 1, 2); def = substr(rest, 3)
                        } else if (substr(rest, 1, 1) == "-" || substr(rest, 1, 1) == "=") {
                            is_var = 1; op = substr(rest, 1, 1); def = substr(rest, 2)
                        } else if (substr(rest, 1, 2) == ":?" || substr(rest, 1, 1) == "?") {
                            is_var = 1; op = "?"
                        } else if (substr(rest, 1, 2) == ":+" || substr(rest, 1, 1) == "+") {
                            reason = "alt_op"
                        }
                    }
                }
            } else if (tag ~ /^\$[A-Za-z_][A-Za-z0-9_]*$/) {
                is_var = 1; var = substr(tag, 2); op = ""
            }
            if (is_var) {
                kind = "tag_var"; reason = ""
            } else if (reason == "alt_op") {
                # 保持 refuse/alt_op
            } else if (index(tag, "$")) {
                reason = "mixed_tag"
            } else if (index(repo, "$")) {
                reason = "repo_var_literal"
            } else {
                kind = "literal"; reason = ""
            }
            print kind "\t" repo "\t" tag "\t" var "\t" def "\t" reason "\t" op
        }
    '
}

# 解析并填入全局 TM_PI_*；支持写法返回 0，拒绝返回 1
tm__parse_image_into() {
    _tm_pi_line="$(tm__parse_image "$1")"
    _tm_pi_tab="$(printf '\t')"
    TM_PI_KIND="${_tm_pi_line%%"$_tm_pi_tab"*}"
    _tm_pi_r="${_tm_pi_line#*"$_tm_pi_tab"}"
    TM_PI_REPO="${_tm_pi_r%%"$_tm_pi_tab"*}"
    _tm_pi_r="${_tm_pi_r#*"$_tm_pi_tab"}"
    TM_PI_TAG="${_tm_pi_r%%"$_tm_pi_tab"*}"
    _tm_pi_r="${_tm_pi_r#*"$_tm_pi_tab"}"
    TM_PI_VAR="${_tm_pi_r%%"$_tm_pi_tab"*}"
    _tm_pi_r="${_tm_pi_r#*"$_tm_pi_tab"}"
    TM_PI_DEF="${_tm_pi_r%%"$_tm_pi_tab"*}"
    _tm_pi_r="${_tm_pi_r#*"$_tm_pi_tab"}"
    TM_PI_REASON="${_tm_pi_r%%"$_tm_pi_tab"*}"
    TM_PI_OP="${_tm_pi_r#*"$_tm_pi_tab"}"
    [ "$TM_PI_KIND" != "refuse" ]
}

# 拒绝原因人话（打到 stderr 明示，调用方另行报错）
tm__image_refuse_msg() {
    _tm_rm_svc="$1"; _tm_rm_img="$2"; _tm_rm_reason="$3"
    case "$_tm_rm_reason" in
        digest) _tm_rm_why="镜像用 digest 固定（@sha256:...），无法按版本号改版" ;;
        whole_var) _tm_rm_why="镜像是整镜像变量或仓库变量且没有标签段变量，改版本号无处落点" ;;
        repo_var_literal) _tm_rm_why="仓库部分含变量且标签写死，为防误改仓库变量已拒绝" ;;
        mixed_tag) _tm_rm_why="标签段是变量与文字混合（如 \${VAR}-alpine），无法准确改版" ;;
        alt_op) _tm_rm_why="标签段用了 \${VAR:+...} 类写法，标签不由变量值决定，无法改版" ;;
        *) _tm_rm_why="镜像写法无法解析" ;;
    esac
    # shellcheck disable=SC2016
    printf '[ERROR] 服务 %s 的镜像写法不受支持：%s（image: %s）。请改成 仓库:标签 或 仓库:${标签变量:-默认} 写法后重试，未改动任何文件。\n' \
        "$_tm_rm_svc" "$_tm_rm_why" "$_tm_rm_img" >&2
}

# 打印某 service 的 image 值（找不到返回空；兼容 CRLF 与行尾注释）
tm_compose_image_value() {
    [ -f "$1" ] || return 0
    awk -v svc="$2" '
        {
            line = $0; sub(/\r$/, "", line)
            if (match(line, /^[ ]*[A-Za-z0-9_-]+:[ ]*(#.*)?$/)) {
                name = line; sub(/:.*$/, "", name); sub(/^[ ]*/, "", name)
                ind = match(line, /[^ ]/) - 1
                if (name == svc) { in_svc = 1; svc_indent = ind; next }
                if (in_svc && ind <= svc_indent) in_svc = 0
            }
            if (in_svc && match(line, /^[ ]*image:[ ]*/)) {
                v = line; sub(/^[ ]*image:[ ]*/, "", v)
                sub(/[ ]+#.*$/, "", v); sub(/[ ]+$/, "", v)
                gsub(/["\x27]/, "", v); print v; exit
            }
        }
    ' "$1" 2>/dev/null
}

# 只读检查某 service 镜像写法是否可安全改版（不支持时 stderr 明示并返回 1）
tm_compose_check_image_form() {
    _tm_cf_img="$(tm_compose_image_value "$1" "$2")"
    if [ -z "$_tm_cf_img" ]; then
        printf '[ERROR] compose 里找不到服务 %s 的 image 行，未改动任何文件。\n' "$2" >&2
        return 1
    fi
    if ! tm__parse_image_into "$_tm_cf_img"; then
        tm__image_refuse_msg "$2" "$_tm_cf_img" "$TM_PI_REASON"
        return 1
    fi
    return 0
}

# 具体镜像（docker inspect 结果）的仓库名；digest 形式取 @ 前仓库，未知/镜像 ID 返回空
tm_image_repo() {
    case "${1:-}" in ''|'未知') printf ''; return 0 ;; esac
    tm__parse_image_into "$1" || true
    case "$TM_PI_KIND" in
        literal|no_tag)
            if [ "$TM_PI_REPO" = "sha256" ]; then printf ''; else printf '%s' "$TM_PI_REPO"; fi
            ;;
        refuse)
            if [ "$TM_PI_REASON" = "digest" ]; then printf '%s' "$TM_PI_REPO"; else printf ''; fi
            ;;
        *) printf '' ;;
    esac
}

# 具体镜像的标签；无标签为 latest，digest/未知/镜像 ID 返回空
tm_image_tag() {
    case "${1:-}" in ''|'未知') printf ''; return 0 ;; esac
    tm__parse_image_into "$1" || true
    case "$TM_PI_KIND" in
        literal)
            # sha256:<64位hex> 是镜像 ID 不是标签
            if [ "$TM_PI_REPO" = "sha256" ]; then printf ''; else printf '%s' "$TM_PI_TAG"; fi
            ;;
        no_tag) printf 'latest' ;;
        *) printf '' ;;
    esac
}

# .env 变量写入：有则替换、无则追加；保留原文件权限（新建 600），恢复调用方 umask，
# 任一步失败返回 1 且不留下半成品（临时文件+mv 原子替换，符号链接写穿到真实文件）
tm_env_set_var() {
    _tm_ev_f="$(tm__resolve_symlink "$1")"; _tm_ev_k="$2"; _tm_ev_v="$3"
    case "$_tm_ev_k" in
        ''|[!A-Za-z_]*|*[!A-Za-z0-9_]*) return 1 ;;
    esac
    _tm_ev_cr="$(printf '\r')"
    case "$_tm_ev_v" in
        *"
"*|*"$_tm_ev_cr"*) return 1 ;;
    esac
    _tm_ev_old_umask="$(umask)"
    umask 077
    _tm_ev_perm=""
    _tm_ev_src="/dev/null"
    if [ -f "$_tm_ev_f" ]; then
        _tm_ev_src="$_tm_ev_f"
        _tm_ev_perm="$(tm__file_perm "$_tm_ev_f")"
    fi
    _tm_ev_tmp="$(mktemp "${_tm_ev_f}.tm_set.XXXXXX" 2>/dev/null)" || _tm_ev_tmp=""
    if [ -z "$_tm_ev_tmp" ]; then
        umask "$_tm_ev_old_umask"
        return 1
    fi
    if ! TM_EV_K="$_tm_ev_k" TM_EV_V="$_tm_ev_v" awk '
            BEGIN { k = ENVIRON["TM_EV_K"]; v = ENVIRON["TM_EV_V"]; done = 0 }
            index($0, k "=") == 1 { if (!done) { print k "=" v; done = 1 } next }
            { print }
            END { if (!done) print k "=" v }
        ' "$_tm_ev_src" > "$_tm_ev_tmp"; then
        rm -f "$_tm_ev_tmp"
        umask "$_tm_ev_old_umask"
        return 1
    fi
    if [ -n "$_tm_ev_perm" ]; then
        chmod "$_tm_ev_perm" "$_tm_ev_tmp" 2>/dev/null || { rm -f "$_tm_ev_tmp"; umask "$_tm_ev_old_umask"; return 1; }
    else
        chmod 600 "$_tm_ev_tmp" 2>/dev/null || true
    fi
    if ! mv "$_tm_ev_tmp" "$_tm_ev_f"; then
        rm -f "$_tm_ev_tmp"
        umask "$_tm_ev_old_umask"
        return 1
    fi
    umask "$_tm_ev_old_umask"
    return 0
}

# 把备份文件原子恢复到目标（临时文件+mv，cp 失败不半恢复、目标原样不动）
# 用法: tm_restore_file_atomic <备份> <目标> [指定权限] [目标不存在时权限，默认600]
tm_restore_file_atomic() {
    _tm_rf_src="$1"
    _tm_rf_dest="$(tm__resolve_symlink "$2")"
    _tm_rf_perm="${3:-}"
    _tm_rf_fallback="${4:-600}"
    [ -f "$_tm_rf_src" ] || return 1
    if [ -z "$_tm_rf_perm" ] && [ -f "$_tm_rf_dest" ]; then
        _tm_rf_perm="$(tm__file_perm "$_tm_rf_dest")"
    fi
    [ -n "$_tm_rf_perm" ] || _tm_rf_perm="$_tm_rf_fallback"
    _tm_rf_old_umask="$(umask)"
    umask 077
    _tm_rf_tmp="$(mktemp "${_tm_rf_dest}.tm_restore.XXXXXX" 2>/dev/null)" || _tm_rf_tmp=""
    if [ -z "$_tm_rf_tmp" ]; then
        umask "$_tm_rf_old_umask"
        return 1
    fi
    if ! cp "$_tm_rf_src" "$_tm_rf_tmp"; then
        rm -f "$_tm_rf_tmp"
        umask "$_tm_rf_old_umask"
        return 1
    fi
    chmod "$_tm_rf_perm" "$_tm_rf_tmp" 2>/dev/null || { rm -f "$_tm_rf_tmp"; umask "$_tm_rf_old_umask"; return 1; }
    if ! mv "$_tm_rf_tmp" "$_tm_rf_dest"; then
        rm -f "$_tm_rf_tmp"
        umask "$_tm_rf_old_umask"
        return 1
    fi
    umask "$_tm_rf_old_umask"
    return 0
}

# 把某 service 镜像版本设为目标版：标签变量式改 .env 变量，写死/无标签式改 compose 标签
# 用法: tm_compose_set_version <compose_file> <compose_dir> <service> <env_key> <version>
# 不支持的写法安全拒绝（stderr 明示、不改文件）；env_key 仅作兼容保留，实际以 compose 标签变量为准
tm_compose_set_version() {
    _tm_sv_cf="$1"; _tm_sv_cd="$2"; _tm_sv_svc="$3"; _tm_sv_ver="$5"
    tm_validate_image_tag "$_tm_sv_ver" || {
        printf '[ERROR] 目标标签不合法，已拒绝写入（防注入）。\n' >&2
        return 1
    }
    _tm_sv_img="$(tm_compose_image_value "$_tm_sv_cf" "$_tm_sv_svc")"
    if [ -z "$_tm_sv_img" ]; then
        printf '[ERROR] compose 里找不到服务 %s 的 image 行，未改动任何文件。\n' "$_tm_sv_svc" >&2
        return 1
    fi
    if ! tm__parse_image_into "$_tm_sv_img"; then
        tm__image_refuse_msg "$_tm_sv_svc" "$_tm_sv_img" "$TM_PI_REASON"
        return 1
    fi
    if [ "$TM_PI_KIND" = "tag_var" ]; then
        tm_env_set_var "${_tm_sv_cd}/.env" "$TM_PI_VAR" "$_tm_sv_ver"
        return $?
    fi
    _tm_sv_newimg="${TM_PI_REPO}:${_tm_sv_ver}"
    _tm_sv_real="$(tm__resolve_symlink "$_tm_sv_cf")"
    _tm_sv_perm="$(tm__file_perm "$_tm_sv_real")"
    _tm_sv_old_umask="$(umask)"
    umask 077
    _tm_sv_tmp="$(mktemp "${_tm_sv_real}.tm_set.XXXXXX" 2>/dev/null)" || _tm_sv_tmp=""
    if [ -z "$_tm_sv_tmp" ]; then
        umask "$_tm_sv_old_umask"
        return 1
    fi
    if ! awk -v svc="$_tm_sv_svc" -v newimg="$_tm_sv_newimg" '
            {
                raw = $0
                cr = ""
                if (substr(raw, length(raw), 1) == "\r") cr = "\r"
                line = raw; sub(/\r$/, "", line)
                if (match(line, /^[ ]*[A-Za-z0-9_-]+:[ ]*(#.*)?$/)) {
                    name = line; sub(/:.*$/, "", name); sub(/^[ ]*/, "", name)
                    ind = match(line, /[^ ]/) - 1
                    if (name == svc) { in_svc = 1; svc_indent = ind; print line cr; next }
                    if (in_svc && ind <= svc_indent) in_svc = 0
                }
                if (in_svc && !done && match(line, /^[ ]*image:[ ]*/)) {
                    match(line, /^[ ]*/); indstr = substr(line, RSTART, RLENGTH)
                    comment = ""
                    if (match(line, /[ ]+#.*$/)) comment = " " substr(line, RSTART + 1)
                    sub(/^ +/, "", comment)
                    if (comment != "") comment = " " comment
                    print indstr "image: " newimg comment cr
                    done = 1; next
                }
                print line cr
            }
            END { if (!done) exit 1 }
        ' "$_tm_sv_real" > "$_tm_sv_tmp"; then
        rm -f "$_tm_sv_tmp"
        umask "$_tm_sv_old_umask"
        return 1
    fi
    if [ -n "$_tm_sv_perm" ]; then
        chmod "$_tm_sv_perm" "$_tm_sv_tmp" 2>/dev/null || { rm -f "$_tm_sv_tmp"; umask "$_tm_sv_old_umask"; return 1; }
    fi
    if ! mv "$_tm_sv_tmp" "$_tm_sv_real"; then
        rm -f "$_tm_sv_tmp"
        umask "$_tm_sv_old_umask"
        return 1
    fi
    umask "$_tm_sv_old_umask"
    return 0
}

# 解析某 service 生效镜像标签（标签变量式查 .env/默认值，写死式取标签，无标签为 latest）
# 不支持的写法 stderr 明示、输出空并返回 1（调用方须处理非零，防 set -e 静默退出）
tm_compose_effective_tag() {
    _tm_et_cf="$1"; _tm_et_cd="$2"; _tm_et_svc="$3"
    _tm_et_img="$(tm_compose_image_value "$_tm_et_cf" "$_tm_et_svc")"
    if [ -z "$_tm_et_img" ]; then
        printf '[ERROR] compose 里找不到服务 %s 的 image 行。\n' "$_tm_et_svc" >&2
        printf ''
        return 1
    fi
    if ! tm__parse_image_into "$_tm_et_img"; then
        tm__image_refuse_msg "$_tm_et_svc" "$_tm_et_img" "$TM_PI_REASON"
        printf ''
        return 1
    fi
    case "$TM_PI_KIND" in
        literal) printf '%s' "$TM_PI_TAG" ;;
        no_tag) printf 'latest' ;;
        tag_var)
            _tm_et_present=0
            _tm_et_val=""
            if [ -f "${_tm_et_cd}/.env" ] && grep -q "^${TM_PI_VAR}=" "${_tm_et_cd}/.env" 2>/dev/null; then
                _tm_et_present=1
                _tm_et_val="$(sed -n "s/^${TM_PI_VAR}=//p" "${_tm_et_cd}/.env" | tail -n 1 | tr -d "\"'\r ")"
            fi
            if [ "$_tm_et_present" -eq 1 ]; then
                if [ -n "$_tm_et_val" ]; then
                    printf '%s' "$_tm_et_val"
                elif [ "$TM_PI_OP" = ":-" ] || [ "$TM_PI_OP" = ":=" ]; then
                    printf '%s' "$TM_PI_DEF"
                else
                    printf ''
                fi
            else
                printf '%s' "$TM_PI_DEF"
            fi
            ;;
    esac
    return 0
}

# 支持直接运行自检：sh lib.sh --check-deps --json
case "${1:-}" in
    --check-deps)
        set -eu
        tm_check_deps_json
        ;;
esac
