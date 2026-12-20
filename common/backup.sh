#!/bin/sh
# TeslaMate PostgreSQL 逻辑备份脚本（pg_dump -Fc + pg_restore -l 无损验真 + 600 权限 + 7日/4周/3月保留 + 告警钩子）
# 注意：本脚本只备份数据库逻辑数据，不包含 ENCRYPTION_KEY，请务必单独离线备份 ENCRYPTION_KEY。

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
BACKUP_STATUS_FILE="${BACKUP_STATUS_FILE:-/etc/teslamate-onekey/backup-status.json}"
BACKUP_ALERT_HOOK="${BACKUP_ALERT_HOOK:-${SCRIPT_DIR}/alert-hook.sh}"
DB_CONTAINER="${DB_CONTAINER:-}"
GF_CONTAINER="${GF_CONTAINER:-}"
DB_USER="${DB_USER:-teslamate}"
DB_NAME="${DB_NAME:-teslamate}"
BACKUP_KEEP_DAYS="${BACKUP_KEEP_DAYS:-14}"
BACKUP_KEEP_COUNT="${BACKUP_KEEP_COUNT:-0}"
BACKUP_KEEP_DAILY="${BACKUP_KEEP_DAILY:-7}"
BACKUP_KEEP_WEEKLY="${BACKUP_KEEP_WEEKLY:-4}"
BACKUP_KEEP_MONTHLY="${BACKUP_KEEP_MONTHLY:-3}"
BACKUP_SOURCE="${BACKUP_SOURCE:-manual}"
PINNED=0
BACKUP_TAG=""
MIN_FREE_MB="${MIN_FREE_MB:-512}"
INCLUDE_GRAFANA_DB=0
LOCK_HELD=0
JSON_OUTPUT=0
NON_INTERACTIVE=0
CURRENT_BACKUP_NAME=""

json_escape() {
    tm_json_escape "$1"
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
        # 去除首尾引号
        val="${val#\"}"
        val="${val%\"}"
        val="${val#\'}"
        val="${val%\'}"
        case "$key" in
            BACKUP_DIR) [ -n "$val" ] && BACKUP_DIR="$val" ;;
            BACKUP_STATUS_FILE) [ -n "$val" ] && BACKUP_STATUS_FILE="$val" ;;
            BACKUP_ALERT_HOOK) [ -n "$val" ] && BACKUP_ALERT_HOOK="$val" ;;
            DB_CONTAINER) [ -n "$val" ] && DB_CONTAINER="$val" ;;
            GRAFANA_CONTAINER|GF_CONTAINER) [ -n "$val" ] && GF_CONTAINER="$val" ;;
            DB_USER|DATABASE_USER) [ -n "$val" ] && DB_USER="$val" ;;
            DB_NAME|DATABASE_NAME) [ -n "$val" ] && DB_NAME="$val" ;;
            BACKUP_KEEP_DAYS) [ -n "$val" ] && BACKUP_KEEP_DAYS="$val" ;;
            BACKUP_KEEP_COUNT) [ -n "$val" ] && BACKUP_KEEP_COUNT="$val" ;;
            BACKUP_KEEP_DAILY) [ -n "$val" ] && BACKUP_KEEP_DAILY="$val" ;;
            BACKUP_KEEP_WEEKLY) [ -n "$val" ] && BACKUP_KEEP_WEEKLY="$val" ;;
            BACKUP_KEEP_MONTHLY) [ -n "$val" ] && BACKUP_KEEP_MONTHLY="$val" ;;
            MIN_FREE_MB) [ -n "$val" ] && MIN_FREE_MB="$val" ;;
        esac
    done < "$file"
}

