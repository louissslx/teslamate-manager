#!/bin/sh
# TeslaMate 官方版本检查与升级前置提示脚本（只提示，绝不自动升级）

set -eu

CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
TESLAMATE_CONTAINER="${TESLAMATE_CONTAINER:-}"
DB_CONTAINER="${DB_CONTAINER:-}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
GITHUB_API_URL="https://api.github.com/repos/teslamate-org/teslamate/releases/latest"
MIN_UPGRADE_FREE_MB="${MIN_UPGRADE_FREE_MB:-2048}"
JSON_OUTPUT=0

# JSON 字符串转义：引号/反斜杠/Tab/CR/LF/退格/换页/其余控制字符全部转义，
# 保证含 Tab、CR、控制字符的报错与更新说明拼出的仍是合法 JSON。
json_escape() {
    _je_s="$1"
    _je_out=""
    _je_tab="$(printf '\t')"
    _je_cr="$(printf '\r')"
    _je_nl='
'
    _je_bs="$(printf '\010')"
    _je_ff="$(printf '\014')"
    while [ -n "$_je_s" ]; do
        _je_rest="${_je_s#?}"
        if [ -n "$_je_rest" ]; then
            _je_ch="${_je_s%"$_je_rest"}"
        else
            _je_ch="$_je_s"
        fi
        # shellcheck disable=SC1003
        case "$_je_ch" in
            '"') _je_out="${_je_out}\\\"" ;;
            '\') _je_out="${_je_out}\\\\" ;;
            "$_je_tab") _je_out="${_je_out}\\t" ;;
            "$_je_cr") _je_out="${_je_out}\\r" ;;
            "$_je_nl") _je_out="${_je_out}\\n" ;;
            "$_je_bs") _je_out="${_je_out}\\b" ;;
            "$_je_ff") _je_out="${_je_out}\\f" ;;
            [[:cntrl:]])
                _je_code="$(printf '%d' "'${_je_ch}" 2>/dev/null || printf '0')"
                _je_out="${_je_out}$(printf '\\u%04x' "$_je_code")"
                ;;
            *) _je_out="${_je_out}${_je_ch}" ;;
        esac
        _je_s="$_je_rest"
    done
    printf '%s' "$_je_out"
}

load_safe_env() {
    file="$1"
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
        esac
        key="${line%%=*}"
        val="${line#*=}"
        val="${val#\"}"
        val="${val%\"}"
        val="${val#\'}"
        val="${val%\'}"
        case "$key" in
            TESLAMATE_CONTAINER) [ -n "$val" ] && TESLAMATE_CONTAINER="$val" ;;
            DB_CONTAINER) [ -n "$val" ] && DB_CONTAINER="$val" ;;
            BACKUP_DIR) [ -n "$val" ] && BACKUP_DIR="$val" ;;
        esac
    done < "$file"
}

usage() {
    cat <<'EOF'
用法: check-update.sh [选项]

说明:
  仅查询官方 GitHub 最新版本并检查宿主机磁盘空间与 PostgreSQL 版本，绝不执行自动升级。

选项:
  --tm-container <容器名>   指定 TeslaMate 容器名
  --db-container <容器名>   指定 PostgreSQL 容器名
  --backup-dir <目录>       指定备份目录（用于检查剩余磁盘空间）
  --config <路径>           指定配置文件路径
  --json                    以 JSON 格式输出
  -h, --help                显示帮助
EOF
}

detect_container() {
    kind="$1"
    if [ "$kind" = "tm" ]; then
        for cand in teslamate teslamate-teslamate-1 teslamate_teslamate_1; do
            docker inspect "$cand" >/dev/null 2>&1 && { printf '%s' "$cand"; return 0; }
        done
        docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /teslamate\/teslamate/ {print $1; exit}'
    else
        for cand in teslamate-database teslamate-database-1 teslamate_database_1 database; do
            docker inspect "$cand" >/dev/null 2>&1 && { printf '%s' "$cand"; return 0; }
        done
        docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /^postgres(:|$)/ {print $1; exit}'
    fi
}

# 版本比较：$1 > $2 返回 0（数字段比较，防当前版比官方新时误报可升级/降级）
version_gt() {
    _vg_a="$(printf '%s' "$1" | sed 's/^v//; s/-.*//')"
    _vg_b="$(printf '%s' "$2" | sed 's/^v//; s/-.*//')"
    [ "$_vg_a" = "$_vg_b" ] && return 1
    awk -v a="$_vg_a" -v b="$_vg_b" 'BEGIN {
        na = split(a, A, "."); nb = split(b, B, ".");
        n = (na > nb ? na : nb);
        for (i = 1; i <= n; i++) {
            x = (i <= na ? A[i] + 0 : 0); y = (i <= nb ? B[i] + 0 : 0);
            if (x > y) exit 0; if (x < y) exit 1;
        }
        exit 1;
    }'
}

