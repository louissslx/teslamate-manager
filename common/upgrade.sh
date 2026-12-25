#!/bin/sh
# TeslaMate 一键升级与自动重刷汉化脚本
# 流程：前置检查 -> 记录旧镜像快照 -> 升级前强制逻辑备份 -> 拉新镜像重建(仅 teslamate/grafana，不动 postgres) -> 健康验证 -> 自动重刷汉化
# 安全约束：
# 1. 必须传入 --confirm-upgrade YES 才执行
# 2. 与 backup.sh 共用互斥锁，防并发
# 3. 严禁修改 PostgreSQL 镜像主版本，严禁使用 latest 作为目标版本
# 4. 升级前保存 upgrade-state-*.meta（权限 600），供 rollback.sh 双回滚使用
# 注意：一键升级已在 iStoreOS 真机验证（4.5.0 → 4.6.0），真实双回滚尚未端到端实测；升级前请务必离线备份 ENCRYPTION_KEY。

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
GRAFANA_ENV="${GRAFANA_ENV_FILE:-/etc/teslamate-onekey/grafana.env}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
COMPOSE_DIR="${COMPOSE_DIR:-}"
TARGET_VERSION=""
CONFIRM_UPGRADE=""
AUTO_ROLLBACK=0
JSON_OUTPUT=0
CHECK_PG_GUARD_ONLY=0
CURRENT_PG_TAG_OVERRIDE=""
TARGET_PG_TAG_OVERRIDE=""
REGISTRY_CONFIG=""
SKIP_REGISTRY_CHECK=0
SELECTED_REGISTRY=""
SELECTED_REGISTRY_URL=""

emit_err() {
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    msg="$(tm_sanitize_text "$1")"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"error":"%s","checked_at":"%s"}\n' "$(tm_json_escape "$msg")" "$now"
    else
        printf '[ERROR] %s\n' "$msg" >&2
    fi
    exit 1
}

log_step() {
    printf '[STEP] %s %s\n' "$(date '+%H:%M:%S')" "$1" >&2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --config) [ $# -ge 2 ] || emit_err "缺少 --config"; CONFIG_FILE="$2"; shift 2 ;;
        --grafana-env) [ $# -ge 2 ] || emit_err "缺少 --grafana-env"; GRAFANA_ENV="$2"; shift 2 ;;
        --backup-dir) [ $# -ge 2 ] || emit_err "缺少 --backup-dir"; BACKUP_DIR="$2"; shift 2 ;;
        --compose-dir) [ $# -ge 2 ] || emit_err "缺少 --compose-dir"; COMPOSE_DIR="$2"; shift 2 ;;
        --target-version) [ $# -ge 2 ] || emit_err "缺少 --target-version"; TARGET_VERSION="$2"; shift 2 ;;
        --confirm-upgrade) [ $# -ge 2 ] || emit_err "缺少 --confirm-upgrade"; CONFIRM_UPGRADE="$2"; shift 2 ;;
        --auto-rollback-on-fail) AUTO_ROLLBACK=1; shift ;;
        --check-pg-guard) CHECK_PG_GUARD_ONLY=1; shift ;;
        --current-pg-tag) [ $# -ge 2 ] || emit_err "缺少 --current-pg-tag"; CURRENT_PG_TAG_OVERRIDE="$2"; shift 2 ;;
        --target-pg-tag) [ $# -ge 2 ] || emit_err "缺少 --target-pg-tag"; TARGET_PG_TAG_OVERRIDE="$2"; shift 2 ;;
        --registry-config) [ $# -ge 2 ] || emit_err "缺少 --registry-config"; REGISTRY_CONFIG="$2"; shift 2 ;;
        --skip-registry-check) SKIP_REGISTRY_CHECK=1; shift ;;
        --json) JSON_OUTPUT=1; shift ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

# 从镜像名或 tag 中提取 PostgreSQL 主版本号（如 postgres:17-alpine -> 17, 16.4 -> 16；latest 或无法解析返回空）
extract_pg_major() {
    raw="$1"
    tag="$raw"
    case "$raw" in
        *:*) tag="${raw##*:}" ;;
    esac
    tag="$(printf '%s' "$tag" | tr -d ' \t\r\n"'"'"'')"
    case "$tag" in
        ''|latest|LATEST) printf ''; return 0 ;;
    esac
    major="$(printf '%s' "$tag" | sed -n 's/^\([0-9][0-9]*\).*/\1/p')"
    printf '%s' "$major"
}

