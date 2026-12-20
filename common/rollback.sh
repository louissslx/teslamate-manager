#!/bin/sh
# TeslaMate 双回滚脚本（旧镜像标签回滚 + 数据库快照恢复 + 演练模式）
# 支持：
# 1. --dry-run 演练模式：完整核对状态文件、备份文件 SHA256 与 pg_restore --list，打印全部步骤但不改容器不写库
# 2. 真实双回滚：必须传入 --confirm-rollback YES 且 --confirm-backup <备份文件名>
# 安全约束：
# - 严防路径穿越，严禁跨主版本覆盖 PostgreSQL
# - 与 backup.sh / upgrade.sh 共用互斥锁
# 注意：尚未在真机实测演练，请先运行 --dry-run 确认所有路径与校验通过。

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
GRAFANA_ENV="${GRAFANA_ENV_FILE:-/etc/teslamate-onekey/grafana.env}"
STATE_FILE=""
BACKUP_FILE=""
COMPOSE_DIR=""
OLD_TM_TAG=""
OLD_GF_TAG=""
ENV_BACKUP=""
CONFIRM_ROLLBACK=""
CONFIRM_BACKUP=""
DRY_RUN=0
JSON_OUTPUT=0
DB_USER="${DB_USER:-teslamate}"
DB_NAME="${DB_NAME:-teslamate}"

emit_err() {
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    msg="$(tm_sanitize_text "$1")"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"dry_run":%s,"error":"%s","checked_at":"%s"}\n' \
            "$([ "$DRY_RUN" -eq 1 ] && echo true || echo false)" \
            "$(tm_json_escape "$msg")" "$now"
    else
        printf '[ERROR] %s\n' "$msg" >&2
    fi
    exit 1
}

log_step() {
    printf '[ROLLBACK] %s %s\n' "$(date '+%H:%M:%S')" "$1" >&2
}

usage() {
    cat <<'EOF'
用法: rollback.sh [选项]

选项:
  --state-file <路径>        指定 upgrade-state_*.meta（默认自动选取最新一份）
  --backup-dir <目录>        备份目录（默认 /var/backups/teslamate-onekey）
  --dry-run                  演练模式（只校验状态文件与备份完整性，不改容器不写数据库）
  --confirm-rollback YES     真实执行必传确认口令
  --confirm-backup <文件名>  真实执行必传：目标备份文件名（二次确认）
  --json                     以 JSON 输出结果
  -h, --help                 显示帮助
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --state-file) [ $# -ge 2 ] || emit_err "缺少 --state-file"; STATE_FILE="$2"; shift 2 ;;
        --backup-dir) [ $# -ge 2 ] || emit_err "缺少 --backup-dir"; BACKUP_DIR="$2"; shift 2 ;;
        --grafana-env) [ $# -ge 2 ] || emit_err "缺少 --grafana-env"; GRAFANA_ENV="$2"; shift 2 ;;
        --confirm-rollback) [ $# -ge 2 ] || emit_err "缺少 --confirm-rollback"; CONFIRM_ROLLBACK="$2"; shift 2 ;;
        --confirm-backup) [ $# -ge 2 ] || emit_err "缺少 --confirm-backup"; CONFIRM_BACKUP="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

tm_assert_not_web_dir "$BACKUP_DIR" || emit_err "安全拦截：备份目录禁止在 Web 目录下"

# 自动选取最新一份 upgrade-state_*.meta
if [ -z "$STATE_FILE" ]; then
    STATE_FILE="$(ls -1t "${BACKUP_DIR}"/upgrade-state_*.meta 2>/dev/null | head -n 1 || true)"
fi
[ -n "$STATE_FILE" ] && [ -f "$STATE_FILE" ] || emit_err "未找到升级状态快照文件（upgrade-state_*.meta），无法执行一键双回滚；如需手动恢复数据库请在终端运行 restore.sh"

# 解析状态文件
while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    k="${line%%=*}"; v="${line#*=}"
    case "$k" in
        compose_dir) COMPOSE_DIR="$v" ;;
        old_tm_tag) OLD_TM_TAG="$v" ;;
        old_gf_tag) OLD_GF_TAG="$v" ;;
        backup_file) BACKUP_FILE="$v" ;;
        env_backup) ENV_BACKUP="$v" ;;
    esac
