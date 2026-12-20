#!/bin/sh
# TeslaMate 一键升级与自动重刷汉化脚本（二期第一批）
# 流程：前置检查 -> 记录旧镜像快照 -> 升级前强制逻辑备份 -> 拉新镜像重建(仅 teslamate/grafana，不动 postgres) -> 健康验证 -> 自动重刷汉化
# 安全约束：
# 1. 必须传入 --confirm-upgrade YES 才执行
# 2. 与 backup.sh 共用互斥锁，防并发
# 3. 严禁修改 PostgreSQL 镜像主版本，严禁使用 latest 作为目标版本
# 4. 升级前保存 upgrade-state-*.meta（权限 600），供 rollback.sh 双回滚使用
# 注意：本脚本尚未在真机实测演练，请务必先离线备份 ENCRYPTION_KEY。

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
    emit_err "无法确定合法目标版本号（禁止使用 latest），请手动指定如 4.5.1"
fi
printf '%s' "$TARGET_VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9]+)?$' || emit_err "目标版本号格式非法: $TARGET_VERSION"

tm_assert_not_web_dir "$BACKUP_DIR" || emit_err "安全拦截：备份目录禁止位于 Web 目录下"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

# 获取与 backup.sh 共用的互斥锁
if ! tm_acquire_lock "backup"; then
    emit_err "当前有备份或升级任务正在运行，已中止本次升级（互斥锁保护）"
fi
trap 'tm_release_lock' EXIT

# 0. PG 主版本跨版只读守卫（在备份与任何写操作之前执行，跨大版本立即拦截）
log_step "0/6 执行 PostgreSQL 主版本跨版只读守卫检查..."
run_pg_major_guard

# 检查剩余磁盘空间 (>= 2048 MB)
free_mb="$(df -Pm "$BACKUP_DIR" 2>/dev/null | awk 'NR==2 {print $4}' || echo 0)"
if tm_validate_positive_int "$free_mb" && [ "$free_mb" -lt 2048 ]; then
    emit_err "磁盘剩余空间不足（当前 ${free_mb}MB，一键升级要求至少 2048MB）"
fi

# 1. 记录升级前镜像快照（供双回滚使用）
log_step "1/6 记录当前镜像标签快照..."
ts="$(date '+%Y%m%d_%H%M%S')"
tm_container="$(docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /teslamate\/teslamate/ {print $1; exit}' || true)"
gf_container="$(docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /grafana/ {print $1; exit}' || true)"
old_tm_image="$( [ -n "$tm_container" ] && docker inspect -f '{{.Config.Image}}' "$tm_container" 2>/dev/null || echo '未知' )"
old_gf_image="$( [ -n "$gf_container" ] && docker inspect -f '{{.Config.Image}}' "$gf_container" 2>/dev/null || echo '未知' )"
old_tm_tag="未知"
case "$old_tm_image" in *:*) old_tm_tag="${old_tm_image##*:}" ;; esac
old_gf_tag="未知"
case "$old_gf_image" in *:*) old_gf_tag="${old_gf_image##*:}" ;; esac

# 2. 升级前强制逻辑备份（传入 --lock-held 复用当前互斥锁，自动打 pre-upgrade 锁定快照）
log_step "2/6 执行升级前强制数据库逻辑备份（自动生成 pre-upgrade 锁定快照）..."
backup_json="$(sh "${SCRIPT_DIR}/backup.sh" --source manual --pin --tag pre-upgrade --config "$CONFIG_FILE" --backup-dir "$BACKUP_DIR" --lock-held --non-interactive --json 2>/dev/null || true)"
backup_ok="$(printf '%s' "$backup_json" | grep -c '"ok":true' || true)"
backup_file="$(printf '%s' "$backup_json" | sed -n 's/.*"file"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
if [ "$backup_ok" -eq 0 ] || [ -z "$backup_file" ] || [ ! -f "$backup_file" ]; then
    emit_err "升级前强制备份失败，已中止升级（未改动任何容器）"
fi

# 备份当前 .env（若存在）
env_backup=""
if [ -f "${COMPOSE_DIR}/.env" ]; then
    env_backup="${BACKUP_DIR}/env_${ts}.bak"
    umask 077
    cp "${COMPOSE_DIR}/.env" "$env_backup"
    chmod 600 "$env_backup"
fi