# 从 compose 文件和同目录 .env 解析目标 database 服务的 postgres 镜像/tag
resolve_target_pg_tag() {
    cfile="$1"
    cdir="$2"
    [ -f "$cfile" ] || { printf ''; return 0; }
    img_line="$(awk '
        /^[[:space:]]*database:[[:space:]]*$/ { in_db=1; next }
        in_db && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { in_db=0 }
        in_db && /^[[:space:]]*image:[[:space:]]*/ {
            sub(/^[[:space:]]*image:[[:space:]]*/, "")
            sub(/[[:space:]]*#.*/, "")
            gsub(/["'"'"']/, "")
            print
            exit
        }
    ' "$cfile" 2>/dev/null || true)"
    [ -n "$img_line" ] || { printf ''; return 0; }

    # 展开 ${POSTGRES_VERSION:-17} 或 ${POSTGRES_VERSION}
    case "$img_line" in
        *'${POSTGRES_VERSION'*)
            pg_ver_env=""
            if [ -f "${cdir}/.env" ]; then
                pg_ver_env="$(sed -n 's/^POSTGRES_VERSION=//p' "${cdir}/.env" 2>/dev/null | head -n 1 | tr -d "\"'\r ")"
            fi
            if [ -n "$pg_ver_env" ]; then
                printf '%s' "$pg_ver_env"
            else
                def_ver="$(printf '%s' "$img_line" | sed -n 's/.*\${POSTGRES_VERSION:-\([^}]*\)}.*/\1/p')"
                printf '%s' "$def_ver"
            fi
            return 0
            ;;
    esac
    printf '%s' "$img_line"
}

# PG 主版本跨版只读守卫：对比当前与目标 tag，跨大版本或 target=latest 一律拦截并给手工迁移指引，同主版本放行
run_pg_major_guard() {
    cur_tag="$CURRENT_PG_TAG_OVERRIDE"
    tgt_tag="$TARGET_PG_TAG_OVERRIDE"

    if [ -z "$cur_tag" ] && command -v docker >/dev/null 2>&1; then
        db_c="$(docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /(^|\/)postgres(:|$)/ {print $1; exit}' || true)"
        if [ -n "$db_c" ]; then
            cur_tag="$(docker inspect -f '{{.Config.Image}}' "$db_c" 2>/dev/null || true)"
        fi
    fi

    if [ -z "$tgt_tag" ] && [ -n "${COMPOSE_FILE:-}" ] && [ -f "${COMPOSE_FILE:-}" ]; then
        tgt_tag="$(resolve_target_pg_tag "$COMPOSE_FILE" "${COMPOSE_DIR:-}")"
    fi

    cur_major="$(extract_pg_major "${cur_tag:-}")"
    tgt_major="$(extract_pg_major "${tgt_tag:-}")"

    # 若目标明确为 latest 或无法解析主版本，拒绝放行
    if [ -n "${tgt_tag:-}" ] && [ -z "$tgt_major" ]; then
        guide="手工迁移指引：1) 请先在 docker-compose.yml / .env 中将 POSTGRES_VERSION 固定为具体主版本号（严禁使用 latest）；2) 如需跨主版本升级，请先执行 backup.sh 导出逻辑备份并离线核对 ENCRYPTION_KEY，再重建新版 PG 数据卷后用 restore.sh 逻辑恢复。"
        if [ "$JSON_OUTPUT" -eq 1 ]; then
            printf '{"ok":false,"pg_guard":"blocked","current_pg_tag":"%s","target_pg_tag":"%s","current_pg_major":"%s","target_pg_major":"%s","error":"PG 主版本只读守卫拦截：目标镜像标签 (%s) 未固定主版本号（禁止 latest）。%s","manual_guide":"%s"}\n' \
                "$(tm_json_escape "${cur_tag:-未知}")" "$(tm_json_escape "${tgt_tag:-未知}")" \
                "$(tm_json_escape "${cur_major:-未知}")" "未知" \
                "$(tm_json_escape "${tgt_tag:-未知}")" "$(tm_json_escape "$guide")" "$(tm_json_escape "$guide")"
            exit 1
        fi
        emit_err "PG 主版本只读守卫拦截：目标镜像标签 (${tgt_tag}) 未固定主版本号（禁止 latest）。${guide}"
    fi

    # 当前与目标主版本均可解析且不一致 -> 跨大版本拦截
    if [ -n "$cur_major" ] && [ -n "$tgt_major" ] && [ "$cur_major" != "$tgt_major" ]; then
        guide="手工迁移指引：PostgreSQL 不支持直接原地跨主版本挂载旧数据卷（当前 PG ${cur_major} -> 目标 PG ${tgt_major}）。请按以下步骤手工逻辑迁移：1) 执行 sh backup.sh --source manual --pin 完成逻辑备份并通过 pg_restore -l 验真；2) 离线确认 ENCRYPTION_KEY 已妥善保存；3) 停止服务并备份/移走旧 teslamate-db 数据卷（切勿直接删除）；4) 使用目标版本 PG ${tgt_major} 启动全新空数据卷后，执行 sh restore.sh 导入逻辑备份。"
        if [ "$JSON_OUTPUT" -eq 1 ]; then
            printf '{"ok":false,"pg_guard":"blocked","current_pg_tag":"%s","target_pg_tag":"%s","current_pg_major":"%s","target_pg_major":"%s","error":"PG 主版本只读守卫拦截：检测到跨大版本变更（PG %s -> PG %s），已中止升级以防损坏数据目录！","manual_guide":"%s"}\n' \
                "$(tm_json_escape "$cur_tag")" "$(tm_json_escape "$tgt_tag")" \
                "$cur_major" "$tgt_major" "$cur_major" "$tgt_major" "$(tm_json_escape "$guide")"
            exit 1
        fi
        emit_err "PG 主版本只读守卫拦截：检测到跨大版本变更（PG ${cur_major} -> PG ${tgt_major}），已中止升级！${guide}"
    fi

    if [ "$CHECK_PG_GUARD_ONLY" -eq 1 ]; then
        if [ "$JSON_OUTPUT" -eq 1 ]; then
            printf '{"ok":true,"pg_guard":"allowed","current_pg_tag":"%s","target_pg_tag":"%s","current_pg_major":"%s","target_pg_major":"%s","message":"PG 主版本只读守卫通过（未检测到跨大版本变更）"}\n' \
                "$(tm_json_escape "${cur_tag:-未知}")" "$(tm_json_escape "${tgt_tag:-未知}")" \
                "$(tm_json_escape "${cur_major:-未知}")" "$(tm_json_escape "${tgt_major:-未知}")"
        else
            printf '[OK] PG 主版本只读守卫通过：当前 %s (PG %s) -> 目标 %s (PG %s)\n' \
                "${cur_tag:-未知}" "${cur_major:-未知}" "${tgt_tag:-未知}" "${tgt_major:-未知}"
        fi
        exit 0
    fi
}