usage() {
    cat <<'EOF'
用法: backup.sh [选项]

选项:
  --backup-dir <目录>      指定备份存放目录（禁止在 /www 下）
  --container <容器名>     指定 PostgreSQL 容器名
  --db-user <用户名>       指定数据库用户（默认 teslamate）
  --db-name <库名>         指定数据库名（默认 teslamate）
  --source <auto|manual>   标记备份来源（默认 manual；仅 auto 参与自动保留清理）
  --pin                    创建后自动星标锁定（pinned=1，永不自动清理）
  --tag <标签>             可选元数据标签（如 pre-upgrade）
  --keep-daily <天数>      GFS 每日保留桶数量（默认 7）
  --keep-weekly <周数>     GFS 每周保留桶数量（默认 4）
  --keep-monthly <月数>    GFS 每月保留桶数量（默认 3）
  --keep-days <天数>       兼容旧参数（不再盲删手动/锁定备份，由 7/4/3 策略接管）
  --keep-count <份数>      兼容旧参数（不再盲删手动/锁定备份，由 7/4/3 策略接管）
  --status-file <文件路径> 标准化备份状态 JSON 输出路径（供面板与 告警引擎 告警读取）
  --alert-hook <脚本路径>  备份失败时触发的标准化告警钩子脚本（可选，存在且可执行才调用）
  --include-grafana-db     同时用 sqlite3 .backup 一致性备份 grafana.db（严禁热拷）
  --lock-held              调用方已持有 backup 互斥锁（内部供升级脚本使用）
  --config <文件路径>      指定配置文件路径（默认 /etc/teslamate-onekey/onekey.env）
  --non-interactive        非交互模式（供 LuCI / 定时任务调用）
  --json                   以 JSON 格式输出最终结果
  -h, --help               显示帮助
EOF
}

write_backup_status() {
    st_status="$1"
    st_code="$2"
    st_verified="$3"
    st_file="$4"
    st_msg="$(tm_sanitize_text "$5")"
    st_now="$(date '+%Y-%m-%d %H:%M:%S')"
    st_sev="info"
    st_alert="false"
    if [ "$st_status" != "ok" ]; then
        st_sev="error"
        st_alert="true"
    fi

    target_st="$BACKUP_STATUS_FILE"
    st_dir="$(dirname "$target_st")"
    if [ ! -d "$st_dir" ] || [ ! -w "$st_dir" ]; then
        if [ -d "$BACKUP_DIR" ] && [ -w "$BACKUP_DIR" ]; then
            target_st="${BACKUP_DIR}/.backup-status.json"
            st_dir="$BACKUP_DIR"
        else
            target_st=""
        fi
    fi

    if [ -n "$target_st" ] && tm_assert_not_web_dir "$st_dir"; then
        tmp_st="${target_st}.tmp.$$"
        umask 077
        printf '{"event":"backup","status":"%s","severity":"%s","alert_active":%s,"code":"%s","source":"%s","file":"%s","verified":"%s","message":"%s","updated_at":"%s"}\n' \
            "$(json_escape "$st_status")" \
            "$st_sev" \
            "$st_alert" \
            "$(json_escape "$st_code")" \
            "$(json_escape "$BACKUP_SOURCE")" \
            "$(json_escape "$st_file")" \
            "$(json_escape "$st_verified")" \
            "$(json_escape "$st_msg")" \
            "$st_now" > "$tmp_st" 2>/dev/null && chmod 600 "$tmp_st" 2>/dev/null && mv "$tmp_st" "$target_st" 2>/dev/null && chmod 600 "$target_st" 2>/dev/null || rm -f "$tmp_st" 2>/dev/null || true
    fi

    # 标准化告警钩子（供 告警引擎 接入，不在 备份模块 发 webhook）
    if [ "$st_status" != "ok" ] && [ -n "$BACKUP_ALERT_HOOK" ] && [ -x "$BACKUP_ALERT_HOOK" ] && [ ! -L "$BACKUP_ALERT_HOOK" ]; then
        "$BACKUP_ALERT_HOOK" \
            --event "backup_failed" \
            --severity "error" \
            --code "$st_code" \
            --source "$BACKUP_SOURCE" \
            --file "$st_file" \
            --message "$st_msg" >/dev/null 2>&1 || true
    fi
}

emit_error() {
    msg="$1"
    err_code="${2:-BACKUP_ERROR}"
    err_verified="${3:-unknown}"
    clean_msg="$(tm_sanitize_text "$msg")"
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    write_backup_status "failed" "$err_code" "$err_verified" "$CURRENT_BACKUP_NAME" "$clean_msg"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"code":"%s","verified":"%s","error":"%s","checked_at":"%s"}\n' \
            "$(json_escape "$err_code")" \
            "$(json_escape "$err_verified")" \
            "$(json_escape "$clean_msg")" \
            "$now"
    else
        printf '[ERROR] %s\n' "$clean_msg" >&2
    fi
    exit 1
}

validate_positive_int() {
    tm_validate_positive_int "${1:-}"
}

