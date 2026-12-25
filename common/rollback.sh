#!/bin/sh
# TeslaMate 双回滚脚本（旧镜像标签回滚 + 数据库快照恢复 + 演练模式）
# 支持：
# 1. --dry-run 演练模式：完整核对状态文件、备份文件 SHA256 与 pg_restore --list，打印全部步骤但不改容器不写库
# 2. 真实双回滚：必须传入 --confirm-rollback YES 且 --confirm-backup <备份文件名>
# 安全约束：
# - 严防路径穿越，严禁跨主版本覆盖 PostgreSQL
# - 与 backup.sh / upgrade.sh 共用互斥锁
# 注意：双回滚演练（只检不改）已真机校验通过，真实双回滚尚未端到端实测，请先运行 --dry-run 确认所有路径与校验通过。

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
GRAFANA_ENV="${GRAFANA_ENV_FILE:-/etc/teslamate-onekey/grafana.env}"
STATE_FILE=""
BACKUP_FILE=""
COMPOSE_DIR=""
COMPOSE_FILE=""
OLD_TM_TAG=""
OLD_GF_TAG=""
ENV_BACKUP=""
COMPOSE_BACKUP=""
STATE_STAGE=""
ENV_EXISTED=""
ENV_PERM=""
COMPOSE_PERM=""
CONFIRM_ROLLBACK=""
CONFIRM_BACKUP=""
DRY_RUN=0
JSON_OUTPUT=0
DB_USER="${DB_USER:-teslamate}"
DB_NAME="${DB_NAME:-teslamate}"
ONEKEY_ENV="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"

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

# 解析状态文件（兼容 CRLF）
_cr="$(printf '\r')"
while IFS= read -r line || [ -n "$line" ]; do
    line="${line%"$_cr"}"
    case "$line" in ''|'#'*) continue ;; esac
    k="${line%%=*}"; v="${line#*=}"
    case "$k" in
        compose_dir) COMPOSE_DIR="$v" ;;
        compose_file) COMPOSE_FILE="$v" ;;
        old_tm_tag) OLD_TM_TAG="$v" ;;
        old_gf_tag) OLD_GF_TAG="$v" ;;
        backup_file) BACKUP_FILE="$v" ;;
        env_backup) ENV_BACKUP="$v" ;;
        compose_backup) COMPOSE_BACKUP="$v" ;;
        stage) STATE_STAGE="$v" ;;
        env_existed) ENV_EXISTED="$v" ;;
        env_perm) ENV_PERM="$v" ;;
        compose_perm) COMPOSE_PERM="$v" ;;
    esac
done < "$STATE_FILE"

# 未完成升级的 state（测活/预拉/改版阶段失败留下）拒绝回滚：现有服务根本没改版，
# 拿它回滚会白白恢复旧数据库快照。旧版 state 无 stage 字段，按正式记录兼容处理。
case "$STATE_FILE" in
    *.pending) emit_err "拒绝回滚：这是未完成升级的记录（${STATE_FILE}），升级当时未改版成功、现有服务未被改动，不应执行双回滚" ;;
esac
case "$STATE_STAGE" in
    prepared|pending|incomplete)
        emit_err "拒绝回滚：状态文件阶段为 ${STATE_STAGE}（未完成升级，改版未成功），现有服务未被改动，不应执行双回滚" ;;
esac

# 旧标签合法性：未知/非法一律拒绝，绝不报回滚成功
if [ -z "$OLD_TM_TAG" ] || [ "$OLD_TM_TAG" = "未知" ] || ! tm_validate_image_tag "$OLD_TM_TAG"; then
    emit_err "拒绝回滚：状态文件里旧 teslamate 标签未知或不合法，无法确认回滚目标版本。如需手动恢复数据库请在终端运行 restore.sh"