is_numeric_version() {
    _inv_core="${1%%-*}"
    case "$_inv_core" in
        ''|.*|*.|*..*|*[!0-9.]*) return 1 ;;
        *) return 0 ;;
    esac
}

# 拉取官方 Release：保留 HTTP 状态码分类（404/403·429限流/超时/网络），
# 失败时 FETCH_ERROR 说人话、FETCH_HTTP_CODE 给前端辨别，绝不假装查到了。
FETCH_HTTP_CODE="000"
FETCH_ERROR=""
raw_json=""
fetch_release() {
    FETCH_HTTP_CODE="000"
    FETCH_ERROR=""
    raw_json=""
    case "$GITHUB_API_URL" in
        https://*) : ;;
        *)
            FETCH_ERROR="官方版本查询地址不是 https，为安全起见已拒绝查询"
            return 1
            ;;
    esac
    _fr_body="$(mktemp "${TMPDIR:-/tmp}/tm_checkupd.XXXXXX" 2>/dev/null || true)"
    if [ -z "$_fr_body" ]; then
        FETCH_ERROR="无法准备临时文件，官方版本查询未执行"
        return 1
    fi
    _fr_rc=1
    _fr_kind="network"
    if command -v curl >/dev/null 2>&1; then
        if _fr_code="$(curl -sSL --proto '=https' --proto-redir '=https' \
            --connect-timeout 15 --max-time 60 \
            -H "Accept: application/vnd.github+json" \
            -H "User-Agent: teslamate-onekey-check" \
            -o "$_fr_body" -w '%{http_code}' "$GITHUB_API_URL" 2>/dev/null)"; then
            _fr_curl_rc=0
        else
            _fr_curl_rc=$?
        fi
        case "${_fr_code:-}" in
            [0-9][0-9][0-9]) FETCH_HTTP_CODE="$_fr_code" ;;
        esac
        if [ "$_fr_curl_rc" -eq 0 ] && [ -s "$_fr_body" ]; then
            case "$FETCH_HTTP_CODE" in
                2[0-9][0-9]) _fr_rc=0 ;;
            esac
        fi
        case "$FETCH_HTTP_CODE" in
            404) _fr_kind="notfound" ;;
            403|429) _fr_kind="ratelimit" ;;
            000)
                if [ "$_fr_curl_rc" -eq 28 ]; then
                    _fr_kind="timeout"
                else
                    _fr_kind="network"
                fi
                ;;
            *) _fr_kind="http" ;;
        esac
    elif command -v wget >/dev/null 2>&1; then
        _fr_err="${_fr_body}.wgeterr"
        if wget --help 2>&1 | grep -q -- '-S'; then
            if wget -S -q -T 60 \
                --header="Accept: application/vnd.github+json" \
                --header="User-Agent: teslamate-onekey-check" \
                -O "$_fr_body" "$GITHUB_API_URL" 2>"$_fr_err"; then
                _fr_wget_rc=0
            else
                _fr_wget_rc=$?
            fi
            _fr_code="$(tr '\r' '\n' < "$_fr_err" 2>/dev/null | sed -n 's/.*HTTP\/[0-9.]* \([0-9][0-9][0-9]\).*/\1/p' | tail -n 1)"
            case "${_fr_code:-}" in
                [0-9][0-9][0-9]) FETCH_HTTP_CODE="$_fr_code" ;;
            esac
            rm -f "$_fr_err"
        else
            if wget -q -T 60 \
                --header="Accept: application/vnd.github+json" \
                --header="User-Agent: teslamate-onekey-check" \
                -O "$_fr_body" "$GITHUB_API_URL" 2>/dev/null; then
                _fr_wget_rc=0
            else
                _fr_wget_rc=$?
            fi
        fi
        if [ "$_fr_wget_rc" -eq 0 ] && [ -s "$_fr_body" ]; then
            [ "$FETCH_HTTP_CODE" = "000" ] && FETCH_HTTP_CODE="200"
            _fr_rc=0
        fi
        case "$FETCH_HTTP_CODE" in
            404) _fr_kind="notfound" ;;
            403|429) _fr_kind="ratelimit" ;;
            000) _fr_kind="network" ;;
            *) _fr_kind="http" ;;
        esac
    else
        _fr_kind="missing"
    fi
    if [ "$_fr_rc" -eq 0 ]; then
        raw_json="$(cat "$_fr_body" 2>/dev/null || true)"
        rm -f "$_fr_body"
        [ -n "$raw_json" ] && return 0
        FETCH_ERROR="GitHub 返回内容为空，官方最新版未知，请稍后再查"
        return 1
    fi
    rm -f "$_fr_body"
    case "$_fr_kind" in
        notfound)
            FETCH_ERROR="查询官方最新版失败：GitHub 返回 HTTP 404，没找到正式版记录，官方最新版未知"
            ;;
        ratelimit)
            FETCH_ERROR="查询官方最新版失败：GitHub 返回 HTTP ${FETCH_HTTP_CODE}，疑似访问太频繁被限流，官方最新版未知，请稍等一会儿再查"
            ;;
        timeout)
            FETCH_ERROR="查询官方最新版失败：连接 GitHub 超时（网络/代理太慢），官方最新版未知，请稍后再查"
            ;;
        missing)
            FETCH_ERROR="查询官方最新版失败：缺少 curl/wget，官方最新版未知"
            ;;
        http)
            FETCH_ERROR="查询官方最新版失败：GitHub 返回 HTTP ${FETCH_HTTP_CODE}，官方最新版未知，请稍后再查"
            ;;
        *)
            FETCH_ERROR="查询官方最新版失败：连不上 GitHub（网络/代理问题），官方最新版未知，请稍后再查"
            ;;
    esac
    return 1
}

