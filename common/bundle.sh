#!/bin/sh
# TeslaMate 加密迁移包导出 / 预检 / 导入脚本
# 安全约束：
# 1. 口令加密锁定 openssl enc -aes-256-cbc -pbkdf2 -iter 100000 -salt -md sha256
# 2. 口令仅通过 stdin 读取并经受限 600 临时文件 fd:3 传递给 openssl，绝不进命令行参数、环境变量或日志
# 3. 密钥收窄白名单导出，绝不整份乱带无关凭据；manifest.json 绝不含密钥明文
# 4. grafana.db 严禁热拷，仅允许容器内 sqlite3 .backup 一致性快照
# 5. 导入防路径穿越（包路径 + tar 成员路径双重校验）、坏包/错口令拒绝、查磁盘空间、导入前自动备份、多重确认、导入后行程/充电/围栏对账
# 6. 与 backup.sh / upgrade.sh / rollback.sh 共用互斥锁 tm_acquire_lock "backup"

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

ACTION=""
CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
GRAFANA_ENV="${GRAFANA_ENV:-/etc/teslamate-onekey/grafana.env}"
CN_DASH_STATE="${CN_DASH_STATE:-/etc/teslamate-onekey/cn-dashboards-state.json}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
COMPOSE_DIR="${COMPOSE_DIR:-}"
DB_CONTAINER="${DB_CONTAINER:-}"
TESLAMATE_CONTAINER="${TESLAMATE_CONTAINER:-}"
GRAFANA_CONTAINER="${GRAFANA_CONTAINER:-}"
DB_USER="${DATABASE_USER:-teslamate}"
DB_NAME="${DATABASE_NAME:-teslamate}"
LAN_IP="${LAN_IP:-127.0.0.1}"
TESLAMATE_PORT="${TESLAMATE_PORT:-4000}"
BUNDLE_FILE=""
OUTPUT_NAME=""
CONFIRM_IMPORT=""
CONFIRM_BUNDLE=""
REQUIRE_GRAFANA_DB=0
JSON_OUTPUT=0
MAX_BUNDLE_BYTES="${TM_MAX_BUNDLE_BYTES:-536870912}" # 512MB

# 严格收窄的 .env 白名单（仅允许导出迁移必需项，防止夹带无关凭据）
ENV_WHITELIST="ENCRYPTION_KEY DATABASE_USER DATABASE_PASS DATABASE_NAME GF_SECURITY_ADMIN_USER GF_SECURITY_ADMIN_PASSWORD LAN_IP VIRTUAL_HOST TESLAMATE_PORT GRAFANA_PORT TESLAMATE_VERSION GRAFANA_IMAGE GRAFANA_IMAGE_TAG POSTGRES_VERSION MOSQUITTO_VERSION TZ CHECK_ORIGIN TESLAMATE_CONTAINER DB_CONTAINER GRAFANA_CONTAINER MOSQUITTO_CONTAINER"

WORK_DIR=""
PASS_FILE=""

cleanup() {
    [ -n "$PASS_FILE" ] && [ -f "$PASS_FILE" ] && rm -f "$PASS_FILE" 2>/dev/null || true
    [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR" 2>/dev/null || true
    tm_release_lock
}
trap cleanup EXIT INT TERM

emit_err() {
    msg="$1"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"error":"%s","checked_at":"%s"}\n' \
            "$(tm_json_escape "$msg")" "$(date '+%Y-%m-%d %H:%M:%S')"
    else
        printf '[ERROR] %s\n' "$msg" >&2
    fi
    exit 1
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
            BACKUP_DIR) [ -n "$val" ] && BACKUP_DIR="$val" ;;
            COMPOSE_DIR) [ -n "$val" ] && COMPOSE_DIR="$val" ;;
            DB_CONTAINER) [ -n "$val" ] && DB_CONTAINER="$val" ;;
            TESLAMATE_CONTAINER) [ -n "$val" ] && TESLAMATE_CONTAINER="$val" ;;
            GRAFANA_CONTAINER) [ -n "$val" ] && GRAFANA_CONTAINER="$val" ;;
            DATABASE_USER) [ -n "$val" ] && DB_USER="$val" ;;
            DATABASE_NAME) [ -n "$val" ] && DB_NAME="$val" ;;
            LAN_IP) [ -n "$val" ] && LAN_IP="$val" ;;
            TESLAMATE_PORT) [ -n "$val" ] && TESLAMATE_PORT="$val" ;;
        esac
    done < "$file"
}

uci_fallback() {
    if command -v uci >/dev/null 2>&1; then
        [ -n "$COMPOSE_DIR" ] || COMPOSE_DIR="$(uci -q get teslamate.main.compose_dir 2>/dev/null || true)"
        if [ -z "${LAN_IP:-}" ] || [ "${LAN_IP}" = "127.0.0.1" ]; then
            v_ip="$(uci -q get teslamate.main.lan_ip 2>/dev/null || true)"
            [ -n "$v_ip" ] && LAN_IP="$v_ip"
        fi
        if [ -z "${TESLAMATE_PORT:-}" ] || [ "${TESLAMATE_PORT}" = "4000" ]; then
            v_port="$(uci -q get teslamate.main.teslamate_port 2>/dev/null || true)"
            [ -n "$v_port" ] && TESLAMATE_PORT="$v_port"
        fi
    fi
}