fi
if [ -z "$OLD_GF_TAG" ] || [ "$OLD_GF_TAG" = "未知" ]; then
    log_step "提示：旧 grafana 标签未知，按 teslamate 旧标签 ${OLD_TM_TAG} 回滚 grafana"
    OLD_GF_TAG="$OLD_TM_TAG"
elif ! tm_validate_image_tag "$OLD_GF_TAG"; then
    emit_err "拒绝回滚：状态文件里旧 grafana 标签不合法，无法确认回滚目标版本"
fi
# 权限字段只接受八进制数字，防 state 注入 chmod 参数
case "$ENV_PERM" in ''|*[!0-7]*) ENV_PERM="" ;; esac
case "$COMPOSE_PERM" in ''|*[!0-7]*) COMPOSE_PERM="" ;; esac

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

# --- 只读预检（演练与真实执行共用，全部只读：不改容器、不写数据库）---
# docker / compose 可用、compose 目录与文件、镜像写法、数据库容器、pg_restore --list 归档可读
command -v docker >/dev/null 2>&1 || emit_err "宿主机缺少 docker，无法回滚（演练也需 docker 校验归档）"
COMPOSE_BIN=""
if docker compose version >/dev/null 2>&1; then
    COMPOSE_BIN="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_BIN="docker-compose"
else
    emit_err "宿主机缺少 docker compose / docker-compose，无法回滚"
fi
compose_cmd() (
    cd "$COMPOSE_DIR" && $COMPOSE_BIN -f "$COMPOSE_FILE" "$@"
)

[ -n "$COMPOSE_DIR" ] && [ -d "$COMPOSE_DIR" ] || emit_err "Compose 目录不存在: ${COMPOSE_DIR:-空}"
if [ -z "$COMPOSE_FILE" ] || [ ! -f "$COMPOSE_FILE" ]; then
    COMPOSE_FILE=""
    [ -f "${COMPOSE_DIR}/docker-compose.yml" ] && COMPOSE_FILE="${COMPOSE_DIR}/docker-compose.yml"
    [ -z "$COMPOSE_FILE" ] && [ -f "${COMPOSE_DIR}/compose.yml" ] && COMPOSE_FILE="${COMPOSE_DIR}/compose.yml"
fi
[ -n "$COMPOSE_FILE" ] && [ -f "$COMPOSE_FILE" ] || emit_err "Compose 目录下未找到 docker-compose.yml 或 compose.yml，无法回滚"

# 自定义数据库用户/库名：先读 onekey.env，再读 compose .env（后者是应用实际连接配置，优先）。
# 只取白名单键、兼容 CRLF 与引号，绝不 source 执行配置文件内容（与 backup.sh/restore.sh 同口径）。
for _env_f in "$ONEKEY_ENV" "${COMPOSE_DIR}/.env"; do
    [ -f "$_env_f" ] || continue
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line="${_line%"$_cr"}"
        case "$_line" in ''|'#'*) continue ;; esac
        _k="${_line%%=*}"; _v="${_line#*=}"
        _v="${_v#\"}"; _v="${_v%\"}"; _v="${_v#\'}"; _v="${_v%\'}"
        case "$_k" in
            DB_USER|DATABASE_USER) [ -n "$_v" ] && DB_USER="$_v" ;;
            DB_NAME|DATABASE_NAME) [ -n "$_v" ] && DB_NAME="$_v" ;;
        esac
    done < "$_env_f"
done
# 库名/用户名会进 psql 断连 SQL 的字符串字面量：只允许安全标识符字符，防 .env 注入 SQL
case "$DB_USER" in ''|*[!A-Za-z0-9_.-]*) emit_err "拒绝回滚：数据库用户名含非法字符，请核对 onekey.env 与 compose .env 的 DATABASE_USER" ;; esac
case "$DB_NAME" in ''|*[!A-Za-z0-9_.-]*) emit_err "拒绝回滚：数据库名含非法字符，请核对 onekey.env 与 compose .env 的 DATABASE_NAME" ;; esac