load_safe_env "$CONFIG_FILE"

while [ $# -gt 0 ]; do
    case "$1" in
        --tm-container)
            [ $# -ge 2 ] || { printf '[ERROR] 缺少 --tm-container 参数\n' >&2; exit 2; }
            TESLAMATE_CONTAINER="$2"
            shift 2
            ;;
        --db-container)
            [ $# -ge 2 ] || { printf '[ERROR] 缺少 --db-container 参数\n' >&2; exit 2; }
            DB_CONTAINER="$2"
            shift 2
            ;;
        --backup-dir)
            [ $# -ge 2 ] || { printf '[ERROR] 缺少 --backup-dir 参数\n' >&2; exit 2; }
            BACKUP_DIR="$2"
            shift 2
            ;;
        --config)
            [ $# -ge 2 ] || { printf '[ERROR] 缺少 --config 参数\n' >&2; exit 2; }
            CONFIG_FILE="$2"
            load_safe_env "$CONFIG_FILE"
            shift 2
            ;;
        --json)
            JSON_OUTPUT=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            printf '[ERROR] 不支持的参数: %s\n' "$1" >&2
            exit 2
            ;;
    esac
done

checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
current_version="未知"
current_image="未知"
pg_image="未知"
pg_pin_warning=""

if command -v docker >/dev/null 2>&1; then
    [ -n "$TESLAMATE_CONTAINER" ] || TESLAMATE_CONTAINER="$(detect_container tm || true)"
    [ -n "$DB_CONTAINER" ] || DB_CONTAINER="$(detect_container db || true)"

    if [ -n "$TESLAMATE_CONTAINER" ]; then
        current_image="$(docker inspect -f '{{.Config.Image}}' "$TESLAMATE_CONTAINER" 2>/dev/null || echo '未知')"
        case "$current_image" in
            *:*)
                tag="${current_image##*:}"
                current_version="${tag#v}"
                ;;
        esac
    fi

    if [ -n "$DB_CONTAINER" ]; then
        pg_image="$(docker inspect -f '{{.Config.Image}}' "$DB_CONTAINER" 2>/dev/null || echo '未知')"
        case "$pg_image" in
            *latest*|postgres)
                pg_pin_warning="警告：数据库镜像 ($pg_image) 未钉住主版本号，升级存在数据不兼容风险，建议钉死如 postgres:17。"
                ;;
        esac
    fi
fi

# 查询官方最新版本（失败时 latest=未知 且 FETCH_ERROR 非空，输出 ok:false）
latest_version="未知"
release_url="https://github.com/teslamate-org/teslamate/releases"
if fetch_release; then
    parsed_tag="$(printf '%s' "$raw_json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    parsed_url="$(printf '%s' "$raw_json" | sed -n 's/.*"html_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    if [ -n "$parsed_tag" ]; then
        latest_version="${parsed_tag#v}"
    else
        FETCH_ERROR="GitHub 返回内容里没有版本号，官方最新版未知，请稍后再查"
    fi
    case "$parsed_url" in
        https://*) release_url="$parsed_url" ;;
    esac
fi

# 判断是否有更新（数字比较：当前比官方新时不误报可升级、更不建议降级）
update_status="unknown"
update_message="无法比较版本（当前或官方版本未知）"
if [ -n "$FETCH_ERROR" ]; then
    update_status="check_failed"
    update_message="$FETCH_ERROR"