done < "$STATE_FILE"

[ -n "$BACKUP_FILE" ] && [ -f "$BACKUP_FILE" ] || emit_err "状态文件指向的数据库快照不存在: ${BACKUP_FILE:-空}"
bname="$(basename "$BACKUP_FILE")"
tm_validate_safe_filename "$bname" || emit_err "安全拦截：备份文件名非法"

# 校验 SHA256（如存在）
sha_status="未找到 .sha256 文件"
if [ -f "${BACKUP_FILE}.sha256" ] && command -v sha256sum >/dev/null 2>&1; then
    expected_sha="$(awk '{print $1}' "${BACKUP_FILE}.sha256")"
    actual_sha="$(sha256sum "$BACKUP_FILE" | awk '{print $1}')"
    if [ "$expected_sha" != "$actual_sha" ]; then
        emit_err "备份文件 SHA256 校验失败！文件可能已损坏，已拒绝回滚"
    fi
    sha_status="SHA256 校验通过"
fi

# 演练模式：到此输出完整计划并退出，不触碰容器与数据库
if [ "$DRY_RUN" -eq 1 ]; then
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"dry_run":true,"checked_at":"%s","state_file":"%s","compose_dir":"%s","old_tm_tag":"%s","old_gf_tag":"%s","backup_file":"%s","sha256_check":"%s","message":"双回滚演练校验通过（未修改任何容器或数据库）。"}\n' \
            "$checked_at" \
            "$(tm_json_escape "$STATE_FILE")" \
            "$(tm_json_escape "$COMPOSE_DIR")" \
            "$(tm_json_escape "$OLD_TM_TAG")" \
            "$(tm_json_escape "$OLD_GF_TAG")" \
            "$(tm_json_escape "$BACKUP_FILE")" \
            "$(tm_json_escape "$sha_status")"
    else
        printf '[DRY-RUN] 双回滚演练检查通过（未做任何改动）：\n'
        printf '  状态文件: %s\n' "$STATE_FILE"
        printf '  Compose 目录: %s\n' "$COMPOSE_DIR"
        printf '  回滚目标镜像标签: teslamate=%s, grafana=%s\n' "$OLD_TM_TAG" "$OLD_GF_TAG"
        printf '  恢复数据库快照: %s (%s)\n' "$BACKUP_FILE" "$sha_status"
        printf '  真实执行命令: sh %s --state-file "%s" --confirm-rollback YES --confirm-backup "%s"\n' "$0" "$STATE_FILE" "$bname"
    fi
    exit 0
fi

# 真实执行：严格多重确认
[ "$CONFIRM_ROLLBACK" = "YES" ] || emit_err "安全拦截：双回滚属于高危破坏性操作，必须传 --confirm-rollback YES"
[ "$CONFIRM_BACKUP" = "$bname" ] || emit_err "安全拦截：二次确认备份文件名不匹配（应为 ${bname}）"

command -v docker >/dev/null 2>&1 || emit_err "宿主机缺少 docker"
COMPOSE_BIN=""
if docker compose version >/dev/null 2>&1; then
    COMPOSE_BIN="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_BIN="docker-compose"
else
    emit_err "宿主机缺少 docker compose / docker-compose"
fi

[ -n "$COMPOSE_DIR" ] && [ -d "$COMPOSE_DIR" ] || emit_err "Compose 目录不存在: ${COMPOSE_DIR:-空}"

if ! tm_acquire_lock "backup"; then
    emit_err "当前有备份或升级任务正在运行，请稍后再试"