# compose 原件备份可用时优先整体还原（最忠实）；不可用时必须靠改标签，提前只读核写法，
# 不支持的写法在动数据库之前就拒绝，避免恢复一半才发现改不了版
compose_backup_status="状态文件未记录 compose 原件备份，将按旧标签改写 compose/.env"
use_compose_backup=0
if [ -n "$COMPOSE_BACKUP" ]; then
    if [ -f "$COMPOSE_BACKUP" ]; then
        use_compose_backup=1
        compose_backup_status="将优先整体还原 compose 原件备份: ${COMPOSE_BACKUP}"
    else
        compose_backup_status="警告：状态文件记录的 compose 原件备份不存在（${COMPOSE_BACKUP}），将按旧标签改写 compose/.env"
        log_step "$compose_backup_status"
    fi
fi
if [ "$use_compose_backup" -eq 0 ]; then
    if ! tm_compose_check_image_form "$COMPOSE_FILE" teslamate \
       || ! tm_compose_check_image_form "$COMPOSE_FILE" grafana; then
        emit_err "拒绝回滚：当前 compose 镜像写法不受支持（原因见上方日志）且无 compose 原件备份可整体还原，未改动任何容器或数据库"
    fi
fi
if [ -n "$ENV_BACKUP" ] && [ ! -f "$ENV_BACKUP" ]; then
    log_step "警告：状态文件记录的 .env 备份不存在（${ENV_BACKUP}），将按旧标签改写 .env 版本变量"
fi

# 定位数据库容器并校验归档可读（pg_restore --list 只读）
find_db_container() {
    docker ps --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /(^|\/)postgres(:|$)/ {print $1; exit}'
}
db_c="$(find_db_container || true)"
[ -n "$db_c" ] || emit_err "未找到运行中的 PostgreSQL 容器，无法校验/恢复数据库快照"
toc_out=""
if ! toc_out="$(docker exec -i "$db_c" pg_restore --list < "$BACKUP_FILE" 2>/dev/null)"; then
    emit_err "pg_restore --list 无法读取该备份文件，已中止回滚（未改动任何容器或数据库）"
fi
[ -n "$toc_out" ] || emit_err "pg_restore --list 输出为空，备份文件可能损坏，已中止回滚（未改动任何容器或数据库）"
pg_list_status="pg_restore --list 校验通过"

# 演练模式：输出完整计划并退出，不触碰容器与数据库
if [ "$DRY_RUN" -eq 1 ]; then
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"dry_run":true,"checked_at":"%s","state_file":"%s","compose_dir":"%s","compose_file":"%s","old_tm_tag":"%s","old_gf_tag":"%s","backup_file":"%s","sha256_check":"%s","pg_restore_list":"%s","docker_compose":"可用（%s）","compose_backup":"%s","db_user":"%s","db_name":"%s","message":"双回滚演练校验通过（状态/旧标签/docker/compose/归档均已只读核对，未修改任何容器或数据库）。"}\n' \
            "$checked_at" \
            "$(tm_json_escape "$STATE_FILE")" \
            "$(tm_json_escape "$COMPOSE_DIR")" \
            "$(tm_json_escape "$COMPOSE_FILE")" \
            "$(tm_json_escape "$OLD_TM_TAG")" \
            "$(tm_json_escape "$OLD_GF_TAG")" \
            "$(tm_json_escape "$BACKUP_FILE")" \
            "$(tm_json_escape "$sha_status")" \
            "$(tm_json_escape "$pg_list_status")" \
            "$(tm_json_escape "$COMPOSE_BIN")" \
            "$(tm_json_escape "$compose_backup_status")" \
            "$(tm_json_escape "$DB_USER")" \
            "$(tm_json_escape "$DB_NAME")"
    else
        printf '[DRY-RUN] 双回滚演练检查通过（未做任何改动）：\n'
        printf '  状态文件: %s\n' "$STATE_FILE"
        printf '  Compose 目录: %s（%s）\n' "$COMPOSE_DIR" "$COMPOSE_FILE"
        printf '  docker/compose: 可用（%s）\n' "$COMPOSE_BIN"
        printf '  回滚目标镜像标签: teslamate=%s, grafana=%s\n' "$OLD_TM_TAG" "$OLD_GF_TAG"
        printf '  恢复数据库快照: %s (%s；%s)\n' "$BACKUP_FILE" "$sha_status" "$pg_list_status"
        printf '  compose 恢复方式: %s\n' "$compose_backup_status"
        printf '  目标数据库: %s (用户: %s)\n' "$DB_NAME" "$DB_USER"
        printf '  真实执行命令: sh %s --state-file "%s" --confirm-rollback YES --confirm-backup "%s"\n' "$0" "$STATE_FILE" "$bname"
    fi
    exit 0
