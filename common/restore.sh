#!/bin/sh
# TeslaMate PostgreSQL 逻辑备份独立恢复脚本（pg_restore）
# 破坏性操作：强制终端多重确认 + 恢复前自动安全快照 + 恢复后核对核心表与 /health_check

set -eu

CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
BACKUP_FILE=""
DB_CONTAINER="${DB_CONTAINER:-}"
TESLAMATE_CONTAINER="${TESLAMATE_CONTAINER:-}"
DB_USER="${DB_USER:-teslamate}"
DB_NAME="${DB_NAME:-teslamate}"
LAN_IP="${LAN_IP:-127.0.0.1}"
TESLAMATE_PORT="${TESLAMATE_PORT:-4000}"
SKIP_PRE_BACKUP=0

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
            DB_CONTAINER) [ -n "$val" ] && DB_CONTAINER="$val" ;;
            TESLAMATE_CONTAINER) [ -n "$val" ] && TESLAMATE_CONTAINER="$val" ;;
            DB_USER|DATABASE_USER) [ -n "$val" ] && DB_USER="$val" ;;
            DB_NAME|DATABASE_NAME) [ -n "$val" ] && DB_NAME="$val" ;;
            LAN_IP) [ -n "$val" ] && LAN_IP="$val" ;;
            TESLAMATE_PORT) [ -n "$val" ] && TESLAMATE_PORT="$val" ;;
        esac
    done < "$file"
}

usage() {
    cat <<'EOF'
用法: restore.sh --file <备份.dump文件> [选项]

说明:
  本脚本会覆盖目标数据库中的现有数据，属于破坏性操作，必须在交互式终端中经过多重确认后执行。
  默认在恢复前会先调用 backup.sh 生成一份安全快照，防止误操作导致不可逆损失。

选项:
  --file <路径>              必填，由 backup.sh 生成的 .dump 逻辑备份文件
  --container <容器名>       指定 PostgreSQL 容器名
  --tm-container <容器名>    指定 TeslaMate 容器名（恢复期间将暂停写入）
  --db-user <用户名>         指定数据库用户（默认 teslamate）
  --db-name <库名>           指定数据库名（默认 teslamate）
  --config <路径>            指定配置文件（默认 /etc/teslamate-onekey/onekey.env）
  --skip-pre-backup          跳过恢复前安全快照（不推荐）
  -h, --help                 显示帮助
EOF
}

die() {
    printf '[ERROR] %s\n' "$1" >&2
    exit 1
}

detect_container() {
    kind="$1"
    if [ "$kind" = "db" ]; then
        for cand in teslamate-database teslamate-database-1 teslamate_database_1 database; do
            docker inspect "$cand" >/dev/null 2>&1 && { printf '%s' "$cand"; return 0; }
        done
        docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /^postgres(:|$)/ {print $1; exit}'
    else
        for cand in teslamate teslamate-teslamate-1 teslamate_teslamate_1; do
            docker inspect "$cand" >/dev/null 2>&1 && { printf '%s' "$cand"; return 0; }
        done
        docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /teslamate\/teslamate/ {print $1; exit}'
    fi
}

load_safe_env "$CONFIG_FILE"

while [ $# -gt 0 ]; do
    case "$1" in
        --file)
            [ $# -ge 2 ] || die "缺少 --file 参数值"
            BACKUP_FILE="$2"
            shift 2
            ;;
        --container)
            [ $# -ge 2 ] || die "缺少 --container 参数值"
            DB_CONTAINER="$2"
            shift 2
            ;;
        --tm-container)
            [ $# -ge 2 ] || die "缺少 --tm-container 参数值"
            TESLAMATE_CONTAINER="$2"
            shift 2
            ;;
        --db-user)
            [ $# -ge 2 ] || die "缺少 --db-user 参数值"
            DB_USER="$2"
            shift 2
            ;;
        --db-name)
            [ $# -ge 2 ] || die "缺少 --db-name 参数值"
            DB_NAME="$2"
            shift 2
            ;;
        --config)
            [ $# -ge 2 ] || die "缺少 --config 参数值"
            CONFIG_FILE="$2"
            load_safe_env "$CONFIG_FILE"
            shift 2
            ;;
        --skip-pre-backup)
            SKIP_PRE_BACKUP=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "不支持的参数: $1"
            ;;
    esac