if [ "$CHECK_PG_GUARD_ONLY" -eq 1 ]; then
    if [ -n "$COMPOSE_DIR" ]; then
        if [ -f "${COMPOSE_DIR}/docker-compose.yml" ]; then
            COMPOSE_FILE="${COMPOSE_DIR}/docker-compose.yml"
        elif [ -f "${COMPOSE_DIR}/compose.yml" ]; then
            COMPOSE_FILE="${COMPOSE_DIR}/compose.yml"
        fi
    fi
    run_pg_major_guard
fi

[ "$CONFIRM_UPGRADE" = "YES" ] || emit_err "安全拦截：升级属于破坏性操作，必须明确传入 --confirm-upgrade YES"

# 加载配置（不覆盖显式传参）
if [ -f "$CONFIG_FILE" ] && tm_assert_not_web_dir "$CONFIG_FILE"; then
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        k="${line%%=*}"; v="${line#*=}"
        v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
        case "$k" in
            COMPOSE_DIR) [ -z "$COMPOSE_DIR" ] && COMPOSE_DIR="$v" ;;
            BACKUP_DIR) [ -n "$v" ] && BACKUP_DIR="$v" ;;
            LAN_IP) [ -z "${LAN_IP:-}" ] && LAN_IP="$v" ;;
            TESLAMATE_PORT) [ -z "${TESLAMATE_PORT:-}" ] && TESLAMATE_PORT="$v" ;;
        esac
    done < "$CONFIG_FILE"
fi

if [ -z "$COMPOSE_DIR" ] && command -v uci >/dev/null 2>&1; then
    COMPOSE_DIR="$(uci -q get teslamate.main.compose_dir 2>/dev/null || true)"
fi

command -v docker >/dev/null 2>&1 || emit_err "宿主机缺少 docker，无法升级"

COMPOSE_BIN=""
if docker compose version >/dev/null 2>&1; then
    COMPOSE_BIN="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_BIN="docker-compose"
else
    emit_err "宿主机缺少 docker compose / docker-compose，无法执行一键升级"
fi

# 尝试自动探测 compose 目录（若未配置）
if [ -z "$COMPOSE_DIR" ]; then
    for cand in /root/teslamate /opt/teslamate /mnt/sata1-1/teslamate /etc/teslamate; do
        if [ -f "${cand}/docker-compose.yml" ] || [ -f "${cand}/compose.yml" ]; then
            COMPOSE_DIR="$cand"
            break
        fi
    done
fi
[ -n "$COMPOSE_DIR" ] && [ -d "$COMPOSE_DIR" ] || emit_err "未找到 TeslaMate Docker Compose 目录，请在 UCI (teslamate.main.compose_dir) 或 onekey.env (COMPOSE_DIR) 中指定包含 docker-compose.yml 的路径"

COMPOSE_FILE=""
if [ -f "${COMPOSE_DIR}/docker-compose.yml" ]; then
    COMPOSE_FILE="${COMPOSE_DIR}/docker-compose.yml"
elif [ -f "${COMPOSE_DIR}/compose.yml" ]; then
    COMPOSE_FILE="${COMPOSE_DIR}/compose.yml"
else
    emit_err "目录 ${COMPOSE_DIR} 下未找到 docker-compose.yml 或 compose.yml"
fi