fi

# 真实执行：严格多重确认
[ "$CONFIRM_ROLLBACK" = "YES" ] || emit_err "安全拦截：双回滚属于高危破坏性操作，必须传 --confirm-rollback YES"
[ "$CONFIRM_BACKUP" = "$bname" ] || emit_err "安全拦截：二次确认备份文件名不匹配（应为 ${bname}）"

if ! tm_acquire_lock "backup"; then
    emit_err "当前有备份或升级任务正在运行，请稍后再试"
fi
trap 'tm_release_lock' EXIT

# 拿锁后重新定位数据库容器（防预检后容器变化）
db_c="$(find_db_container || true)"
[ -n "$db_c" ] || emit_err "未找到运行中的 PostgreSQL 容器，无法恢复数据库快照"

# 1. 停止应用层容器，防止写入数据库（停失败就中止，不带病恢复）
log_step "1/4 停止 teslamate 与 grafana 容器..."
if ! tm_run_sanitized compose_cmd stop teslamate grafana; then
    emit_err "停止 teslamate/grafana 容器失败，已中止回滚（数据库未动），请手动检查 docker compose 状态"
fi

# 2. 断开残留连接并单事务恢复数据库快照（与 restore.sh/bundle.sh 同口径：
#    残留会话会让 --clean 卡锁；--single-transaction 保证中途失败整体回滚不留半残库；
#    退出码如实检查，禁止管道吞失败）
log_step "2/4 正在断开残留连接并恢复数据库快照: ${bname}..."
db_name_sql="$(printf '%s' "$DB_NAME" | sed "s/'/''/g")"
docker exec "$db_c" psql -U "$DB_USER" -d postgres -c \
    "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${db_name_sql}' AND pid <> pg_backend_pid();" >/dev/null 2>&1 || true
if ! tm_run_sanitized docker exec -i "$db_c" pg_restore -U "$DB_USER" -d "$DB_NAME" --clean --if-exists --no-owner --no-acl --single-transaction < "$BACKUP_FILE"; then
    emit_err "数据库快照恢复失败！请立即在 SSH 终端手动检查数据库状态或用 restore.sh 处理"
fi

# 3. 恢复旧配置并拉起旧镜像
log_step "3/4 恢复旧镜像标签 (teslamate=${OLD_TM_TAG}, grafana=${OLD_GF_TAG}) 并启动容器..."
# 3a. .env：有备份原子恢复（失败明示不半恢复）；原不存在则删升级新建的；旧版 state 无记录则改写版本变量
if [ -n "$ENV_BACKUP" ] && [ -f "$ENV_BACKUP" ]; then
    if ! tm_restore_file_atomic "$ENV_BACKUP" "${COMPOSE_DIR}/.env" "$ENV_PERM" 600; then
        emit_err "数据库已恢复，但 .env 备份恢复失败（备份：${ENV_BACKUP}），容器未启动。请手动恢复 .env 后再启动旧版容器"
    fi