# 写入升级状态元数据（供双回滚）
state_file="${BACKUP_DIR}/upgrade-state_${ts}.meta"
umask 077
{
    printf 'created_at=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'compose_dir=%s\n' "$COMPOSE_DIR"
    printf 'compose_file=%s\n' "$COMPOSE_FILE"
    printf 'old_tm_image=%s\n' "$old_tm_image"
    printf 'old_tm_tag=%s\n' "$old_tm_tag"
    printf 'old_gf_image=%s\n' "$old_gf_image"
    printf 'old_gf_tag=%s\n' "$old_gf_tag"
    printf 'target_version=%s\n' "$TARGET_VERSION"
    printf 'backup_file=%s\n' "$backup_file"
    printf 'env_backup=%s\n' "$env_backup"
} > "$state_file"
chmod 600 "$state_file"

# 3. 镜像源测活（复用 common/registry-check.sh）、更新版本号并拉取新镜像（仅更新 teslamate 与 grafana，绝不动 postgres）
if [ "$SKIP_REGISTRY_CHECK" -eq 0 ] && [ -f "${SCRIPT_DIR}/registry-check.sh" ]; then
    log_step "3/6 调用 registry-check.sh 测活镜像源..."
    reg_args="--check --probe-image teslamate/teslamate:${TARGET_VERSION} --json"
    if [ -n "$REGISTRY_CONFIG" ]; then
        reg_json="$(sh "${SCRIPT_DIR}/registry-check.sh" $reg_args --config "$REGISTRY_CONFIG" 2>/dev/null || true)"
    else
        reg_json="$(sh "${SCRIPT_DIR}/registry-check.sh" $reg_args 2>/dev/null || true)"
    fi
    if [ -n "$reg_json" ] && printf '%s' "$reg_json" | grep -q '"ok": *true'; then
        SELECTED_REGISTRY="$(printf '%s' "$reg_json" | sed -n 's/.*"best_registry"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        SELECTED_REGISTRY_URL="$(printf '%s' "$reg_json" | sed -n 's/.*"best_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        reg_rl="$(printf '%s' "$reg_json" | sed -n 's/.*"rate_limited"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)"
        [ -n "$reg_rl" ] || reg_rl=0
        if [ -z "$SELECTED_REGISTRY_URL" ]; then
            if [ "$reg_rl" -gt 0 ]; then
                emit_err "镜像源测活失败：全部镜像源不可用，且检测到 429 限流（建议登录 Docker Hub 或切换镜像源）"
            else
                emit_err "镜像源测活失败：未发现可用镜像源，已中止拉取（未改动 .env 与容器）"
            fi
        fi
        log_step "镜像源测活通过：优选 ${SELECTED_REGISTRY} (${SELECTED_REGISTRY_URL})"
    else
        log_step "提示：registry-check.sh 未返回有效 JSON，继续尝试拉取镜像"
    fi
fi

log_step "3/6 更新目标版本号为 ${TARGET_VERSION} 并拉取新镜像..."
if [ -f "${COMPOSE_DIR}/.env" ]; then
    tmp_env="${COMPOSE_DIR}/.env.tm_up.$$"
    umask 077
    sed \
        -e "s|^TESLAMATE_VERSION=.*|TESLAMATE_VERSION=${TARGET_VERSION}|" \
        -e "s|^GRAFANA_IMAGE_TAG=.*|GRAFANA_IMAGE_TAG=${TARGET_VERSION}|" \
        "${COMPOSE_DIR}/.env" > "$tmp_env"
    mv "$tmp_env" "${COMPOSE_DIR}/.env"
    chmod 600 "${COMPOSE_DIR}/.env"
fi

if ! (cd "$COMPOSE_DIR" && $COMPOSE_BIN -f "$COMPOSE_FILE" pull teslamate grafana) 2>&1 | tm_sanitize_stream >&2; then
    [ -n "$env_backup" ] && [ -f "$env_backup" ] && cp "$env_backup" "${COMPOSE_DIR}/.env" && chmod 600 "${COMPOSE_DIR}/.env"
    emit_err "拉取新镜像失败（已恢复原 .env 配置，容器未变更）"
fi

# 4. 重建并启动 teslamate 与 grafana（不动 database 数据卷）
log_step "4/6 启动新版 teslamate 与 grafana 容器..."
if ! (cd "$COMPOSE_DIR" && $COMPOSE_BIN -f "$COMPOSE_FILE" up -d --no-deps teslamate grafana) 2>&1 | tm_sanitize_stream >&2; then
    emit_err "启动新版容器失败！升级快照已保存至 ${state_file}，请执行 rollback.sh 双回滚"