detect_db_container() {
    if [ -n "$DB_CONTAINER" ]; then
        printf '%s' "$DB_CONTAINER"
        return 0
    fi
    for cand in teslamate-database teslamate-database-1 teslamate_database_1 database; do
        if docker inspect "$cand" >/dev/null 2>&1; then
            printf '%s' "$cand"
            return 0
        fi
    done
    found="$(docker ps --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /^postgres(:|$)/ || $1 ~ /teslamate.*(db|database|postgres)/ {print $1; exit}')"
    if [ -n "$found" ]; then
        printf '%s' "$found"
        return 0
    fi
    return 1
}

# 先读配置文件，再让命令行参数覆盖
load_safe_env "$CONFIG_FILE"

while [ $# -gt 0 ]; do
    case "$1" in
        --backup-dir)
            [ $# -ge 2 ] || emit_error "缺少 --backup-dir 参数值"
            BACKUP_DIR="$2"
            shift 2
            ;;
        --container)
            [ $# -ge 2 ] || emit_error "缺少 --container 参数值"
            DB_CONTAINER="$2"
            shift 2
            ;;
        --db-user)
            [ $# -ge 2 ] || emit_error "缺少 --db-user 参数值"
            DB_USER="$2"
            shift 2
            ;;
        --db-name)
            [ $# -ge 2 ] || emit_error "缺少 --db-name 参数值"
            DB_NAME="$2"
            shift 2
            ;;
        --source)
            [ $# -ge 2 ] || emit_error "缺少 --source 参数值"
            BACKUP_SOURCE="$2"
            shift 2
            ;;
        --pin)
            PINNED=1
            shift
            ;;
        --tag)
            [ $# -ge 2 ] || emit_error "缺少 --tag 参数值"
            BACKUP_TAG="$2"
            shift 2
            ;;
        --keep-daily)
            [ $# -ge 2 ] || emit_error "缺少 --keep-daily 参数值"
            BACKUP_KEEP_DAILY="$2"
            shift 2
            ;;
        --keep-weekly)
            [ $# -ge 2 ] || emit_error "缺少 --keep-weekly 参数值"
            BACKUP_KEEP_WEEKLY="$2"
            shift 2
            ;;
        --keep-monthly)
            [ $# -ge 2 ] || emit_error "缺少 --keep-monthly 参数值"
            BACKUP_KEEP_MONTHLY="$2"
            shift 2
            ;;
        --keep-days)
            [ $# -ge 2 ] || emit_error "缺少 --keep-days 参数值"
            BACKUP_KEEP_DAYS="$2"
            shift 2
            ;;
        --keep-count)
            [ $# -ge 2 ] || emit_error "缺少 --keep-count 参数值"
            BACKUP_KEEP_COUNT="$2"
            shift 2
            ;;
        --status-file)
            [ $# -ge 2 ] || emit_error "缺少 --status-file 参数值"
            BACKUP_STATUS_FILE="$2"
            shift 2
            ;;
        --alert-hook)
            [ $# -ge 2 ] || emit_error "缺少 --alert-hook 参数值"
            BACKUP_ALERT_HOOK="$2"
            shift 2
            ;;
        --include-grafana-db)
            INCLUDE_GRAFANA_DB=1
            shift
            ;;
        --lock-held)
            LOCK_HELD=1
            shift
            ;;
        --config)
            [ $# -ge 2 ] || emit_error "缺少 --config 参数值"
            CONFIG_FILE="$2"
            load_safe_env "$CONFIG_FILE"
            shift 2
            ;;
        --non-interactive)
            NON_INTERACTIVE=1
            shift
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
            emit_error "不支持的参数: $1"
            ;;
    esac
done

case "$BACKUP_SOURCE" in
    auto|manual) ;;
    *) emit_error "BACKUP_SOURCE 仅支持 auto 或 manual: $BACKUP_SOURCE" ;;
esac
if [ -n "$BACKUP_TAG" ]; then
    printf '%s' "$BACKUP_TAG" | grep -Eq '^[A-Za-z0-9._-]+$' || emit_error "BACKUP_TAG 含非法字符: $BACKUP_TAG"
fi