detect_container() {
    svc="$1"
    cur="$2"
    if [ -n "$cur" ]; then
        printf '%s' "$cur"
        return 0
    fi
    command -v docker >/dev/null 2>&1 || return 1
    case "$svc" in
        database)
            for c in teslamate-database teslamate-database-1 teslamate_database_1 database postgres; do
                docker inspect "$c" >/dev/null 2>&1 && { printf '%s' "$c"; return 0; }
            done
            docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /^postgres(:|$)/ {print $1; exit}'
            ;;
        teslamate)
            for c in teslamate teslamate-teslamate-1 teslamate_teslamate_1; do
                docker inspect "$c" >/dev/null 2>&1 && { printf '%s' "$c"; return 0; }
            done
            docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /teslamate\/teslamate/ {print $1; exit}'
            ;;
        grafana)
            for c in teslamate-grafana teslamate-grafana-1 teslamate_grafana_1 grafana; do
                docker inspect "$c" >/dev/null 2>&1 && { printf '%s' "$c"; return 0; }
            done
            docker ps -a --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /grafana/ {print $1; exit}'
            ;;
    esac
}

# 从 stdin 安全读取口令（支持 JSON {"passphrase":"...","confirm_passphrase":"..."} 或纯文本首行）
# 口令仅写入受限 600 临时文件，绝不回显、不进参数
read_passphrase_from_stdin() {
    require_confirm="${1:-0}"
    umask 077
    PASS_FILE="$(mktemp "${TMPDIR:-/tmp}/tm-bundle-pass.XXXXXX")"
    chmod 600 "$PASS_FILE"

    raw_in="$(cat)"
    [ -n "$raw_in" ] || emit_err "未通过 stdin 提供加密口令"

    PY="$(tm_find_python || true)"
    if [ -n "$PY" ]; then
        raw_tmp="$(mktemp "${TMPDIR:-/tmp}/tm-bundle-raw.XXXXXX")"
        chmod 600 "$raw_tmp"
        printf '%s' "$raw_in" > "$raw_tmp"
        parse_err="$("$PY" - "$PASS_FILE" "$require_confirm" "$raw_tmp" <<'PYEOF'
import json, sys

pass_file = sys.argv[1]
req_confirm = sys.argv[2] == "1"
with open(sys.argv[3], "r", encoding="utf-8") as rf:
    raw = rf.read()
trimmed = raw.strip()

pw = ""
pw2 = ""
if trimmed.startswith("{"):
    try:
        obj = json.loads(trimmed)
    except Exception:
        print("stdin JSON 格式错误")
        sys.exit(1)
    pw = str(obj.get("passphrase", ""))
    pw2 = str(obj.get("confirm_passphrase", ""))
    if req_confirm and pw != pw2:
        print("两次输入的加密口令不一致")
        sys.exit(1)
else:
    lines = raw.splitlines()
    pw = lines[0] if lines else ""
    if req_confirm and len(lines) >= 2 and lines[1] != pw:
        print("两次输入的加密口令不一致")
        sys.exit(1)

if len(pw) < 8:
    print("加密口令长度至少 8 位")
    sys.exit(1)
if len(pw) > 256:
    print("加密口令过长（最多 256 字符）")
    sys.exit(1)
if "\n" in pw or "\r" in pw or "\x00" in pw:
    print("加密口令不能包含换行符或空字符")
    sys.exit(1)

with open(pass_file, "w", encoding="utf-8", newline="\n") as f:
    f.write(pw + "\n")
PYEOF
        )" || { rm -f "$raw_tmp" 2>/dev/null || true; emit_err "${parse_err:-口令校验失败}"; }
        rm -f "$raw_tmp" 2>/dev/null || true
    else
        # 无 Python 时降级仅支持纯文本首行
        first_line="$(printf '%s\n' "$raw_in" | head -n 1 | tr -d '\r')"
        [ "${#first_line}" -ge 8 ] || emit_err "加密口令长度至少 8 位"
        printf '%s\n' "$first_line" > "$PASS_FILE"
    fi
}

# 校验包文件路径安全（防路径穿越、防符号链接、防 Web 目录、大小上限）
resolve_safe_bundle_path() {
    req="$1"
    [ -n "$req" ] || emit_err "缺少迁移包文件名"
    tm_validate_safe_filename "$req" || emit_err "安全拦截：非法文件名（禁止路径穿越与特殊字符）"
    printf '%s' "$req" | grep -Eq '^[A-Za-z0-9._-]+\.tmbundle\.enc$' || \
        emit_err "安全拦截：迁移包文件名必须以 .tmbundle.enc 结尾"

    cand=""
    for sub in "${BACKUP_DIR}/uploads" "${BACKUP_DIR}/bundles"; do
        if [ -e "${sub}/${req}" ]; then
            cand="${sub}/${req}"
            break
        fi
    done
    [ -n "$cand" ] || emit_err "未找到指定迁移包: $req"
    [ ! -L "$cand" ] || emit_err "安全拦截：拒绝读取符号链接文件"
    [ -f "$cand" ] || emit_err "目标不是普通文件: $req"

    tm_assert_not_web_dir "$(dirname "$cand")" || emit_err "安全拦截：迁移包路径位于 Web 目录"

    fsize="$(wc -c < "$cand" | tr -d ' ')"
    [ "$fsize" -gt 16 ] || emit_err "迁移包文件过小或为空，已拒绝"
    [ "$fsize" -le "$MAX_BUNDLE_BYTES" ] || emit_err "迁移包超出大小限制（上限 ${MAX_BUNDLE_BYTES} 字节）"

    # 校验 OpenSSL Salted__ 魔数
    magic="$(dd if="$cand" bs=1 count=8 2>/dev/null || true)"
    [ "$magic" = "Salted__" ] || emit_err "坏包拒绝：文件头不是有效的 OpenSSL 加密包（缺少 Salted__ 魔数）"

    RESOLVED_BUNDLE_PATH="$cand"
}

