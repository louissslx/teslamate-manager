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

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g' | tr '\n' ' '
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

fetch_url() {
    url="$1"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --max-time 10 -H "Accept: application/vnd.github+json" -H "User-Agent: teslamate-onekey-check" "$url" 2>/dev/null || true
    elif command -v wget >/dev/null 2>&1; then
        wget -qO- -T 10 --header="Accept: application/vnd.github+json" --header="User-Agent: teslamate-onekey-check" "$url" 2>/dev/null || true
    else
        printf ''
    fi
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

# 查询官方最新版本（失败时返回 未知）
latest_version="未知"
release_url="https://github.com/teslamate-org/teslamate/releases"
raw_json="$(fetch_url "$GITHUB_API_URL")"
if [ -n "$raw_json" ]; then
    parsed_tag="$(printf '%s' "$raw_json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    parsed_url="$(printf '%s' "$raw_json" | sed -n 's/.*"html_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    if [ -n "$parsed_tag" ]; then
        latest_version="${parsed_tag#v}"
    fi
    if [ -n "$parsed_url" ]; then
        release_url="$parsed_url"
    fi
fi

# 判断是否有更新
update_status="unknown"
update_message="无法比较版本（当前或官方版本未知）"
if [ "$current_version" != "未知" ] && [ "$latest_version" != "未知" ]; then
    if [ "$current_version" = "latest" ]; then
        update_status="unpinned"
        update_message="当前镜像使用 latest 标签，建议改为显式版本号（最新官方版本为 ${latest_version}）。"
    elif [ "$current_version" = "$latest_version" ]; then
        update_status="up_to_date"
        update_message="当前已是官方最新版本 (${current_version})。"
    else
        update_status="update_available"
        update_message="发现官方新版本 ${latest_version}（当前 ${current_version}）。本工具不自动升级，请先备份后再手动更新镜像。"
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
    printf '{"ok":true,"checked_at":"%s","current_image":"%s","current_version":"%s","latest_version":"%s","release_url":"%s","update_status":"%s","update_message":"%s","postgres_image":"%s","postgres_warning":"%s","disk_path":"%s","disk_free_mb":"%s","disk_ok":"%s","disk_notice":"%s","upgrade_reminder":"升级前请务必先执行 backup.sh 完成逻辑备份，并确认 ENCRYPTION_KEY 已离线备份；切勿跨主版本升级 PostgreSQL。"}\n' \
        "$checked_at" \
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
    printf '数据库镜像:   %s\n' "$pg_image"
    [ -n "$pg_pin_warning" ] && printf '数据库提醒:   %s\n' "$pg_pin_warning"
    printf '磁盘检查(%s): %s\n' "$disk_check_path" "$disk_notice"
    printf '\n[升级守则] 本脚本只提示、不自动升级。升级前请先运行 backup.sh 备份数据库，并核对 ENCRYPTION_KEY 离线备份。\n'
fi