validate_positive_int "$BACKUP_KEEP_DAYS" || emit_error "BACKUP_KEEP_DAYS 必须为非负整数"
validate_positive_int "$BACKUP_KEEP_COUNT" || emit_error "BACKUP_KEEP_COUNT 必须为非负整数"
validate_positive_int "$BACKUP_KEEP_DAILY" || emit_error "BACKUP_KEEP_DAILY 必须为非负整数"
validate_positive_int "$BACKUP_KEEP_WEEKLY" || emit_error "BACKUP_KEEP_WEEKLY 必须为非负整数"
validate_positive_int "$BACKUP_KEEP_MONTHLY" || emit_error "BACKUP_KEEP_MONTHLY 必须为非负整数"
validate_positive_int "$MIN_FREE_MB" || emit_error "MIN_FREE_MB 必须为非负整数"

# 手动与定时任务共用互斥锁，防止并发备份损坏归档
if [ "$LOCK_HELD" -eq 0 ]; then
    if ! tm_acquire_lock "backup"; then
        emit_error "已有备份或升级任务正在执行中，请等待其完成后再试（互斥锁保护）" "BACKUP_LOCKED"
    fi
fi

# 禁止备份目录落在 Web 根目录
case "$BACKUP_DIR" in
    /www|/www/*|*/www|*/www/*)
        emit_error "安全拦截：备份目录禁止设置在 Web 目录 ($BACKUP_DIR)"
        ;;
esac

command -v docker >/dev/null 2>&1 || emit_error "未找到 docker 命令" "DOCKER_MISSING"

DB_CONTAINER="$(detect_db_container || true)"
[ -n "$DB_CONTAINER" ] || emit_error "未检测到运行中的 PostgreSQL 容器，请用 --container 指定" "DB_CONTAINER_NOT_FOUND"

running="$(docker inspect -f '{{.State.Running}}' "$DB_CONTAINER" 2>/dev/null || echo false)"
[ "$running" = "true" ] || emit_error "数据库容器 $DB_CONTAINER 未处于运行状态" "DB_CONTAINER_STOPPED"

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

# 校验解析后的真实路径也不在 /www 下
real_backup_dir="$(cd "$BACKUP_DIR" && pwd -P)"
case "$real_backup_dir" in
    /www|/www/*)
        emit_error "安全拦截：备份目录真实路径位于 Web 目录 ($real_backup_dir)"
        ;;
esac

# 检查磁盘剩余空间（MB）
free_mb="$(df -Pm "$real_backup_dir" 2>/dev/null | awk 'NR==2 {print $4}')"
if validate_positive_int "${free_mb:-}"; then
    if [ "$free_mb" -lt "$MIN_FREE_MB" ]; then
        emit_error "备份目录所在磁盘可用空间不足：仅剩 ${free_mb}MB，要求至少 ${MIN_FREE_MB}MB" "DISK_LOW"
    fi
fi

start_ts="$(date +%s)"
timestamp="$(date '+%Y%m%d_%H%M%S')"
backup_file="${real_backup_dir}/teslamate_${timestamp}.dump"
CURRENT_BACKUP_NAME="$(basename "$backup_file")"
tmp_file="${backup_file}.tmp"
sha_file="${backup_file}.sha256"
meta_file="${backup_file}.meta"

cleanup_tmp() {
    rm -f "$tmp_file"
    if [ "$LOCK_HELD" -eq 0 ]; then
        tm_release_lock
    fi
}
trap cleanup_tmp EXIT

umask 077

if [ "$JSON_OUTPUT" -eq 0 ]; then
    printf '[INFO] 开始逻辑备份: 容器=%s, 数据库=%s, 来源=%s, 锁定=%s, 目标=%s\n' \
        "$DB_CONTAINER" "$DB_NAME" "$BACKUP_SOURCE" "$PINNED" "$backup_file"
fi

if ! docker exec "$DB_CONTAINER" pg_dump -U "$DB_USER" -Fc --no-owner --no-acl "$DB_NAME" > "$tmp_file"; then
    emit_error "pg_dump 执行失败，请检查容器名、数据库用户名与库名" "PG_DUMP_FAILED" "failed"
fi

[ -s "$tmp_file" ] || emit_error "生成的备份文件为空" "PG_DUMP_EMPTY" "failed"

# 使用 pg_restore -l 无损验真备份归档可读，且包含核心表
toc_output="$(docker exec -i "$DB_CONTAINER" pg_restore -l < "$tmp_file" 2>/dev/null || true)"
[ -n "$toc_output" ] || emit_error "备份文件无损验真失败：pg_restore -l 无法解析归档目录" "PG_RESTORE_VERIFY_FAILED" "failed"

missing_tables=""
for tbl in positions drives charges states; do
    if ! printf '%s\n' "$toc_output" | grep -q "TABLE DATA public ${tbl} "; then
        # 兼容部分 Postgres 版本输出格式差异，回退匹配表名
        if ! printf '%s\n' "$toc_output" | grep -q "TABLE public ${tbl} "; then
            missing_tables="${missing_tables} ${tbl}"
        fi
    fi
done
if [ -n "$missing_tables" ]; then
    emit_error "备份无损验真异常（pg_restore -l）：未在归档目录中找到核心表:${missing_tables}" "PG_RESTORE_VERIFY_FAILED" "failed"
fi

mv "$tmp_file" "$backup_file"
chmod 600 "$backup_file"

# 生成校验和（600 权限）
sha256_val="未知"
if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$backup_file" > "$sha_file"
    chmod 600 "$sha_file"
    sha256_val="$(awk '{print $1}' "$sha_file")"
fi

# 记录元数据与核心表行数到 .meta 文件（600 权限，含 source/pinned/tag/verified）
pg_ver="$(docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc "SHOW server_version;" 2>/dev/null | tr -d ' \r' || echo '未知')"
stats_sql="SELECT 'positions', count(*), COALESCE(to_char(max(date), 'YYYY-MM-DD HH24:MI:SS TZ'), '无记录') FROM positions
UNION ALL SELECT 'drives', count(*), COALESCE(to_char(max(start_date), 'YYYY-MM-DD HH24:MI:SS TZ'), '无记录') FROM drives
UNION ALL SELECT 'charges', count(*), COALESCE(to_char(max(date), 'YYYY-MM-DD HH24:MI:SS TZ'), '无记录') FROM charges
UNION ALL SELECT 'states', count(*), COALESCE(to_char(max(start_date), 'YYYY-MM-DD HH24:MI:SS TZ'), '无记录') FROM states;"
table_stats="$(docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tA -F '|' -c "$stats_sql" 2>/dev/null || true)"

{
    printf 'backup_file=%s\n' "$backup_file"
    printf 'created_at=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'source=%s\n' "$BACKUP_SOURCE"
    printf 'pinned=%s\n' "$PINNED"
    [ -n "$BACKUP_TAG" ] && printf 'tag=%s\n' "$BACKUP_TAG"
    printf 'verified=ok\n'
    printf 'db_container=%s\n' "$DB_CONTAINER"
    printf 'db_name=%s\n' "$DB_NAME"
    printf 'postgres_version=%s\n' "${pg_ver:-未知}"
    printf 'sha256=%s\n' "$sha256_val"
    printf '%s\n' "---table_stats---"
    printf '%s\n' "${table_stats:-未知}"
} > "$meta_file"
chmod 600 "$meta_file"

# 可选：Grafana 配置库一致性快照（严禁直接 cp 热拷 grafana.db）
grafana_db_backup="未启用"
if [ "$INCLUDE_GRAFANA_DB" -eq 1 ]; then
    gf_c="$GF_CONTAINER"
    if [ -z "$gf_c" ]; then
        for cand in teslamate-grafana teslamate-grafana-1 teslamate_grafana_1 grafana; do
            if docker inspect "$cand" >/dev/null 2>&1; then
                gf_c="$cand"
                break
            fi
        done
    fi
    if [ -z "$gf_c" ]; then
        emit_error "无法备份 grafana.db：未找到 Grafana 容器"
    fi
    if ! docker exec "$gf_c" sh -c 'command -v sqlite3 >/dev/null 2>&1'; then
        emit_error "拒绝热拷 grafana.db：容器 $gf_c 内未安装 sqlite3，无法执行一致的 .backup 在线快照"
    fi
    gf_tmp_in_container="/tmp/grafana_consistent_${timestamp}.db"
    gf_out_file="${real_backup_dir}/grafana_${timestamp}.db"
    if ! docker exec "$gf_c" sqlite3 /var/lib/grafana/grafana.db ".backup '${gf_tmp_in_container}'"; then
        emit_error "grafana.db 一致性快照失败（sqlite3 .backup 返回错误）"
    fi
    if ! docker cp "${gf_c}:${gf_tmp_in_container}" "$gf_out_file"; then
        docker exec "$gf_c" rm -f "$gf_tmp_in_container" 2>/dev/null || true
        emit_error "导出 grafana.db 一致性快照失败"
    fi
    docker exec "$gf_c" rm -f "$gf_tmp_in_container" 2>/dev/null || true
    chmod 600 "$gf_out_file"
    grafana_db_backup="$gf_out_file"
fi

# 7日 + 4周 + 3月安全保留清理（统一委托 backup-manage.sh --prune；只删未锁定 auto，三件套原子删）
pruned_count=0
if [ $((BACKUP_KEEP_DAILY + BACKUP_KEEP_WEEKLY + BACKUP_KEEP_MONTHLY)) -gt 0 ] && [ -f "${SCRIPT_DIR}/backup-manage.sh" ]; then
    prune_out="$(sh "${SCRIPT_DIR}/backup-manage.sh" --prune --lock-held \
        --backup-dir "$real_backup_dir" \
        --keep-daily "$BACKUP_KEEP_DAILY" \
        --keep-weekly "$BACKUP_KEEP_WEEKLY" \
        --keep-monthly "$BACKUP_KEEP_MONTHLY" \
        --json 2>/dev/null || true)"
    p_cnt="$(printf '%s' "$prune_out" | sed -n 's/.*"delete_count"[[:space:]]*:[[:space:]]*\([0-9]*\).*/\1/p' | head -n 1)"
    validate_positive_int "${p_cnt:-}" && pruned_count="$p_cnt"