# 校验 tar 成员路径安全性（防 ZipSlip / TarSlip 路径穿越与符号链接注入）
validate_tar_members() {
    tar_gz="$1"
    bad_entry="$(tar -tzf "$tar_gz" 2>/dev/null | awk '
        /^\// { print "absolute:" $0; exit }
        /(^|\/)\.\.(\/|$)/ { print "traversal:" $0; exit }
        /\\/ { print "backslash:" $0; exit }
    ' || true)"
    if [ -n "$bad_entry" ]; then
        emit_err "安全拦截：归档内包含非法路径成员 ($bad_entry)，已拒绝解压"
    fi

    # 检查是否含符号链接/硬链接/设备文件（tar -tvzf 首字符应为 - 或 d）
    bad_type="$(tar -tvzf "$tar_gz" 2>/dev/null | awk '
        $1 !~ /^[-d]/ { print $1 " " $NF; exit }
    ' || true)"
    if [ -n "$bad_type" ]; then
        emit_err "安全拦截：归档内包含非普通文件/目录项 ($bad_type)，已拒绝解压"
    fi
}

# 从源 .env 按严格白名单过滤导出
extract_env_whitelist() {
    src_env="$1"
    dst_env="$2"
    keys_out="$3"
    umask 077
    : > "$dst_env"
    : > "$keys_out"
    [ -f "$src_env" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
        esac
        key="${line%%=*}"
        for allowed in $ENV_WHITELIST; do
            if [ "$key" = "$allowed" ]; then
                printf '%s\n' "$line" >> "$dst_env"
                printf '%s\n' "$key" >> "$keys_out"
                break
            fi
        done
    done < "$src_env"
    chmod 600 "$dst_env"
}

# 现有部署可能没有 .env、密钥直接写在 compose environment 里。
# 导出时按同一白名单从 compose 提取，避免迁移包漏掉 ENCRYPTION_KEY。
extract_compose_env_whitelist() {
    compose_file="$1"
    dst_env="$2"
    keys_out="$3"
    [ -f "$compose_file" ] || return 0
    PY="$(tm_find_python || true)"
    [ -n "$PY" ] || return 0
    "$PY" - "$compose_file" "$dst_env" "$keys_out" "$ENV_WHITELIST" <<'PYEOF'
import re, sys
compose, dst, keys_out, whitelist = sys.argv[1:5]
allowed = set(whitelist.split())
found = {}
for raw in open(compose, encoding="utf-8", errors="ignore"):
    line = raw.strip()
    if line.startswith("- "):
        line = line[2:].strip()
    m = re.match(r'^([A-Z][A-Z0-9_]*)=(.*)$', line)
    if not m:
        m = re.match(r'^([A-Z][A-Z0-9_]*):\s+(.+)$', line)
    if not m:
        continue
    k, v = m.group(1), m.group(2).strip().strip('"').strip("'")
    if k in allowed and v and not v.startswith("${"):
        found.setdefault(k, v)
existing = {}
try:
    for raw in open(dst, encoding="utf-8", errors="ignore"):
        if "=" in raw:
            k, v = raw.rstrip("\n").split("=", 1)
            existing[k] = v
except FileNotFoundError:
    pass
for k, v in found.items():
    existing.setdefault(k, v)
with open(dst, "w", encoding="utf-8") as f:
    for k in sorted(existing):
        f.write(f"{k}={existing[k]}\n")
with open(keys_out, "w", encoding="utf-8") as f:
    for k in sorted(existing):
        f.write(k + "\n")
PYEOF
    chmod 600 "$dst_env"
}

# 查询数据库对账统计（行程/充电/围栏/位置条数与最新时间）
query_db_reconcile_json() {
    dbc="$1"
    dbu="$2"
    dbn="$3"
    if [ -z "$dbc" ] || ! command -v docker >/dev/null 2>&1; then
        printf '{"available":false,"drives_count":"未知","drives_latest":"未知","charges_count":"未知","charges_latest":"未知","geofences_count":"未知","positions_count":"未知","positions_latest":"未知"}'
        return 0
    fi
    sql="SELECT 'drives|' || count(*) || '|' || COALESCE(to_char(max(start_date), 'YYYY-MM-DD HH24:MI:SS'), '无记录') FROM drives
UNION ALL SELECT 'charges|' || count(*) || '|' || COALESCE(to_char(max(date), 'YYYY-MM-DD HH24:MI:SS'), '无记录') FROM charges
UNION ALL SELECT 'geofences|' || count(*) || '|' || COALESCE(to_char(max(updated_at), 'YYYY-MM-DD HH24:MI:SS'), '无记录') FROM geofences
UNION ALL SELECT 'positions|' || count(*) || '|' || COALESCE(to_char(max(date), 'YYYY-MM-DD HH24:MI:SS'), '无记录') FROM positions;"
    raw="$(docker exec "$dbc" psql -U "$dbu" -d "$dbn" -At -c "$sql" 2>/dev/null || true)"
    if [ -z "$raw" ]; then
        printf '{"available":false,"drives_count":"未知","drives_latest":"未知","charges_count":"未知","charges_latest":"未知","geofences_count":"未知","positions_count":"未知","positions_latest":"未知"}'
        return 0
    fi
    d_cnt="未知"; d_lat="未知"
    c_cnt="未知"; c_lat="未知"
    g_cnt="未知"
    p_cnt="未知"; p_lat="未知"
    while IFS='|' read -r tbl cnt lat; do
        case "$tbl" in
            drives) d_cnt="$cnt"; d_lat="$lat" ;;
            charges) c_cnt="$cnt"; c_lat="$lat" ;;
            geofences) g_cnt="$cnt" ;;
            positions) p_cnt="$cnt"; p_lat="$lat" ;;
        esac
    done <<EOF_REC