# 校验目标版本格式（禁止 latest 或非法字符）
if [ -z "$TARGET_VERSION" ]; then
    # 自动调用 check-update.sh 获取官方最新版本号
    log_step "未指定目标版本，正在查询官方最新版本..."
    chk_out="$(sh "${SCRIPT_DIR}/check-update.sh" --config "$CONFIG_FILE" --backup-dir "$BACKUP_DIR" --json 2>/dev/null || true)"
    TARGET_VERSION="$(printf '%s' "$chk_out" | sed -n 's/.*"latest_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    TARGET_VERSION="${TARGET_VERSION#v}"
fi
if [ -z "$TARGET_VERSION" ] || [ "$TARGET_VERSION" = "未知" ] || [ "$TARGET_VERSION" = "latest" ]; then
    emit_err "无法确定合法目标版本号（禁止使用 latest），请手动指定版本号（如当前官方最新版）"
fi
# 整串校验（不用 grep 逐行匹配，防换行注入 .env/compose；报错不回显原始输入）
tm_validate_version "$TARGET_VERSION" || emit_err "目标版本号格式非法（只允许 x.y.z 格式，禁止换行与控制字符）"

# 预检镜像写法是否可安全改版（整镜像变量/仓库变量写死标签/digest 等提前拒绝，不浪费备份与拉镜像）
if ! tm_compose_check_image_form "$COMPOSE_FILE" teslamate \
   || ! tm_compose_check_image_form "$COMPOSE_FILE" grafana; then
    emit_err "卡在升级前检查：compose 镜像写法不受支持（原因见上方日志），已中止。现有服务未改动、数据安全"
fi

tm_assert_not_web_dir "$BACKUP_DIR" || emit_err "安全拦截：备份目录禁止位于 Web 目录下"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

# 获取与 backup.sh 共用的互斥锁
if ! tm_acquire_lock "backup"; then
    emit_err "当前有备份或升级任务正在运行，已中止本次升级（互斥锁保护）"
fi
trap 'tm_release_lock' EXIT

# 0. PG 主版本跨版只读守卫（在备份与任何写操作之前执行，跨大版本立即拦截）
log_step "第0步/共6步 安全检查：确认数据库大版本不会被误升..."
run_pg_major_guard

# 检查剩余磁盘空间 (>= 2048 MB)
free_mb="$(df -Pm "$BACKUP_DIR" 2>/dev/null | awk 'NR==2 {print $4}' || echo 0)"
if tm_validate_positive_int "$free_mb" && [ "$free_mb" -lt 2048 ]; then
    emit_err "磁盘剩余空间不足（当前 ${free_mb}MB，一键升级要求至少 2048MB）"
fi

# 1. 记录升级前镜像快照（供双回滚使用）
log_step "第1步/共6步 记录当前版本（供回滚使用）..."
ts="$(date '+%Y%m%d_%H%M%S')"
# 优先按本 compose 栈定位容器（多 Grafana 宿主机上全局 /grafana/ 匹配会误命中别人的容器，
# 旧标签记错会连累回滚目标）；栈里查不到才退回全局匹配，grafana 先认 teslamate/grafana 再放宽。
tm_container="$(cd "$COMPOSE_DIR" && $COMPOSE_BIN -f "$COMPOSE_FILE" ps -q teslamate 2>/dev/null | head -n 1 || true)"
gf_container="$(cd "$COMPOSE_DIR" && $COMPOSE_BIN -f "$COMPOSE_FILE" ps -q grafana 2>/dev/null | head -n 1 || true)"
[ -n "$tm_container" ] || tm_container="$(docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /teslamate\/teslamate/ {print $1; exit}' || true)"
[ -n "$gf_container" ] || gf_container="$(docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /teslamate\/grafana/ {print $1; exit}' || true)"
[ -n "$gf_container" ] || gf_container="$(docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /grafana/ {print $1; exit}' || true)"
old_tm_image="$( [ -n "$tm_container" ] && docker inspect -f '{{.Config.Image}}' "$tm_container" 2>/dev/null || echo '未知' )"
old_gf_image="$( [ -n "$gf_container" ] && docker inspect -f '{{.Config.Image}}' "$gf_container" 2>/dev/null || echo '未知' )"
old_tm_tag="$(tm_image_tag "$old_tm_image")"
[ -n "$old_tm_tag" ] || old_tm_tag="未知"
old_gf_tag="$(tm_image_tag "$old_gf_image")"
[ -n "$old_gf_tag" ] || old_gf_tag="未知"
if [ "$old_tm_tag" = "未知" ]; then
    log_step "警告：未识别到当前 teslamate 镜像标签（容器不存在或 digest 固定），升级后双回滚将不可用，请先离线备份 ENCRYPTION_KEY"
fi