elif [ "$ENV_EXISTED" = "0" ]; then
    if ! rm -f "${COMPOSE_DIR}/.env"; then
        emit_err "数据库已恢复，但删除升级新建的 .env 失败，容器未启动。请手动删除 ${COMPOSE_DIR}/.env 后再启动旧版容器"
    fi
elif [ -f "${COMPOSE_DIR}/.env" ]; then
    if ! tm_env_set_var "${COMPOSE_DIR}/.env" TESLAMATE_VERSION "$OLD_TM_TAG" \
       || ! tm_env_set_var "${COMPOSE_DIR}/.env" GRAFANA_IMAGE_TAG "$OLD_GF_TAG"; then
        emit_err "数据库已恢复，但 .env 版本变量改写失败，容器未启动。请手动把 TESLAMATE_VERSION/GRAFANA_IMAGE_TAG 改为 ${OLD_TM_TAG}/${OLD_GF_TAG} 后再启动"
    fi
fi
# 3b. compose：优先整体还原原件备份；否则按旧标签改写（失败不吞、明示部分状态）
if [ "$use_compose_backup" -eq 1 ]; then
    log_step "整体还原 compose 原件备份: ${COMPOSE_BACKUP}"
    if ! tm_restore_file_atomic "$COMPOSE_BACKUP" "$COMPOSE_FILE" "$COMPOSE_PERM" 644; then
        emit_err "数据库已恢复，但 compose 原件备份整体还原失败（备份：${COMPOSE_BACKUP}），容器未启动。请手动恢复 compose 后再启动旧版容器"
    fi
    # 整体还原后核对生效标签；对不齐（如 .env 变量名自定义）再用改版补救，补救失败不吞
    eff_tm="$(tm_compose_effective_tag "$COMPOSE_FILE" "$COMPOSE_DIR" teslamate)" || eff_tm=""
    eff_gf="$(tm_compose_effective_tag "$COMPOSE_FILE" "$COMPOSE_DIR" grafana)" || eff_gf=""
    if [ "$eff_tm" != "$OLD_TM_TAG" ] || [ "$eff_gf" != "$OLD_GF_TAG" ]; then
      if ! tm_compose_check_image_form "$COMPOSE_FILE" teslamate 2>/dev/null \
         || ! tm_compose_check_image_form "$COMPOSE_FILE" grafana 2>/dev/null; then
        # 原件本身是 digest/整镜像变量等写法：整体还原已忠实回到升级前配置，
        # 不强行改版，靠启动后容器实际版本真验证把关
        log_step "提示：compose 原件镜像写法无法解析生效标签，已整体还原升级前配置，将以启动后容器实际版本核对为准"
      else
        log_step "整体还原后生效标签未对齐（teslamate=${eff_tm:-未知} grafana=${eff_gf:-未知}），尝试按旧标签补救改写..."
        if ! tm_compose_set_version "$COMPOSE_FILE" "$COMPOSE_DIR" teslamate TESLAMATE_VERSION "$OLD_TM_TAG" \
           || ! tm_compose_set_version "$COMPOSE_FILE" "$COMPOSE_DIR" grafana GRAFANA_IMAGE_TAG "$OLD_GF_TAG"; then
            emit_err "数据库已恢复、compose 已整体还原，但生效标签未对齐且补救改写失败（原因见上方日志），容器未启动。请手动核对 compose/.env 镜像标签"
        fi
        eff_tm="$(tm_compose_effective_tag "$COMPOSE_FILE" "$COMPOSE_DIR" teslamate)" || eff_tm=""
        eff_gf="$(tm_compose_effective_tag "$COMPOSE_FILE" "$COMPOSE_DIR" grafana)" || eff_gf=""
        if [ "$eff_tm" != "$OLD_TM_TAG" ] || [ "$eff_gf" != "$OLD_GF_TAG" ]; then
            emit_err "数据库已恢复、compose 已整体还原，但生效标签仍未对齐（teslamate=${eff_tm:-未知} grafana=${eff_gf:-未知}，目标 ${OLD_TM_TAG}/${OLD_GF_TAG}），容器未启动。请手动核对 compose/.env 镜像标签"
        fi
      fi
    fi