done

[ -n "$BACKUP_FILE" ] || { usage; die "必须通过 --file 指定备份文件"; }
[ -f "$BACKUP_FILE" ] || die "备份文件不存在: $BACKUP_FILE"
[ -s "$BACKUP_FILE" ] || die "备份文件为空: $BACKUP_FILE"
[ -t 0 ] || die "安全拦截：restore.sh 必须在交互式终端中运行并完成多重确认"

command -v docker >/dev/null 2>&1 || die "未找到 docker 命令"

[ -n "$DB_CONTAINER" ] || DB_CONTAINER="$(detect_container db || true)"
[ -n "$DB_CONTAINER" ] || die "未检测到 PostgreSQL 容器，请使用 --container 指定"

[ -n "$TESLAMATE_CONTAINER" ] || TESLAMATE_CONTAINER="$(detect_container tm || true)"

running="$(docker inspect -f '{{.State.Running}}' "$DB_CONTAINER" 2>/dev/null || echo false)"
[ "$running" = "true" ] || die "数据库容器 $DB_CONTAINER 未运行，请先启动数据库容器"

# 1. 校验备份文件 SHA256（如存在 companion .sha256）
sha_file="${BACKUP_FILE}.sha256"
if [ -f "$sha_file" ] && command -v sha256sum >/dev/null 2>&1; then
    printf '[INFO] 正在校验 SHA256: %s\n' "$sha_file"
    expected_sha="$(awk '{print $1}' "$sha_file")"
    actual_sha="$(sha256sum "$BACKUP_FILE" | awk '{print $1}')"
    [ "$expected_sha" = "$actual_sha" ] || die "SHA256 校验不匹配！备份文件可能已损坏。"
    printf '[OK] SHA256 校验通过\n'
else
    printf '[WARN] 未找到 .sha256 文件或系统无 sha256sum，跳过哈希校验\n'
fi

# 2. 使用 pg_restore --list 预检归档合法性
printf '[INFO] 正在使用 pg_restore --list 验证备份归档...\n'
if ! docker exec -i "$DB_CONTAINER" pg_restore --list < "$BACKUP_FILE" >/dev/null 2>&1; then
    die "备份文件无法通过 pg_restore --list 验证，已中止恢复"
fi
printf '[OK] 备份归档结构正常\n'

size_bytes="$(wc -c < "$BACKUP_FILE" | tr -d ' ')"
printf '\n================ 破坏性恢复确认 ================\n'
printf '备份文件:       %s (%s bytes)\n' "$BACKUP_FILE" "$size_bytes"
printf '数据库容器:     %s\n' "$DB_CONTAINER"
printf '目标数据库:     %s (用户: %s)\n' "$DB_NAME" "$DB_USER"
printf 'TeslaMate容器:  %s\n' "${TESLAMATE_CONTAINER:-未检测到（请手动确保写入已停止）}"
if [ -f "${BACKUP_FILE}.meta" ]; then
    printf '备份元数据:\n'
    sed 's/^/  /' "${BACKUP_FILE}.meta"
fi
printf '================================================\n'
printf '警告：此操作将清空并覆盖目标数据库 %s 的现有数据！\n' "$DB_NAME"
printf '请确保当前 ENCRYPTION_KEY 与该备份生成时一致，否则令牌无法解密。\n\n'

# 多重确认第 1 关
printf '第 1 次确认：如确认继续并暂停 TeslaMate 写入，请输入大写的 YES: '
IFS= read -r confirm1
[ "$confirm1" = "YES" ] || die "用户取消恢复（第 1 次确认未通过）"

# 多重确认第 2 关
printf '第 2 次确认：请输入要被覆盖的目标数据库名 (%s): ' "$DB_NAME"
IFS= read -r confirm2
[ "$confirm2" = "$DB_NAME" ] || die "用户取消恢复（输入的数据库名不匹配）"

# 恢复前安全快照
if [ "$SKIP_PRE_BACKUP" -eq 0 ] && [ -f "${SCRIPT_DIR}/backup.sh" ]; then
    printf '\n[INFO] 正在生成恢复前安全快照...\n'
    sh "${SCRIPT_DIR}/backup.sh" --container "$DB_CONTAINER" --db-user "$DB_USER" --db-name "$DB_NAME" --non-interactive