fi

end_ts="$(date +%s)"
duration="$((end_ts - start_ts))"
size_bytes="$(wc -c < "$backup_file" | tr -d ' ')"
checked_at="$(date '+%Y-%m-%d %H:%M:%S')"

write_backup_status "ok" "BACKUP_OK" "ok" "$CURRENT_BACKUP_NAME" "逻辑备份完成并通过 pg_restore -l 无损验真"

if [ "$JSON_OUTPUT" -eq 1 ]; then
    printf '{"ok":true,"file":"%s","size_bytes":%s,"sha256":"%s","postgres_version":"%s","source":"%s","pinned":%s,"tag":"%s","verified":"ok","pruned_count":%s,"duration_sec":%s,"checked_at":"%s","encryption_key_notice":"请务必单独离线备份 ENCRYPTION_KEY，数据库备份不包含该密钥。"}\n' \
        "$(json_escape "$backup_file")" \
        "${size_bytes:-0}" \
        "$(json_escape "$sha256_val")" \
        "$(json_escape "${pg_ver:-未知}")" \
        "$(json_escape "$BACKUP_SOURCE")" \
        "$([ "$PINNED" -eq 1 ] && echo true || echo false)" \
        "$(json_escape "$BACKUP_TAG")" \
        "$pruned_count" \
        "$duration" \
        "$checked_at"