$raw
EOF_REC
    printf '{"available":true,"drives_count":"%s","drives_latest":"%s","charges_count":"%s","charges_latest":"%s","geofences_count":"%s","positions_count":"%s","positions_latest":"%s"}' \
        "$(tm_json_escape "$d_cnt")" "$(tm_json_escape "$d_lat")" \
        "$(tm_json_escape "$c_cnt")" "$(tm_json_escape "$c_lat")" \
        "$(tm_json_escape "$g_cnt")" \
        "$(tm_json_escape "$p_cnt")" "$(tm_json_escape "$p_lat")"
}

# 检查磁盘剩余空间（MB）
check_disk_space_mb() {
    target_dir="$1"
    min_mb="$2"
    avail_kb="$(df -k "$target_dir" 2>/dev/null | awk 'NR==2 {print $4}' || true)"
    if tm_validate_positive_int "$avail_kb"; then
        avail_mb=$((avail_kb / 1024))
        [ "$avail_mb" -ge "$min_mb" ] || emit_err "磁盘可用空间不足：当前 ${avail_mb} MB，至少需要 ${min_mb} MB"
    fi
}

do_list() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    bundles_dir="${BACKUP_DIR}/bundles"
    uploads_dir="${BACKUP_DIR}/uploads"
    now_epoch="$(date +%s 2>/dev/null || echo 0)"
    items=""
    total=0

    for src_pair in "exported:${bundles_dir}" "uploaded:${uploads_dir}"; do
        kind="${src_pair%%:*}"
        dir="${src_pair#*:}"
        [ -d "$dir" ] || continue
        for f in $(ls -1t "${dir}"/*.tmbundle.enc 2>/dev/null || true); do
            [ -f "$f" ] && [ ! -L "$f" ] || continue
            fname="$(basename "$f")"
            fsize="$(wc -c < "$f" | tr -d ' ')"
            mtime_epoch="$(stat -c '%Y' "$f" 2>/dev/null || echo 0)"
            # BusyBox date 未必支持 @epoch：退回 stat 人类可读时间；管道 cut 会吞 stat 失败，空串再兜底未知
            mtime_str="$(date -d "@${mtime_epoch}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || stat -c '%y' "$f" 2>/dev/null | cut -d. -f1 || echo '未知')"
            [ -n "$mtime_str" ] || mtime_str="未知"
            sha_ok="unknown"
            if [ -f "${f}.sha256" ] && command -v sha256sum >/dev/null 2>&1; then
                exp="$(awk '{print $1}' "${f}.sha256" 2>/dev/null || true)"
                act="$(sha256sum "$f" 2>/dev/null | awk '{print $1}' || true)"
                if [ -n "$exp" ] && [ "$exp" = "$act" ]; then
                    sha_ok="verified"
                else
                    sha_ok="mismatch"
                fi
            fi
            is_old="false"
            if [ "$now_epoch" -gt 0 ] && [ "$mtime_epoch" -gt 0 ] && [ $((now_epoch - mtime_epoch)) -gt 604800 ]; then
                is_old="true"
            fi
            item="$(printf '{"file":"%s","source":"%s","size_bytes":%s,"mtime":"%s","sha256_status":"%s","is_old":%s}' \
                "$(tm_json_escape "$fname")" "$kind" "$fsize" "$(tm_json_escape "$mtime_str")" "$sha_ok" "$is_old")"
            if [ -z "$items" ]; then items="$item"; else items="${items},${item}"; fi
            total=$((total + 1))
        done
    done

    printf '{"ok":true,"checked_at":"%s","count":%s,"bundles":[%s]}\n' "$checked_at" "$total" "$items"
}

do_export() {
    command -v openssl >/dev/null 2>&1 || emit_err "缺少 openssl 依赖，无法加密迁移包"
    command -v tar >/dev/null 2>&1 || emit_err "缺少 tar 依赖，无法打包迁移包"
    command -v docker >/dev/null 2>&1 || emit_err "缺少 docker 依赖，无法导出数据库"
    tm_assert_not_web_dir "$BACKUP_DIR" || emit_err "安全拦截：备份目录不得位于 Web 目录下 ($BACKUP_DIR)"
    if [ -n "$OUTPUT_NAME" ]; then
        tm_validate_safe_filename "$OUTPUT_NAME" || emit_err "安全拦截：--output 只能是纯文件名（禁止路径穿越）"
        case "$OUTPUT_NAME" in
            *.tmbundle.enc) : ;;
            *) emit_err "安全拦截：--output 文件名必须以 .tmbundle.enc 结尾" ;;
        esac
    fi

    read_passphrase_from_stdin 1

    tm_acquire_lock "backup" || emit_err "当前有其他备份/导入/升级任务正在执行（互斥锁占用），请稍后再试"

    bundles_dir="${BACKUP_DIR}/bundles"
    mkdir -p "$bundles_dir"
    chmod 700 "$BACKUP_DIR" "$bundles_dir"
    check_disk_space_mb "$bundles_dir" 512

    DB_CONTAINER="$(detect_container database "$DB_CONTAINER" || true)"
    [ -n "$DB_CONTAINER" ] || emit_err "未检测到 PostgreSQL 容器，请检查配置"
    GF_CONTAINER="$(detect_container grafana "$GRAFANA_CONTAINER" || true)"

    umask 077
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tm-bundle-export.XXXXXX")"
    chmod 700 "$WORK_DIR"
    stage="${WORK_DIR}/bundle"
    mkdir -p "${stage}/db" "${stage}/config" "${stage}/grafana"

    # 1. 导出数据库逻辑备份（含行程/充电/围栏/令牌密文）
    pg_dump_file="${stage}/db/teslamate.dump"
    if ! docker exec "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" -Fc --no-owner --no-acl > "$pg_dump_file"; then
        emit_err "pg_dump 导出数据库失败"
    fi
    [ -s "$pg_dump_file" ] || emit_err "pg_dump 输出为空"

    # 2. 单独导出围栏电价表只读快照（便于迁移对账与审核）
    geofences_exported="false"
    if docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -c "\COPY geofences TO STDOUT WITH CSV HEADER" > "${stage}/db/geofences.csv" 2>/dev/null; then
        geofences_exported="true"
    else
        rm -f "${stage}/db/geofences.csv"
    fi

    # 3. 采集数据库对账基准
    reconcile_json="$(query_db_reconcile_json "$DB_CONTAINER" "$DB_USER" "$DB_NAME")"
    pg_ver="$(docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc "SHOW server_version;" 2>/dev/null || echo '未知')"

    # 4. 密钥与环境白名单导出（严格收窄，绝不整份照搬未知变量）
    env_src=""
    if [ -n "$COMPOSE_DIR" ] && [ -f "${COMPOSE_DIR}/.env" ]; then
        env_src="${COMPOSE_DIR}/.env"
    elif [ -f "$CONFIG_FILE" ]; then
        env_src="$CONFIG_FILE"
    fi
    env_keys_file="${WORK_DIR}/env_keys.txt"
    if [ -n "$env_src" ]; then
        extract_env_whitelist "$env_src" "${stage}/config/env-whitelist.env" "$env_keys_file"
    else
        : > "$env_keys_file"
        : > "${stage}/config/env-whitelist.env"
        chmod 600 "${stage}/config/env-whitelist.env"
    fi
    if [ -n "$COMPOSE_DIR" ]; then
        for cf in docker-compose.yml compose.yml; do
            if [ -f "${COMPOSE_DIR}/${cf}" ]; then
                extract_compose_env_whitelist "${COMPOSE_DIR}/${cf}" "${stage}/config/env-whitelist.env" "$env_keys_file"
                break
            fi
        done
    fi

    # 5. compose 与 UCI 配置
    if [ -n "$COMPOSE_DIR" ]; then
        for cf in docker-compose.yml compose.yml; do
            if [ -f "${COMPOSE_DIR}/${cf}" ]; then
                cp "${COMPOSE_DIR}/${cf}" "${stage}/config/docker-compose.yml"
                break
            fi
        done
    fi
    if [ -f /etc/config/teslamate ]; then
        cp /etc/config/teslamate "${stage}/config/uci-teslamate.conf"
    fi

    # 6. Grafana 配置/汉化状态 + grafana.db 一致性备份（严禁热拷！）
    gf_db_status="skipped_no_container"
    if [ -n "$GF_CONTAINER" ]; then
        if docker exec "$GF_CONTAINER" sh -c 'command -v sqlite3 >/dev/null 2>&1' 2>/dev/null; then
            tmp_gf="/tmp/tm_grafana_consistent_$$.db"
            if docker exec "$GF_CONTAINER" sqlite3 /var/lib/grafana/grafana.db ".backup '${tmp_gf}'" >/dev/null 2>&1 \
                && docker cp "${GF_CONTAINER}:${tmp_gf}" "${stage}/grafana/grafana.db" >/dev/null 2>&1; then
                docker exec "$GF_CONTAINER" rm -f "$tmp_gf" >/dev/null 2>&1 || true
                chmod 600 "${stage}/grafana/grafana.db"
                gf_db_status="sqlite3_consistent_backup"
            else
                docker exec "$GF_CONTAINER" rm -f "$tmp_gf" >/dev/null 2>&1 || true
                if [ "$REQUIRE_GRAFANA_DB" -eq 1 ]; then
                    emit_err "grafana.db sqlite3 一致性备份失败（已拒绝热拷）"
                fi
                gf_db_status="failed_refused_hot_copy"
            fi
        else
            if [ "$REQUIRE_GRAFANA_DB" -eq 1 ]; then
                emit_err "Grafana 容器内缺少 sqlite3，已拒绝热拷 grafana.db"
            fi
            gf_db_status="skipped_no_sqlite3_refused_hot_copy"
        fi
    fi

    # 仅导出 GRAFANA_URL（不盲带无关项），以及汉化状态与映射
    if [ -f "$GRAFANA_ENV" ]; then
        grep -E '^GRAFANA_URL=' "$GRAFANA_ENV" > "${stage}/grafana/grafana-url.env" 2>/dev/null || true
    fi
    [ -f "$CN_DASH_STATE" ] && cp "$CN_DASH_STATE" "${stage}/grafana/cn-dashboards-state.json"
    [ -f "${SCRIPT_DIR}/zh-pack/uid_map.json" ] && cp "${SCRIPT_DIR}/zh-pack/uid_map.json" "${stage}/grafana/uid_map.json"

    # 7. 生成 manifest.json（记录所有文件 SHA256 与基准，绝不含密钥值）
    created_at="$(date '+%Y-%m-%d %H:%M:%S')"
    PY="$(tm_find_python || true)"
    if [ -n "$PY" ]; then
        "$PY" - "$stage" "$env_keys_file" "$created_at" "$pg_ver" "$gf_db_status" "$geofences_exported" "$reconcile_json" <<'PYEOF'
import hashlib, json, os, sys

stage, keys_file, created_at, pg_ver, gf_db_status, gf_csv, rec_raw = sys.argv[1:8]
files_sha = {}
for root, _, filenames in os.walk(stage):
    for fn in sorted(filenames):
        full = os.path.join(root, fn)
        rel = os.path.relpath(full, stage).replace("\\", "/")
        if rel == "manifest.json":
            continue
        h = hashlib.sha256()
        with open(full, "rb") as f:
            while True:
                chunk = f.read(65536)
                if not chunk:
                    break
                h.update(chunk)
        files_sha[rel] = {"sha256": h.hexdigest(), "size": os.path.getsize(full)}

env_keys = []
if os.path.isfile(keys_file):
    with open(keys_file, "r", encoding="utf-8") as f:
        env_keys = [line.strip() for line in f if line.strip()]

try:
    reconcile = json.loads(rec_raw)
except Exception:
    reconcile = {"available": False}

manifest = {
    "format_version": "2.2",
    "created_at": created_at,
    "cipher": "aes-256-cbc-pbkdf2-iter100000-sha256",
    "pg_version": pg_ver.strip(),
    "grafana_db_status": gf_db_status,
    "geofences_snapshot_included": (gf_csv == "true"),
    "env_whitelist_keys": env_keys,
    "reconcile_baseline": reconcile,
    "files": files_sha
}
with open(os.path.join(stage, "manifest.json"), "w", encoding="utf-8") as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)
PYEOF
    else
        printf '{"format_version":"2.2","created_at":"%s","cipher":"aes-256-cbc-pbkdf2-iter100000-sha256","pg_version":"%s","grafana_db_status":"%s","reconcile_baseline":%s}\n' \
            "$created_at" "$(tm_json_escape "$pg_ver")" "$gf_db_status" "$reconcile_json" > "${stage}/manifest.json"
    fi

    # 8. 打包并用 openssl 锁定 -md sha256 加密（口令经 fd:3 传入）
    ts="$(date '+%Y%m%d_%H%M%S')"
    out_name="${OUTPUT_NAME:-teslamate_bundle_${ts}.tmbundle.enc}"
    out_path="${bundles_dir}/${out_name}"
    raw_tgz="${WORK_DIR}/bundle.tar.gz"

    tar -czf "$raw_tgz" -C "$stage" .
    if ! openssl enc -aes-256-cbc -pbkdf2 -iter 100000 -salt -md sha256 \
        -in "$raw_tgz" -out "$out_path" -pass stdin < "$PASS_FILE"; then
        rm -f "$out_path"
        emit_err "openssl 加密迁移包失败"
    fi
    chmod 600 "$out_path"

    sha_val="未知"
    if command -v sha256sum >/dev/null 2>&1; then
        sha_val="$(sha256sum "$out_path" | awk '{print $1}')"
        printf '%s  %s\n' "$sha_val" "$out_name" > "${out_path}.sha256"
        chmod 600 "${out_path}.sha256"
    fi
    fsize="$(wc -c < "$out_path" | tr -d ' ')"

    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"action":"export","file":"%s","size_bytes":%s,"sha256":"%s","created_at":"%s","grafana_db_status":"%s","reconcile_baseline":%s,"message":"加密迁移包导出成功，请妥善保管口令并及时下载离线保存"}\n' \
            "$(tm_json_escape "$out_name")" "$fsize" "$(tm_json_escape "$sha_val")" \
            "$created_at" "$gf_db_status" "$reconcile_json"
    else
        printf '[OK] 加密迁移包导出成功: %s (%s bytes)\n' "$out_path" "$fsize"
    fi
}

# 解密并校验包完整性、tar 防路径穿越、manifest 校验，解压到 WORK_DIR/extracted
decrypt_and_verify_bundle() {
    enc_path="$1"
    command -v openssl >/dev/null 2>&1 || emit_err "缺少 openssl 依赖，无法解密迁移包"
    command -v tar >/dev/null 2>&1 || emit_err "缺少 tar 依赖，无法解包"

    umask 077
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tm-bundle-import.XXXXXX")"
    chmod 700 "$WORK_DIR"
    dec_tgz="${WORK_DIR}/decrypted.tar.gz"
    extract_dir="${WORK_DIR}/extracted"
    mkdir -p "$extract_dir"

    if ! openssl enc -d -aes-256-cbc -pbkdf2 -iter 100000 -md sha256 \
        -in "$enc_path" -out "$dec_tgz" -pass stdin < "$PASS_FILE" 2>/dev/null; then
        emit_err "解密失败：口令错误或迁移包已损坏/被篡改"
    fi

    # 校验是否为合法 gzip/tar
    if ! tar -tzf "$dec_tgz" >/dev/null 2>&1; then
        emit_err "坏包拒绝：解密后的归档损坏或不是有效的 tar.gz"
    fi

    # 双重防路径穿越与符号链接检查
    validate_tar_members "$dec_tgz"

    tar -xzf "$dec_tgz" -C "$extract_dir"
    [ -f "${extract_dir}/manifest.json" ] || emit_err "坏包拒绝：归档缺少 manifest.json"
    [ -f "${extract_dir}/db/teslamate.dump" ] || emit_err "坏包拒绝：归档缺少 db/teslamate.dump"

    # 校验 manifest.json 中记录的内部文件 SHA256
    PY="$(tm_find_python || true)"
    if [ -n "$PY" ]; then
        v_err="$("$PY" - "$extract_dir" <<'PYEOF'
import hashlib, json, os, sys

base = sys.argv[1]
try:
    with open(os.path.join(base, "manifest.json"), "r", encoding="utf-8") as f:
        m = json.load(f)
except Exception as e:
    print(f"manifest.json 解析失败: {e}")
    sys.exit(1)

files = m.get("files", {})
if not isinstance(files, dict):
    print("manifest.json files 字段格式非法")
    sys.exit(1)

for rel, meta in files.items():
    if rel.startswith("/") or ".." in rel.split("/") or "\\" in rel:
        print(f"manifest 包含非法路径: {rel}")
        sys.exit(1)
    fp = os.path.join(base, rel)
    if not os.path.isfile(fp) or os.path.islink(fp):
        print(f"归档缺失或非普通文件: {rel}")
        sys.exit(1)
    expected = meta.get("sha256", "")
    if expected:
        h = hashlib.sha256()
        with open(fp, "rb") as f:
            while True:
                c = f.read(65536)
                if not c:
                    break
                h.update(c)
        if h.hexdigest() != expected:
            print(f"文件 SHA256 校验失败: {rel}")
            sys.exit(1)
PYEOF
        )" || emit_err "归档完整性校验失败: ${v_err}"
    fi
}

do_inspect() {
    resolve_safe_bundle_path "$BUNDLE_FILE"
    enc_path="$RESOLVED_BUNDLE_PATH"
    read_passphrase_from_stdin 0
    decrypt_and_verify_bundle "$enc_path"
    manifest_raw="$(cat "${WORK_DIR}/extracted/manifest.json")"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"action":"inspect","file":"%s","manifest":%s,"message":"口令验证与归档完整性预检通过，尚未修改任何宿主机数据"}\n' \
            "$(tm_json_escape "$(basename "$enc_path")")" "$manifest_raw"
    else
        printf '[OK] 预检通过: %s\n' "$enc_path"
        cat "${WORK_DIR}/extracted/manifest.json"
    fi
}

do_import() {
    resolve_safe_bundle_path "$BUNDLE_FILE"
    enc_path="$RESOLVED_BUNDLE_PATH"
    base_name="$(basename "$enc_path")"

    # 多重确认拦截
    [ "$CONFIRM_IMPORT" = "YES" ] || emit_err "多重确认未通过：缺少确认口令 confirm_import=YES"
    [ "$CONFIRM_BUNDLE" = "$base_name" ] || emit_err "多重确认未通过：确认文件名与目标包名不一致"

    command -v docker >/dev/null 2>&1 || emit_err "缺少 docker 依赖，无法导入数据库"
    read_passphrase_from_stdin 0

    tm_acquire_lock "backup" || emit_err "当前有其他备份/导入/升级任务正在执行（互斥锁占用），请稍后再试"

    # 检查磁盘空间（>= 包大小*3 且 >= 512MB）
    fsize="$(wc -c < "$enc_path" | tr -d ' ')"
    need_mb=$(( (fsize * 3) / 1048576 + 128 ))
    [ "$need_mb" -ge 512 ] || need_mb=512
    check_disk_space_mb "${TMPDIR:-/tmp}" "$need_mb"
    check_disk_space_mb "$BACKUP_DIR" 512

    # 解密、防路径穿越、SHA256 完整性预检（全部通过前不动任何宿主机数据）
    decrypt_and_verify_bundle "$enc_path"
    extract_dir="${WORK_DIR}/extracted"

    DB_CONTAINER="$(detect_container database "$DB_CONTAINER" || true)"
    [ -n "$DB_CONTAINER" ] || emit_err "未检测到 PostgreSQL 容器"
    TESLAMATE_CONTAINER="$(detect_container teslamate "$TESLAMATE_CONTAINER" || true)"

    # pg_restore --list 预检 dump 合法性
    if ! docker exec -i "$DB_CONTAINER" pg_restore --list < "${extract_dir}/db/teslamate.dump" >/dev/null 2>&1; then
        emit_err "坏包拒绝：db/teslamate.dump 无法通过 pg_restore --list 验证，未修改任何现有数据"
    fi

    # 导入前自动备份当前数据（数据库 + 当前 .env）
    pre_backup_ok="false"
    if [ -f "${SCRIPT_DIR}/backup.sh" ]; then
        if sh "${SCRIPT_DIR}/backup.sh" --config "$CONFIG_FILE" --backup-dir "$BACKUP_DIR" --lock-held --non-interactive >/dev/null 2>&1; then
            pre_backup_ok="true"
        else
            emit_err "导入前自动备份当前数据库失败，为保护数据已中止导入"
        fi
    fi
    if [ -n "$COMPOSE_DIR" ] && [ -f "${COMPOSE_DIR}/.env" ]; then
        cp "${COMPOSE_DIR}/.env" "${BACKUP_DIR}/env_pre_import_$(date '+%Y%m%d_%H%M%S').bak"
        chmod 600 "${BACKUP_DIR}"/env_pre_import_*.bak 2>/dev/null || true
    fi

    # 停止 TeslaMate 防止并发写入
    tm_was_running=0
    if [ -n "$TESLAMATE_CONTAINER" ]; then
        st="$(docker inspect -f '{{.State.Running}}' "$TESLAMATE_CONTAINER" 2>/dev/null || echo false)"
        if [ "$st" = "true" ]; then
            tm_was_running=1
            docker stop "$TESLAMATE_CONTAINER" >/dev/null 2>&1 || true
        fi
    fi

    # 断开残留连接并单事务还原数据库
    docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d postgres -c \
        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${DB_NAME}' AND pid <> pg_backend_pid();" >/dev/null 2>&1 || true

    if ! docker exec -i "$DB_CONTAINER" pg_restore \
        -U "$DB_USER" -d "$DB_NAME" \
        --clean --if-exists --no-owner --no-acl --single-transaction \
        < "${extract_dir}/db/teslamate.dump" >/dev/null 2>&1; then
        emit_err "pg_restore 还原失败，事务已回滚，导入前备份保存在 ${BACKUP_DIR}"
    fi

    # 还原白名单 .env（仅在 compose_dir 存在时合并覆盖白名单键，保持 600 权限）
    env_restored="false"
    if [ -n "$COMPOSE_DIR" ] && [ -d "$COMPOSE_DIR" ] && [ -f "${extract_dir}/config/env-whitelist.env" ]; then
        target_env="${COMPOSE_DIR}/.env"
        umask 077
        if [ -f "$target_env" ]; then
            cp "$target_env" "${WORK_DIR}/merged.env"
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in ''|'#'*) continue ;; esac
                k="${line%%=*}"
                grep -v "^${k}=" "${WORK_DIR}/merged.env" > "${WORK_DIR}/merged.tmp" 2>/dev/null || true
                printf '%s\n' "$line" >> "${WORK_DIR}/merged.tmp"
                mv "${WORK_DIR}/merged.tmp" "${WORK_DIR}/merged.env"
            done < "${extract_dir}/config/env-whitelist.env"
            mv "${WORK_DIR}/merged.env" "$target_env"
        else
            cp "${extract_dir}/config/env-whitelist.env" "$target_env"
        fi
        chmod 600 "$target_env"
        env_restored="true"
    fi

    # 还原汉化状态文件（600 权限）
    if [ -f "${extract_dir}/grafana/cn-dashboards-state.json" ]; then
        mkdir -p "$(dirname "$CN_DASH_STATE")"
        cp "${extract_dir}/grafana/cn-dashboards-state.json" "$CN_DASH_STATE"
        chmod 600 "$CN_DASH_STATE"
    fi

    # 启动 TeslaMate
    if [ "$tm_was_running" -eq 1 ] && [ -n "$TESLAMATE_CONTAINER" ]; then
        docker start "$TESLAMATE_CONTAINER" >/dev/null 2>&1 || true
        sleep 4
    fi

    # 导入后对账：行程/充电/围栏/位置条数与最新时间
    after_reconcile="$(query_db_reconcile_json "$DB_CONTAINER" "$DB_USER" "$DB_NAME")"
    manifest_raw="$(cat "${extract_dir}/manifest.json")"

    health_status="未知"
    if command -v curl >/dev/null 2>&1; then
        if curl -fsS --max-time 8 "http://${LAN_IP}:${TESLAMATE_PORT}/health_check" >/dev/null 2>&1; then
            health_status="正常"
        else
            health_status="启动中或未就绪"
        fi
    fi

    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"action":"import","file":"%s","pre_backup_done":%s,"env_restored":%s,"health_check":"%s","reconcile_after":%s,"manifest":%s,"message":"迁移包导入完成，请核对下方行程/充电条数与最新时间对账结果"}\n' \
            "$(tm_json_escape "$base_name")" "$pre_backup_ok" "$env_restored" \
            "$(tm_json_escape "$health_status")" "$after_reconcile" "$manifest_raw"
    else
        printf '[OK] 迁移包导入完成: %s (健康检查: %s)\n' "$base_name" "$health_status"
    fi
}

load_safe_env "$CONFIG_FILE"
uci_fallback

while [ $# -gt 0 ]; do
    case "$1" in
        --export) ACTION="export"; shift ;;
        --list) ACTION="list"; shift ;;
        --inspect) ACTION="inspect"; shift ;;
        --import) ACTION="import"; shift ;;
        --file) [ $# -ge 2 ] || emit_err "缺少 --file 参数"; BUNDLE_FILE="$2"; shift 2 ;;
        --output) [ $# -ge 2 ] || emit_err "缺少 --output 参数"; OUTPUT_NAME="$2"; shift 2 ;;
        --config) [ $# -ge 2 ] || emit_err "缺少 --config 参数"; CONFIG_FILE="$2"; load_safe_env "$CONFIG_FILE"; shift 2 ;;
        --grafana-env) [ $# -ge 2 ] || emit_err "缺少 --grafana-env 参数"; GRAFANA_ENV="$2"; shift 2 ;;
        --backup-dir) [ $# -ge 2 ] || emit_err "缺少 --backup-dir 参数"; BACKUP_DIR="$2"; shift 2 ;;
        --compose-dir) [ $# -ge 2 ] || emit_err "缺少 --compose-dir 参数"; COMPOSE_DIR="$2"; shift 2 ;;
        --confirm-import) [ $# -ge 2 ] || emit_err "缺少 --confirm-import 参数"; CONFIRM_IMPORT="$2"; shift 2 ;;
        --confirm-bundle) [ $# -ge 2 ] || emit_err "缺少 --confirm-bundle 参数"; CONFIRM_BUNDLE="$2"; shift 2 ;;
        --require-grafana-db) REQUIRE_GRAFANA_DB=1; shift ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help)
            printf '用法: bundle.sh [--export|--list|--inspect|--import] [--file <文件名>] [--output <文件名.tmbundle.enc>] [--backup-dir <目录>] [--json]\n'
            exit 0
            ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

case "$ACTION" in
    export) do_export ;;
    list) do_list ;;
    inspect) do_inspect ;;
    import) do_import ;;
    *) emit_err "必须指定操作：--export / --list / --inspect / --import" ;;
esac