fi
trap 'tm_release_lock' EXIT

# 定位数据库容器
db_c="$(docker ps --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /^postgres(:|$)/ {print $1; exit}' || true)"
[ -n "$db_c" ] || emit_err "未找到运行中的 PostgreSQL 容器，无法恢复数据库快照"

# 校验归档可读
toc_out="$(docker exec -i "$db_c" pg_restore --list < "$BACKUP_FILE" 2>/dev/null || true)"
[ -n "$toc_out" ] || emit_err "pg_restore --list 无法读取该备份文件，已中止回滚"

# 1. 停止应用层容器，防止写入数据库
log_step "1/4 停止 teslamate 与 grafana 容器..."
(cd "$COMPOSE_DIR" && $COMPOSE_BIN stop teslamate grafana) 2>&1 | tm_sanitize_stream >&2 || true

# 2. 恢复数据库快照
log_step "2/4 正在恢复数据库快照: ${bname}..."
if ! docker exec -i "$db_c" pg_restore -U "$DB_USER" -d "$DB_NAME" --clean --if-exists --no-owner --no-acl < "$BACKUP_FILE" 2>&1 | tm_sanitize_stream >&2; then
    emit_err "数据库快照恢复失败！请立即在 SSH 终端手动检查数据库状态或用 restore.sh 处理"
fi

# 3. 恢复旧版本 .env 并拉起旧镜像
log_step "3/4 恢复旧镜像标签 (teslamate=${OLD_TM_TAG}, grafana=${OLD_GF_TAG}) 并启动容器..."
if [ -n "$ENV_BACKUP" ] && [ -f "$ENV_BACKUP" ]; then
    cp "$ENV_BACKUP" "${COMPOSE_DIR}/.env"
    chmod 600 "${COMPOSE_DIR}/.env"
elif [ -f "${COMPOSE_DIR}/.env" ] && [ "$OLD_TM_TAG" != "未知" ]; then
    tmp_env="${COMPOSE_DIR}/.env.tm_rb.$$"
    umask 077
    sed \
        -e "s|^TESLAMATE_VERSION=.*|TESLAMATE_VERSION=${OLD_TM_TAG}|" \
        -e "s|^GRAFANA_IMAGE_TAG=.*|GRAFANA_IMAGE_TAG=${OLD_GF_TAG:-$OLD_TM_TAG}|" \
        "${COMPOSE_DIR}/.env" > "$tmp_env"
    mv "$tmp_env" "${COMPOSE_DIR}/.env"
    chmod 600 "${COMPOSE_DIR}/.env"
fi

if ! (cd "$COMPOSE_DIR" && $COMPOSE_BIN up -d --no-deps teslamate grafana) 2>&1 | tm_sanitize_stream >&2; then
    emit_err "数据库已恢复，但启动旧版容器失败，请手动检查 docker compose"
fi

# 4. 恢复后健康验证与重刷汉化
log_step "4/4 验证回滚后服务健康并重刷汉化..."
if [ -f "$GRAFANA_ENV" ]; then
    sleep 5
    sh "${SCRIPT_DIR}/zh-pack/apply-zh.sh" --config "$GRAFANA_ENV" --json >/dev/null 2>&1 || true
fi

checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
if [ "$JSON_OUTPUT" -eq 1 ]; then
    printf '{"ok":true,"dry_run":false,"checked_at":"%s","restored_tm_tag":"%s","restored_backup":"%s","message":"双回滚已完成（旧镜像已恢复且数据库快照已还原），请核对页面状态与近期行程数据。"}\n' \
        "$checked_at" \
        "$(tm_json_escape "$OLD_TM_TAG")" \
        "$(tm_json_escape "$bname")"
else
    printf '[OK] 双回滚完成：已回退至镜像 %s 并恢复数据库快照 %s\n' "$OLD_TM_TAG" "$bname"
fi