else
    printf '[OK] 逻辑备份完成并已通过 pg_restore -l 无损验真（权限 600）\n'
    printf '  文件: %s (%s bytes)\n' "$backup_file" "$size_bytes"
    printf '  来源: %s | 锁定: %s%s\n' "$BACKUP_SOURCE" "$([ "$PINNED" -eq 1 ] && echo 是 || echo 否)" "${BACKUP_TAG:+ | 标签: $BACKUP_TAG}"
    printf '  SHA256: %s\n' "$sha256_val"
    printf '  PostgreSQL 版本: %s\n' "${pg_ver:-未知}"
    printf '  保留清理: 本次按 7日/4周/3月策略清理 %s 份过期自动备份\n' "$pruned_count"
    printf '  耗时: %s 秒 | 完成时间: %s\n' "$duration" "$checked_at"
    printf '  核心表快照:\n'
    if [ -n "$table_stats" ]; then
        printf '%s\n' "$table_stats" | sed 's/^/    /'
    else
        printf '    未知\n'
    fi
    printf '\n[重要提醒] 数据库逻辑备份不包含 ENCRYPTION_KEY！请务必单独妥善备份 .env 中的 ENCRYPTION_KEY。\n'
fi

# 防止未使用的变量警告（供外部调用兼容）
: "$NON_INTERACTIVE" "$grafana_db_backup" "$BACKUP_KEEP_DAYS" "$BACKUP_KEEP_COUNT"
