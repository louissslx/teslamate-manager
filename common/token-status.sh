#!/bin/sh
# Tesla 令牌有效状态只读检测脚本（绝不读取或回显令牌明文！）
# 原理：
# 1. 仅查询数据库 tokens 表的记录数与最近更新时间（绝不 SELECT access / refresh 密文或明文）
# 2. 结合 TeslaMate 容器近期日志中是否有令牌刷新失败 / 401 报错
# 3. 未知或无法连接时诚实返回 unknown，绝不编造正常

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
DB_CONTAINER="${DB_CONTAINER:-}"
TM_CONTAINER="${TESLAMATE_CONTAINER:-}"
DB_USER="${DB_USER:-teslamate}"
DB_NAME="${DB_NAME:-teslamate}"
WARN_STALE_DAYS=30

while [ $# -gt 0 ]; do
    case "$1" in
        --config) [ $# -ge 2 ] || exit 1; CONFIG_FILE="$2"; shift 2 ;;
        --db-container) [ $# -ge 2 ] || exit 1; DB_CONTAINER="$2"; shift 2 ;;
        --tm-container) [ $# -ge 2 ] || exit 1; TM_CONTAINER="$2"; shift 2 ;;
        --json) shift ;;
        *) shift ;;
    esac
done

if [ -f "$CONFIG_FILE" ] && tm_assert_not_web_dir "$CONFIG_FILE"; then
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        k="${line%%=*}"; v="${line#*=}"
        v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
        case "$k" in
            DB_CONTAINER) [ -z "$DB_CONTAINER" ] && DB_CONTAINER="$v" ;;
            TESLAMATE_CONTAINER) [ -z "$TM_CONTAINER" ] && TM_CONTAINER="$v" ;;
            DB_USER|DATABASE_USER) [ -n "$v" ] && DB_USER="$v" ;;
            DB_NAME|DATABASE_NAME) [ -n "$v" ] && DB_NAME="$v" ;;
        esac
    done < "$CONFIG_FILE"
fi

checked_at="$(date '+%Y-%m-%d %H:%M:%S')"

if ! command -v docker >/dev/null 2>&1; then
    printf '{"ok":true,"checked_at":"%s","status":"unknown","status_label":"未知","summary":"未检测到 docker 命令，无法判断令牌状态","token_count":"未知","last_updated":"未知","days_since_update":"未知","expiring_soon":false,"log_auth_error":false}\n' "$checked_at"
    exit 0
fi

if [ -z "$DB_CONTAINER" ]; then
    for c in teslamate-database teslamate-database-1 teslamate_database_1 database postgres; do
        docker inspect "$c" >/dev/null 2>&1 && { DB_CONTAINER="$c"; break; }
    done
    [ -n "$DB_CONTAINER" ] || DB_CONTAINER="$(docker ps --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /^postgres(:|$)/ {print $1; exit}' || true)"
fi

if [ -z "$TM_CONTAINER" ]; then
    for c in teslamate teslamate-teslamate-1 teslamate_teslamate_1; do
        docker inspect "$c" >/dev/null 2>&1 && { TM_CONTAINER="$c"; break; }
    done
    [ -n "$TM_CONTAINER" ] || TM_CONTAINER="$(docker ps --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /teslamate\/teslamate/ {print $1; exit}' || true)"
fi

db_running="false"
[ -n "$DB_CONTAINER" ] && db_running="$(docker inspect -f '{{.State.Running}}' "$DB_CONTAINER" 2>/dev/null || echo false)"

if [ "$db_running" != "true" ]; then
    printf '{"ok":true,"checked_at":"%s","status":"unknown","status_label":"未知","summary":"数据库容器未运行，无法只读检查令牌元数据","token_count":"未知","last_updated":"未知","days_since_update":"未知","expiring_soon":false,"log_auth_error":false}\n' "$checked_at"
    exit 0
fi

# 严格只读查询聚合元数据：绝不查 access/refresh 字段
# TeslaMate 4.5 的 tokens 表在 private schema；兼容旧版 public schema。
meta=""
for token_table in private.tokens public.tokens tokens; do
    sql="SELECT count(*), COALESCE(to_char(max(updated_at) AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS UTC'), ''), COALESCE(FLOOR(EXTRACT(EPOCH FROM (NOW() - max(updated_at))) / 86400)::int, -1) FROM ${token_table};"
    meta="$(docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tA -F '|' -c "$sql" 2>/dev/null || true)"
    [ -n "$meta" ] && break
done

if [ -z "$meta" ]; then
    printf '{"ok":true,"checked_at":"%s","status":"unknown","status_label":"未知","summary":"只读查询 tokens 表失败（请确认数据库用户/库名配置正确）","token_count":"未知","last_updated":"未知","days_since_update":"未知","expiring_soon":false,"log_auth_error":false}\n' "$checked_at"
    exit 0
fi

token_count="$(printf '%s' "$meta" | cut -d'|' -f1)"
last_updated="$(printf '%s' "$meta" | cut -d'|' -f2)"
days_since="$(printf '%s' "$meta" | cut -d'|' -f3)"
[ -n "$last_updated" ] || last_updated="未知"

# 检查 TeslaMate 容器近期日志中是否有令牌认证失败迹象（不输出原始日志，只给布尔判定）
log_auth_error="false"
if [ -n "$TM_CONTAINER" ]; then
    if docker logs --since 30m --tail 150 "$TM_CONTAINER" 2>&1 | grep -Eiq '(token.*(expired|invalid|revoked|refresh.*fail)|unauthorized|status:\s*401|login_required|invalid_grant)'; then
        log_auth_error="true"
    fi
fi

status="unknown"
status_label="未知"
summary=""
expiring_soon="false"

if ! tm_validate_positive_int "$token_count"; then
    status="unknown"
    status_label="未知"
    summary="无法解析令牌记录数"
elif [ "$token_count" -eq 0 ]; then
    status="missing"
    status_label="未登录 / 无令牌"
    summary="当前数据库中尚无特斯拉令牌，请按下方指引使用 Tesla Auth 获取令牌并粘贴到 TeslaMate 页面登录。"
elif [ "$log_auth_error" = "true" ]; then
    status="invalid"
    status_label="可能已失效（需重新登录）"
    summary="TeslaMate 近期日志出现令牌刷新失败或 401 未授权错误。请先检查网络/Fake-IP，如仍失败请按指引重新获取令牌并登录。"
    expiring_soon="true"
elif tm_validate_positive_int "$days_since" && [ "$days_since" -ge "$WARN_STALE_DAYS" ]; then
    status="expiring_soon"
    status_label="长期未刷新（建议关注）"
    summary="检测到已有令牌，但距离上次刷新已过去 ${days_since} 天，建议检查车辆同步状态或按需重新获取令牌。"
    expiring_soon="true"
else
    status="valid"
    status_label="有效（正常）"
    summary="已检测到有效令牌记录且近期日志未发现 401/刷新失败错误（仅只读元数据判断，绝不读取或回显令牌明文）。"
fi

printf '{"ok":true,"checked_at":"%s","status":"%s","status_label":"%s","summary":"%s","token_count":"%s","last_updated":"%s","days_since_update":"%s","expiring_soon":%s,"log_auth_error":%s}\n' \
    "$checked_at" \
    "$status" \
    "$(tm_json_escape "$status_label")" \
    "$(tm_json_escape "$summary")" \
    "$(tm_json_escape "${token_count:-未知}")" \
    "$(tm_json_escape "$last_updated")" \
    "$(tm_json_escape "${days_since:-未知}")" \
    "$expiring_soon" \
    "$log_auth_error"