# 2. 升级前强制逻辑备份（传入 --lock-held 复用当前互斥锁，自动打 pre-upgrade 锁定快照）
log_step "第2步/共6步 备份数据库（升级前强制备份，锁定不删）..."
backup_json="$(sh "${SCRIPT_DIR}/backup.sh" --source manual --pin --tag pre-upgrade --config "$CONFIG_FILE" --backup-dir "$BACKUP_DIR" --lock-held --non-interactive --json 2>/dev/null || true)"
backup_ok="$(printf '%s' "$backup_json" | grep -c '"ok":true' || true)"
backup_file="$(printf '%s' "$backup_json" | sed -n 's/.*"file"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
if [ "$backup_ok" -eq 0 ] || [ -z "$backup_file" ] || [ ! -f "$backup_file" ]; then
    emit_err "卡在第2步备份：备份失败，已中止升级。现有服务未改动、数据安全，请检查备份目录空间后重试"
fi

# 备份 compose 原件（写死标签时升级要改它，失败可还原）
compose_backup="${BACKUP_DIR}/compose_${ts}.bak"
compose_perm="$(tm__file_perm "$COMPOSE_FILE")"
umask 077
cp "$COMPOSE_FILE" "$compose_backup" || emit_err "卡在第2步备份：compose 原件备份失败，已中止升级。现有服务未改动、数据安全"
chmod 600 "$compose_backup"

# 备份当前 .env（若存在；不存在也要记下，恢复时删掉升级新建的 .env）
env_backup=""
env_existed=0
env_perm=""
if [ -f "${COMPOSE_DIR}/.env" ]; then
    env_existed=1
    env_perm="$(tm__file_perm "${COMPOSE_DIR}/.env")"
    env_backup="${BACKUP_DIR}/env_${ts}.bak"
    umask 077
    cp "${COMPOSE_DIR}/.env" "$env_backup" || emit_err "卡在第2步备份：.env 备份失败，已中止升级。现有服务未改动、数据安全"
    chmod 600 "$env_backup"
fi

# 写入升级状态元数据：先落 .pending（测活/预拉/改版失败时不会被双回滚自动选中），
# 改版成功、正式重启容器前才转正式 upgrade-state_*.meta
state_file="${BACKUP_DIR}/upgrade-state_${ts}.meta.pending"
formal_state_file="${BACKUP_DIR}/upgrade-state_${ts}.meta"
umask 077
{
    printf 'created_at=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'stage=prepared\n'
    printf 'compose_dir=%s\n' "$COMPOSE_DIR"
    printf 'compose_file=%s\n' "$COMPOSE_FILE"
    printf 'old_tm_image=%s\n' "$old_tm_image"
    printf 'old_tm_tag=%s\n' "$old_tm_tag"
    printf 'old_gf_image=%s\n' "$old_gf_image"
    printf 'old_gf_tag=%s\n' "$old_gf_tag"
    printf 'target_version=%s\n' "$TARGET_VERSION"
    printf 'backup_file=%s\n' "$backup_file"
    printf 'env_backup=%s\n' "$env_backup"
    printf 'env_existed=%s\n' "$env_existed"
    printf 'env_perm=%s\n' "$env_perm"
    printf 'compose_backup=%s\n' "$compose_backup"
    printf 'compose_perm=%s\n' "$compose_perm"
} > "$state_file" || emit_err "卡在第2步备份：升级状态文件写入失败，已中止升级。现有服务未改动、数据安全"
chmod 600 "$state_file"

# 3. 镜像源测活（复用 common/registry-check.sh）、更新版本号并拉取新镜像（仅更新 teslamate 与 grafana，绝不动 postgres）
if [ "$SKIP_REGISTRY_CHECK" -eq 0 ] && [ -f "${SCRIPT_DIR}/registry-check.sh" ]; then
    log_step "第3步/共6步 检查镜像源是否可达（慢源会自动重试3轮，请耐心等）..."
    # stderr 透传到页面日志（重试 STEP 等关键行不丢），stdout 只收 JSON
    if [ -n "$REGISTRY_CONFIG" ]; then
        reg_json="$(sh "${SCRIPT_DIR}/registry-check.sh" --check --probe-image "teslamate/teslamate:${TARGET_VERSION}" --json --config "$REGISTRY_CONFIG" || true)"
    else
        reg_json="$(sh "${SCRIPT_DIR}/registry-check.sh" --check --probe-image "teslamate/teslamate:${TARGET_VERSION}" --json || true)"
    fi
    if [ -n "$reg_json" ] && printf '%s' "$reg_json" | grep -q '"ok": *true'; then
        SELECTED_REGISTRY="$(printf '%s' "$reg_json" | sed -n 's/.*"best_registry"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        SELECTED_REGISTRY_URL="$(printf '%s' "$reg_json" | sed -n 's/.*"best_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        reg_rl="$(printf '%s' "$reg_json" | sed -n 's/.*"rate_limited"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)"
        [ -n "$reg_rl" ] || reg_rl=0
        if [ -z "$SELECTED_REGISTRY_URL" ]; then
            if [ "$reg_rl" -gt 0 ]; then
                emit_err "卡在第3步测活：镜像源被限流（429），已重试3轮仍不行。现有服务未改动、数据安全，未完成记录保留为 ${state_file}（不会被双回滚自动选中），建议稍后再试或登录 Docker Hub"
            else
                emit_err "卡在第3步测活：镜像源连接超时或不可达（经代理可能太慢），已重试3轮仍不行。现有服务未改动、数据安全，未完成记录保留为 ${state_file}（不会被双回滚自动选中），请检查网络/代理后重试"
            fi
        fi
        log_step "镜像源可达：${SELECTED_REGISTRY}，开始预拉新镜像..."
    else
        log_step "提示：registry-check.sh 未返回有效 JSON，继续尝试拉取镜像"
    fi