else
    if ! tm_compose_set_version "$COMPOSE_FILE" "$COMPOSE_DIR" teslamate TESLAMATE_VERSION "$OLD_TM_TAG" \
       || ! tm_compose_set_version "$COMPOSE_FILE" "$COMPOSE_DIR" grafana GRAFANA_IMAGE_TAG "$OLD_GF_TAG"; then
        emit_err "数据库已恢复，但 compose/.env 旧标签改写失败（原因见上方日志），容器未启动。请手动把镜像标签改回 ${OLD_TM_TAG}/${OLD_GF_TAG} 后再启动"
    fi
fi

if ! tm_run_sanitized compose_cmd up -d --no-deps teslamate grafana; then
    emit_err "数据库已恢复，但启动旧版容器失败，请手动检查 docker compose"
fi

# 真验证回滚后两个容器实际版本，防假回滚
running_tag() {
    _cid="$(compose_cmd ps -q "$1" 2>/dev/null | head -n 1)"
    [ -n "$_cid" ] || { printf ''; return 0; }
    _img="$(docker inspect -f '{{.Config.Image}}' "$_cid" 2>/dev/null || true)"
    tm_image_tag "$_img"
}
rb_tm_tag="$(running_tag teslamate)"
rb_gf_tag="$(running_tag grafana)"
if [ "$rb_tm_tag" != "$OLD_TM_TAG" ] || [ "$rb_gf_tag" != "$OLD_GF_TAG" ]; then
    emit_err "回滚未生效：容器实际版本 teslamate=${rb_tm_tag:-未知} grafana=${rb_gf_tag:-未知}，目标旧版 ${OLD_TM_TAG}/${OLD_GF_TAG}。数据库已恢复，未报成功，请手动检查 compose 镜像标签"
fi
log_step "容器实际版本核对通过：teslamate=${rb_tm_tag} grafana=${rb_gf_tag}"