elif [ "$current_version" != "未知" ] && [ "$latest_version" != "未知" ]; then
    if [ "$current_version" = "latest" ]; then
        update_status="unpinned"
        update_message="当前镜像使用 latest 标签，建议改为显式版本号（最新官方版本为 ${latest_version}）。"
    elif is_numeric_version "$current_version" && is_numeric_version "$latest_version"; then
        if version_gt "$latest_version" "$current_version"; then
            update_status="update_available"
            update_message="发现官方新版本 ${latest_version}（当前 ${current_version}）。本工具不自动升级，请先备份后再手动更新镜像。"
        elif version_gt "$current_version" "$latest_version"; then
            update_status="ahead"
            update_message="当前版本 ${current_version} 比官方最新正式版 ${latest_version} 还新，无需升级（不要降级）。"
        else
            update_status="up_to_date"
            update_message="当前已是官方最新版本 (${current_version})。"
        fi
    else
        update_status="unknown"
        update_message="版本号格式无法数字比较（当前 ${current_version}，官方 ${latest_version}），不判断是否有更新。"
    fi
fi

# 检查磁盘剩余空间（MB）
disk_check_path="$BACKUP_DIR"
[ -d "$disk_check_path" ] || disk_check_path="$(dirname "$disk_check_path")"
[ -d "$disk_check_path" ] || disk_check_path="/"
free_mb="$(df -Pm "$disk_check_path" 2>/dev/null | awk 'NR==2 {print $4}')"
disk_ok="unknown"
disk_notice="磁盘剩余空间未知"
case "${free_mb:-}" in
    ''|*[!0-9]*)
        free_mb="未知"
        ;;
    *)
        if [ "$free_mb" -ge "$MIN_UPGRADE_FREE_MB" ]; then
            disk_ok="true"
            disk_notice="磁盘可用空间充足（${free_mb} MB >= ${MIN_UPGRADE_FREE_MB} MB）"
        else
            disk_ok="false"
            disk_notice="磁盘可用空间偏低（仅剩 ${free_mb} MB，升级前建议至少预留 ${MIN_UPGRADE_FREE_MB} MB）"
        fi
        ;;
esac

if [ "$JSON_OUTPUT" -eq 1 ]; then
    # 查询失败绝不报 ok:true：ok:false + error + http_status，前端可辨；
    # 退出码保持 0，让页面仍能展示磁盘/数据库等其余检查结果。
    if [ -n "$FETCH_ERROR" ]; then
        ok_json="false"
    else
        ok_json="true"
    fi
    case "$FETCH_HTTP_CODE" in
        [0-9][0-9][0-9]) http_status_json="$FETCH_HTTP_CODE" ;;
        *) http_status_json="0" ;;
    esac
    printf '{"ok":%s,"error":"%s","http_status":%s,"checked_at":"%s","current_image":"%s","current_version":"%s","latest_version":"%s","release_url":"%s","update_status":"%s","update_message":"%s","postgres_image":"%s","postgres_warning":"%s","disk_path":"%s","disk_free_mb":"%s","disk_ok":"%s","disk_notice":"%s","upgrade_reminder":"升级前请务必先执行 backup.sh 完成逻辑备份，并确认 ENCRYPTION_KEY 已离线备份；切勿跨主版本升级 PostgreSQL。"}\n' \
        "$ok_json" \
        "$(json_escape "$FETCH_ERROR")" \
        "$http_status_json" \
        "$(json_escape "$checked_at")" \
        "$(json_escape "$current_image")" \
        "$(json_escape "$current_version")" \
        "$(json_escape "$latest_version")" \
        "$(json_escape "$release_url")" \
        "$(json_escape "$update_status")" \
        "$(json_escape "$update_message")" \
        "$(json_escape "$pg_image")" \
        "$(json_escape "$pg_pin_warning")" \
        "$(json_escape "$disk_check_path")" \
        "$(json_escape "$free_mb")" \
        "$(json_escape "$disk_ok")" \
        "$(json_escape "$disk_notice")"
else
    printf '=== TeslaMate 版本与升级前置检查 (%s) ===\n' "$checked_at"
    printf '当前镜像:     %s (版本: %s)\n' "$current_image" "$current_version"
    printf '官方最新:     %s (%s)\n' "$latest_version" "$release_url"
    printf '版本结论:     %s\n' "$update_message"
    [ -n "$FETCH_ERROR" ] && printf '[ERROR] %s\n' "$FETCH_ERROR" >&2
    printf '数据库镜像:   %s\n' "$pg_image"
    [ -n "$pg_pin_warning" ] && printf '数据库提醒:   %s\n' "$pg_pin_warning"
    printf '磁盘检查(%s): %s\n' "$disk_check_path" "$disk_notice"
    printf '\n[升级守则] 本脚本只提示、不自动升级。升级前请先运行 backup.sh 备份数据库，并核对 ENCRYPTION_KEY 离线备份。\n'
fi