fi

tm_was_running=0
if [ -n "$TESLAMATE_CONTAINER" ]; then
    tm_state="$(docker inspect -f '{{.State.Running}}' "$TESLAMATE_CONTAINER" 2>/dev/null || echo false)"
    if [ "$tm_state" = "true" ]; then
        tm_was_running=1
        printf '[INFO] 正在停止 TeslaMate 容器 (%s) 以防止并发写入...\n' "$TESLAMATE_CONTAINER"
        docker stop "$TESLAMATE_CONTAINER" >/dev/null
    fi
fi

# 终止残留连接，避免 pg_restore --clean 卡锁
printf '[INFO] 正在断开目标数据库的残留会话...\n'
docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d postgres -c \
    "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${DB_NAME}' AND pid <> pg_backend_pid();" >/dev/null 2>&1 || true

printf '[INFO] 正在执行 pg_restore 还原数据（请勿中断）...\n'
if ! docker exec -i "$DB_CONTAINER" pg_restore \
    -U "$DB_USER" \
    -d "$DB_NAME" \
    --clean \
    --if-exists \
    --no-owner \
    --no-acl \
    --single-transaction \
    < "$BACKUP_FILE"; then
    printf '[ERROR] pg_restore 返回非零退出码！数据库可能已回滚到事务前状态。\n' >&2
    if [ "$tm_was_running" -eq 1 ]; then
        printf '[WARN] 为避免数据混乱，未自动重启 %s，请排查后再手动启动。\n' "$TESLAMATE_CONTAINER" >&2
    fi
    exit 1
fi
printf '[OK] pg_restore 执行完成\n'

if [ "$tm_was_running" -eq 1 ]; then
    printf '[INFO] 正在重新启动 TeslaMate 容器 (%s)...\n' "$TESLAMATE_CONTAINER"
    docker start "$TESLAMATE_CONTAINER" >/dev/null
    sleep 5
fi

# 恢复后核对：positions / drives / charges / states 行数与最新时间戳
printf '\n[INFO] 恢复后核心表核对（行数 | 最新时间戳）:\n'
verify_sql="SELECT 'positions' AS tbl, count(*) AS rows, COALESCE(to_char(max(date), 'YYYY-MM-DD HH24:MI:SS TZ'), '无记录') AS latest FROM positions
UNION ALL SELECT 'drives', count(*), COALESCE(to_char(max(start_date), 'YYYY-MM-DD HH24:MI:SS TZ'), '无记录') FROM drives
UNION ALL SELECT 'charges', count(*), COALESCE(to_char(max(date), 'YYYY-MM-DD HH24:MI:SS TZ'), '无记录') FROM charges
UNION ALL SELECT 'states', count(*), COALESCE(to_char(max(start_date), 'YYYY-MM-DD HH24:MI:SS TZ'), '无记录') FROM states;"
docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -c "$verify_sql" || printf '[WARN] 核心表核对查询失败，请手动检查\n'

# 恢复后 /health_check 探测
printf '\n[INFO] 探测 TeslaMate /health_check...\n'
health_ok=0
if command -v curl >/dev/null 2>&1; then
    if curl -fsS --max-time 10 "http://${LAN_IP}:${TESLAMATE_PORT}/health_check" >/dev/null 2>&1; then
        health_ok=1
    fi
elif command -v wget >/dev/null 2>&1; then
    if wget -qO- -T 10 "http://${LAN_IP}:${TESLAMATE_PORT}/health_check" >/dev/null 2>&1; then
        health_ok=1
    fi
fi

if [ "$health_ok" -eq 1 ]; then
    printf '[OK] http://%s:%s/health_check 响应正常\n' "$LAN_IP" "$TESLAMATE_PORT"
else
    printf '[WARN] 暂未从 http://%s:%s/health_check 收到 200 响应（容器可能仍在启动中，请稍候 10 秒再查日志）\n' "$LAN_IP" "$TESLAMATE_PORT"
fi

printf '\n[DONE] 恢复流程结束（时间: %s）\n' "$(date '+%Y-%m-%d %H:%M:%S')"