# 4. 恢复后健康验证（teslamate + grafana 共享约90秒上限）与重刷汉化
log_step "4/4 验证回滚后服务健康（最长等90秒）并重刷汉化..."
lan_ip="${LAN_IP:-}"
tm_port="${TESLAMATE_PORT:-}"
gf_port="${GRAFANA_PORT:-}"
if [ -f "${COMPOSE_DIR}/.env" ]; then
    if [ -z "$lan_ip" ]; then
        e_ip="$(grep -E '^LAN_IP=' "${COMPOSE_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'\r" || true)"
        [ -n "$e_ip" ] && [ "$e_ip" != "REPLACE_WITH_LAN_IP" ] && lan_ip="$e_ip"
    fi
    if [ -z "$tm_port" ]; then
        e_tp="$(grep -E '^TESLAMATE_PORT=' "${COMPOSE_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'\r" || true)"
        [ -n "$e_tp" ] && tm_port="$e_tp"
    fi
    if [ -z "$gf_port" ]; then
        e_gp="$(grep -E '^GRAFANA_PORT=' "${COMPOSE_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'\r" || true)"
        [ -n "$e_gp" ] && gf_port="$e_gp"
    fi
fi
if command -v uci >/dev/null 2>&1; then
    if [ -z "$lan_ip" ]; then
        ip_cfg="$(uci -q get teslamate.main.lan_ip 2>/dev/null || uci -q get network.lan.ipaddr 2>/dev/null || true)"
        [ -n "$ip_cfg" ] && lan_ip="$ip_cfg"
    fi
    if [ -z "$tm_port" ]; then
        p_cfg="$(uci -q get teslamate.main.teslamate_port 2>/dev/null || true)"
        [ -n "$p_cfg" ] && tm_port="$p_cfg"
    fi
    if [ -z "$gf_port" ]; then
        p_cfg="$(uci -q get teslamate.main.grafana_port 2>/dev/null || true)"
        [ -n "$p_cfg" ] && gf_port="$p_cfg"
    fi
fi
[ -n "$lan_ip" ] || lan_ip="127.0.0.1"
[ -n "$tm_port" ] || tm_port="4000"
[ -n "$gf_port" ] || gf_port="3000"
health_rc=0
tm_wait_http_health 90 "http://${lan_ip}:${tm_port}/health_check" "http://${lan_ip}:${gf_port}/api/health" || health_rc=$?
if [ "$health_rc" -eq 2 ]; then
    emit_err "回滚后无法验证健康状态：宿主机缺 curl 与 wget。数据库与旧镜像已恢复（teslamate=${rb_tm_tag} grafana=${rb_gf_tag}），未报完全成功，请手动打开页面核对"
fi
if [ "$health_rc" -ne 0 ]; then
    emit_err "回滚后健康检查在 90 秒内未就绪（teslamate :${tm_port}/health_check 或 grafana :${gf_port}/api/health）。数据库与旧镜像已恢复，未报成功，请手动检查容器日志"
fi
log_step "健康验证通过：teslamate 与 grafana 均已就绪"

zh_status="未配置 grafana.env，已跳过重刷汉化"
partial_success=false
if [ -f "$GRAFANA_ENV" ]; then
    zh_res="$(sh "${SCRIPT_DIR}/zh-pack/apply-zh.sh" --config "$GRAFANA_ENV" --json 2>/dev/null || true)"
    if printf '%s' "$zh_res" | grep -q '"ok":[[:space:]]*true'; then
        zh_status="已重刷 Grafana 仪表盘汉化成功"
    else
        zh_err="$(printf '%s' "$zh_res" | sed -n 's/.*"error"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        [ -n "$zh_err" ] || zh_err="$(printf '%s' "$zh_res" | sed -n 's/.*"errors"[[:space:]]*:[[:space:]]*\[[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        zh_status="重刷汉化失败：${zh_err:-未知原因}（稍后可在页面手动点击「重刷仪表盘汉化」）"
        partial_success=true
    fi
fi

checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
if [ "$partial_success" = "true" ]; then
    result_message="双回滚已完成（旧镜像、数据库快照与健康验证均通过），但中文仪表盘未完全恢复（部分成功）：${zh_status}。请核对页面状态与近期行程数据。"
else
    result_message="双回滚已完成（旧镜像已恢复、数据库快照已还原且健康验证通过），请核对页面状态与近期行程数据。"
fi
if [ "$JSON_OUTPUT" -eq 1 ]; then
    printf '{"ok":true,"dry_run":false,"partial_success":%s,"checked_at":"%s","restored_tm_tag":"%s","restored_gf_tag":"%s","restored_backup":"%s","health_check":"正常","zh_reapply":"%s","message":"%s"}\n' \
        "$partial_success" \
        "$checked_at" \
        "$(tm_json_escape "$OLD_TM_TAG")" \
        "$(tm_json_escape "$OLD_GF_TAG")" \
        "$(tm_json_escape "$bname")" \
        "$(tm_json_escape "$zh_status")" \
        "$(tm_json_escape "$result_message")"
else
    if [ "$partial_success" = "true" ]; then
        printf '[OK] 双回滚部分成功：已回退至镜像 %s/%s 并恢复数据库快照 %s（健康已验证，汉化未完全恢复）\n' "$OLD_TM_TAG" "$OLD_GF_TAG" "$bname"
    else
        printf '[OK] 双回滚完成：已回退至镜像 %s/%s 并恢复数据库快照 %s\n' "$OLD_TM_TAG" "$OLD_GF_TAG" "$bname"
    fi
    printf '  汉化重刷: %s\n' "$zh_status"
fi