fi

# 5. 健康验证（动态读取端口，不写死 4000）
log_step "5/6 等待 TeslaMate /health_check 就绪（最长 90 秒）..."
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

health_ok=0
i=0
while [ "$i" -lt 30 ]; do
    if command -v curl >/dev/null 2>&1 && curl -fsS --max-time 3 "http://${lan_ip}:${tm_port}/health_check" >/dev/null 2>&1; then
        health_ok=1
        break
    elif command -v wget >/dev/null 2>&1 && wget -qO- -T 3 "http://${lan_ip}:${tm_port}/health_check" >/dev/null 2>&1; then
        health_ok=1
        break
    fi
    sleep 3
    i=$((i + 1))
done

if [ "$health_ok" -ne 1 ]; then
    if [ "$AUTO_ROLLBACK" -eq 1 ]; then
        log_step "健康检查失败，触发自动双回滚..."
        tm_release_lock
        sh "${SCRIPT_DIR}/rollback.sh" --state-file "$state_file" --confirm-rollback YES --confirm-backup "$(basename "$backup_file")" --json >&2 || true
        emit_err "升级后 /health_check 未就绪，已尝试执行自动双回滚（状态记录：${state_file}）"
    fi
    emit_err "升级后 TeslaMate /health_check 在 90 秒内未就绪！升级快照已保存：${state_file}，可使用 rollback.sh 双回滚"
fi

# 6. 升级后自动重刷 Grafana 仪表盘汉化，并核对重导 wjsall 中文仪表盘包
log_step "6/6 检查并自动重刷 Grafana 仪表盘汉化与中文仪表盘包核对重导..."
zh_status="未配置 grafana.env，已跳过自动重刷汉化"
cndash_status="未配置 grafana.env，已跳过中文仪表盘包核对"
if [ -f "$GRAFANA_ENV" ]; then
    sleep 5
    zh_res="$(sh "${SCRIPT_DIR}/zh-pack/apply-zh.sh" --config "$GRAFANA_ENV" --json 2>/dev/null || true)"
    if printf '%s' "$zh_res" | grep -q '"ok":true'; then
        zh_status="已自动重刷 Grafana 仪表盘汉化成功"
    else
        zh_status="升级已成功，但自动重刷汉化失败（稍后可在页面手动点击「重刷仪表盘汉化」）"
    fi
    cn_res="$(sh "${SCRIPT_DIR}/cn-dashboards.sh" --verify-reimport --grafana-env "$GRAFANA_ENV" --json 2>/dev/null || true)"
    cn_msg="$(printf '%s' "$cn_res" | sed -n 's/.*"message"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    if printf '%s' "$cn_res" | grep -q '"ok":true'; then
        cndash_status="${cn_msg:-中文仪表盘包核对完成}"
    else
        cndash_status="中文仪表盘包核对重导失败（稍后可在页面手动点击「升级后核对重导」）"
    fi
fi

checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
if [ "$JSON_OUTPUT" -eq 1 ]; then
    printf '{"ok":true,"checked_at":"%s","old_version":"%s","target_version":"%s","best_registry":"%s","best_registry_url":"%s","backup_file":"%s","state_file":"%s","health_check":"正常","zh_reapply":"%s","cn_dashboards_verify":"%s","message":"一键升级完成并通过健康验证！"}\n' \
        "$checked_at" \
        "$(tm_json_escape "$old_tm_tag")" \
        "$(tm_json_escape "$TARGET_VERSION")" \
        "$(tm_json_escape "$SELECTED_REGISTRY")" \
        "$(tm_json_escape "$SELECTED_REGISTRY_URL")" \
        "$(tm_json_escape "$backup_file")" \
        "$(tm_json_escape "$state_file")" \
        "$(tm_json_escape "$zh_status")" \
        "$(tm_json_escape "$cndash_status")"
else
    printf '[OK] 一键升级完成：%s -> %s\n' "$old_tm_tag" "$TARGET_VERSION"
    printf '  升级前备份: %s\n' "$backup_file"
    printf '  回滚状态文件: %s\n' "$state_file"
    printf '  汉化重刷: %s\n' "$zh_status"
    printf '  中文仪表盘包核对: %s\n' "$cndash_status"
fi