fi

log_step "第3步/共6步 预拉新镜像 ${TARGET_VERSION}（拉成功才动现有容器，拉失败现有服务不断）..."
# 预拉：按当前镜像仓库名拉目标版本，成功后才改 .env 与重建容器
# 退出码如实检查（tm_run_sanitized 落临时文件再脱敏，禁止管道吞失败）
prepull_ok=1
for old_img in "$old_tm_image" "$old_gf_image"; do
    repo="$(tm_image_repo "$old_img")"
    if [ -z "$repo" ]; then
        log_step "警告：无法识别当前镜像仓库名（${old_img}），预拉中止"
        prepull_ok=0
    elif ! tm_run_sanitized docker pull "${repo}:${TARGET_VERSION}"; then
        prepull_ok=0
    fi
done
if [ "$prepull_ok" -ne 1 ]; then
    emit_err "卡在第3步预拉镜像：新镜像拉取失败，已停在原地。现有服务未改动、数据安全，未完成记录保留为 ${state_file}（不会被双回滚自动选中），请检查网络/代理后重试"
fi
log_step "新镜像预拉成功，更新版本号并确认镜像..."
# compose 写死标签就改标签、变量式就改 .env 变量（只动 teslamate/grafana，postgres/mosquitto 不碰）
# 恢复原配置：原子恢复不半恢复；.env 原不存在则删掉升级新建的；任一失败返回非零并明示哪项没恢复
restore_compose_env() {
    _rc=0
    if ! tm_restore_file_atomic "$compose_backup" "$COMPOSE_FILE" "$compose_perm" 644; then
        printf '[ERROR] compose 原配置恢复失败（备份：%s），请手动核对 %s\n' "$compose_backup" "$COMPOSE_FILE" >&2
        _rc=1
    fi
    if [ "$env_existed" -eq 1 ]; then
        if ! tm_restore_file_atomic "$env_backup" "${COMPOSE_DIR}/.env" "$env_perm" 600; then
            printf '[ERROR] .env 原配置恢复失败（备份：%s），请手动核对 %s/.env\n' "$env_backup" "$COMPOSE_DIR" >&2
            _rc=1
        fi
    else
        if ! rm -f "${COMPOSE_DIR}/.env"; then
            printf '[ERROR] 删除升级新建的 .env 失败，请手动删除 %s/.env\n' "$COMPOSE_DIR" >&2
            _rc=1
        fi
    fi
    return "$_rc"
}
# 改配置后失败统一出口：先恢复原配置，恢复也失败时明示部分恢复、不谎报已恢复
fail_after_config_change() {
    if restore_compose_env; then
        emit_err "$1，已恢复原配置。现有容器未变更、数据安全，未完成记录保留为 ${state_file}（不会被双回滚自动选中）"
    else
        emit_err "$1，且原配置恢复不完整（见上方日志哪项没恢复，备份在 ${BACKUP_DIR}）。现有容器未变更，请先手动核对 compose/.env 再重试"
    fi
}
compose_cmd() (
    cd "$COMPOSE_DIR" && $COMPOSE_BIN -f "$COMPOSE_FILE" "$@"
)
if ! tm_compose_set_version "$COMPOSE_FILE" "$COMPOSE_DIR" teslamate TESLAMATE_VERSION "$TARGET_VERSION" \
   || ! tm_compose_set_version "$COMPOSE_FILE" "$COMPOSE_DIR" grafana GRAFANA_IMAGE_TAG "$TARGET_VERSION"; then
    fail_after_config_change "卡在第3步改版本号：compose 镜像行缺失或写法不受支持（原因见上方日志）"
fi
eff_tm="$(tm_compose_effective_tag "$COMPOSE_FILE" "$COMPOSE_DIR" teslamate)" || eff_tm=""
eff_gf="$(tm_compose_effective_tag "$COMPOSE_FILE" "$COMPOSE_DIR" grafana)" || eff_gf=""
if [ "$eff_tm" != "$TARGET_VERSION" ] || [ "$eff_gf" != "$TARGET_VERSION" ]; then
    fail_after_config_change "卡在第3步改版本号：改后生效版本核对不一致（teslamate=${eff_tm:-未知} grafana=${eff_gf:-未知} 目标=${TARGET_VERSION}）"
fi
log_step "版本号已更新并核对：teslamate=${eff_tm} grafana=${eff_gf}"

if ! tm_run_sanitized compose_cmd pull teslamate grafana; then
    fail_after_config_change "卡在第3步拉镜像：拉取失败"
fi

# 改版成功：状态文件转正式（stage=applied），此后失败可双回滚；转正式失败则不重启容器
state_tmp="${state_file}.tmp.$$"
if ! sed 's/^stage=.*/stage=applied/' "$state_file" > "$state_tmp" \
   || ! chmod 600 "$state_tmp" \
   || ! mv "$state_tmp" "$formal_state_file"; then
    rm -f "$state_tmp"
    fail_after_config_change "卡在第3步保存回滚状态：正式状态文件写入失败，未重启容器"
fi
rm -f "$state_file"
state_file="$formal_state_file"

# 4. 重建并启动 teslamate 与 grafana（不动 database 数据卷）
log_step "第4步/共6步 重启为新版容器（数据库不动）..."
if ! tm_run_sanitized compose_cmd up -d --no-deps teslamate grafana; then
    if restore_compose_env; then
        emit_err "卡在第4步重启容器：新版容器启动失败，已恢复原 compose/.env 配置（容器可能已部分启动，勿直接手动 up）。备份与正式回滚状态已保存（${state_file}），请执行双回滚恢复，数据在备份中安全"
    else
        emit_err "卡在第4步重启容器：新版容器启动失败，且原配置恢复不完整（见上方日志）。备份与正式回滚状态已保存（${state_file}），请执行双回滚恢复，数据在备份中安全"
    fi
fi

# 4.5 真验证：运行中容器实际镜像版本必须等于目标版，防假成功
log_step "核对运行中容器实际版本（防假成功）..."
running_tag() {
    _cid="$(cd "$COMPOSE_DIR" && $COMPOSE_BIN -f "$COMPOSE_FILE" ps -q "$1" 2>/dev/null | head -n 1)"
    [ -n "$_cid" ] || { printf ''; return 0; }
    _img="$(docker inspect -f '{{.Config.Image}}' "$_cid" 2>/dev/null || true)"
    tm_image_tag "$_img"
}
run_tm_tag="$(running_tag teslamate)"
run_gf_tag="$(running_tag grafana)"
if [ "$run_tm_tag" != "$TARGET_VERSION" ] || [ "$run_gf_tag" != "$TARGET_VERSION" ]; then
    emit_err "升级未生效：容器实际版本 teslamate=${run_tm_tag:-未知} grafana=${run_gf_tag:-未知}，目标 ${TARGET_VERSION}。未报成功，备份与回滚状态已保存（${state_file}），数据安全，请检查 compose 配置后重试或执行双回滚"
fi
log_step "容器实际版本核对通过：teslamate=${run_tm_tag} grafana=${run_gf_tag}"

# 5. 健康验证（动态读取端口，不写死 4000）
log_step "第5步/共6步 验证新版是否正常工作（最长等90秒）..."
lan_ip="${LAN_IP:-}"
tm_port="${TESLAMATE_PORT:-}"
if [ -n "$COMPOSE_DIR" ] && [ -f "${COMPOSE_DIR}/.env" ]; then
    if [ -z "$lan_ip" ]; then
        e_ip="$(grep -E '^LAN_IP=' "${COMPOSE_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'\r" || true)"
        [ -n "$e_ip" ] && [ "$e_ip" != "REPLACE_WITH_LAN_IP" ] && lan_ip="$e_ip"
    fi
    if [ -z "$tm_port" ]; then
        e_tp="$(grep -E '^TESLAMATE_PORT=' "${COMPOSE_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'\r" || true)"
        [ -n "$e_tp" ] && tm_port="$e_tp"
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
fi
[ -n "$lan_ip" ] || lan_ip="127.0.0.1"
[ -n "$tm_port" ] || tm_port="4000"

# 总等待上限约 90 秒（deadline 控制，单次请求超时也计入，与文案一致）
health_rc=0
tm_wait_http_health 90 "http://${lan_ip}:${tm_port}/health_check" || health_rc=$?
if [ "$health_rc" -eq 2 ]; then
    emit_err "升级后无法验证健康状态：宿主机缺 curl 与 wget。未报成功，升级快照已保存：${state_file}，请手动打开页面核对或使用 rollback.sh 双回滚"
fi
if [ "$health_rc" -ne 0 ]; then
    if [ "$AUTO_ROLLBACK" -eq 1 ]; then
        log_step "健康检查失败，触发自动双回滚..."
        tm_release_lock
        sh "${SCRIPT_DIR}/rollback.sh" --state-file "$state_file" --confirm-rollback YES --confirm-backup "$(basename "$backup_file")" --json >&2 || true
        emit_err "升级后 /health_check 未就绪，已尝试执行自动双回滚（状态记录：${state_file}）"
    fi
    emit_err "升级后 TeslaMate /health_check 在 90 秒内未就绪！升级快照已保存：${state_file}，可使用 rollback.sh 双回滚"
fi

# 6. 升级后自动重刷 Grafana 仪表盘汉化，并核对重导中文仪表盘包（署名随已导入仓库）
log_step "第6步/共6步 恢复中文仪表盘（汉化重刷与中文包核对）..."
zh_status="未配置 grafana.env，已跳过自动重刷汉化"
cndash_status="未配置 grafana.env，已跳过中文仪表盘包核对"
zh_ok=1
cn_ok=1
if [ -f "$GRAFANA_ENV" ]; then
    # Grafana 重建后 API 就绪比 teslamate 健康检查慢，重试等它（原只等5秒一次定成败）
    zh_ok=0; zh_err=""
    attempt=1
    while [ "$attempt" -le 7 ]; do
        sleep 10
        zh_res="$(sh "${SCRIPT_DIR}/zh-pack/apply-zh.sh" --config "$GRAFANA_ENV" --json 2>/dev/null || true)"
        if printf '%s' "$zh_res" | grep -q '"ok":[[:space:]]*true'; then zh_ok=1; break; fi
        zh_err="$(printf '%s' "$zh_res" | sed -n 's/.*"error"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        [ -n "$zh_err" ] || zh_err="$(printf '%s' "$zh_res" | sed -n 's/.*"errors"[[:space:]]*:[[:space:]]*\[[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        [ -n "$zh_err" ] || zh_err="汉化脚本返回异常：$(printf '%s' "$zh_res" | head -c 200)"
        log_step "汉化重刷第${attempt}次未成（${zh_err:-Grafana 可能还没就绪}），10秒后重试..."
        attempt=$((attempt + 1))
    done
    if [ "$zh_ok" -eq 1 ]; then
        zh_status="已自动重刷 Grafana 仪表盘汉化成功"
    else
        zh_status="升级已成功，但自动重刷汉化重试7次仍失败：${zh_err:-未知原因}（稍后可在页面手动点击「重刷仪表盘汉化」）"
    fi
    cn_ok=0; cn_msg=""; cn_err=""
    attempt=1
    while [ "$attempt" -le 4 ]; do
        cn_res="$(sh "${SCRIPT_DIR}/cn-dashboards.sh" --verify-reimport --grafana-env "$GRAFANA_ENV" --json 2>/dev/null || true)"
        cn_msg="$(printf '%s' "$cn_res" | sed -n 's/.*"message"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        if printf '%s' "$cn_res" | grep -q '"ok":[[:space:]]*true'; then cn_ok=1; break; fi
        cn_err="$(printf '%s' "$cn_res" | sed -n 's/.*"error"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        sleep 10
        attempt=$((attempt + 1))
    done
    if [ "$cn_ok" -eq 1 ]; then
        cndash_status="${cn_msg:-中文仪表盘包核对完成}"
    else
        cndash_status="中文仪表盘包核对重导重试4次仍失败：${cn_err:-${cn_msg:-未知原因}}（稍后可在页面手动点击「升级后核对重导」）"
    fi
fi

# 汉化/中文包失败时 result message 明示部分成功，不冒充全部完成
partial_success=false
result_message="一键升级完成并通过健康验证！"
if [ "$zh_ok" -ne 1 ] || [ "$cn_ok" -ne 1 ]; then
    partial_success=true
    result_message="一键升级已完成并通过健康验证，但中文仪表盘未完全恢复（部分成功）：${zh_status}；${cndash_status}"
fi

checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
if [ "$JSON_OUTPUT" -eq 1 ]; then
    printf '{"ok":true,"partial_success":%s,"checked_at":"%s","old_version":"%s","target_version":"%s","best_registry":"%s","best_registry_url":"%s","backup_file":"%s","state_file":"%s","running_tm_tag":"%s","running_gf_tag":"%s","health_check":"正常","zh_reapply":"%s","cn_dashboards_verify":"%s","message":"%s"}\n' \
        "$partial_success" \
        "$checked_at" \
        "$(tm_json_escape "$old_tm_tag")" \
        "$(tm_json_escape "$TARGET_VERSION")" \
        "$(tm_json_escape "$SELECTED_REGISTRY")" \
        "$(tm_json_escape "$SELECTED_REGISTRY_URL")" \
        "$(tm_json_escape "$backup_file")" \
        "$(tm_json_escape "$state_file")" \
        "$(tm_json_escape "$run_tm_tag")" \
        "$(tm_json_escape "$run_gf_tag")" \
        "$(tm_json_escape "$zh_status")" \
        "$(tm_json_escape "$cndash_status")" \
        "$(tm_json_escape "$result_message")"
else
    if [ "$partial_success" = "true" ]; then
        printf '[OK] 一键升级部分成功：%s -> %s（版本与健康已验证，中文仪表盘未完全恢复）\n' "$old_tm_tag" "$TARGET_VERSION"
    else
        printf '[OK] 一键升级完成：%s -> %s\n' "$old_tm_tag" "$TARGET_VERSION"
    fi
    printf '  升级前备份: %s\n' "$backup_file"
    printf '  回滚状态文件: %s\n' "$state_file"
    printf '  汉化重刷: %s\n' "$zh_status"
    printf '  中文仪表盘包核对: %s\n' "$cndash_status"
fi
