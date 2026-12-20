#!/bin/sh
# TeslaMate / Grafana 端口修改、冲突检测、健康验证与失败自动回滚脚本（二期第二批）
# 安全约束：
# 1. 端口严格校验：纯数字 1024-65535，且 TeslaMate 端口与 Grafana 端口不得相同
# 2. 冲突检测：检测宿主机端口占用，被占用立刻拒绝
# 3. 同步更新 compose_dir/.env、/etc/teslamate-onekey/grafana.env（仅改 URL 端口，保持 600 权限）、UCI 配置
# 4. 改后健康验证：同时校验 TeslaMate /health_check 与 Grafana /api/health
# 5. 失败自动回滚：重建或健康验证失败自动恢复原 .env / grafana.env / UCI 并重启原端口容器
# 6. 与 backup.sh / upgrade.sh / bundle.sh 共用互斥锁 tm_acquire_lock "backup"

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

ACTION="get"
CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
GRAFANA_ENV="${GRAFANA_ENV:-/etc/teslamate-onekey/grafana.env}"
COMPOSE_DIR="${COMPOSE_DIR:-}"
LAN_IP_ENV="${LAN_IP:-}"
TM_PORT_ENV="${TESLAMATE_PORT:-}"
GF_PORT_ENV="${GRAFANA_PORT:-}"
LAN_IP="${LAN_IP_ENV:-127.0.0.1}"
CUR_TM_PORT="${TM_PORT_ENV:-4000}"
CUR_GF_PORT="${GF_PORT_ENV:-3000}"
NEW_TM_PORT=""
NEW_GF_PORT=""
CONFIRM_PORT=""
JSON_OUTPUT=0
HEALTH_TIMEOUT=45

SNAP_DIR=""
COMPOSE_FILE=""
ENV_EXISTED=0
cleanup() {
    [ -n "$SNAP_DIR" ] && [ -d "$SNAP_DIR" ] && rm -rf "$SNAP_DIR" 2>/dev/null || true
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

load_current_config() {
    if [ -f "$CONFIG_FILE" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in ''|'#'*) continue ;; esac
            k="${line%%=*}"
            v="${line#*=}"
            v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
            case "$k" in
                COMPOSE_DIR) [ -n "$v" ] && [ -z "$COMPOSE_DIR" ] && COMPOSE_DIR="$v" ;;
                LAN_IP) [ -n "$v" ] && LAN_IP="$v" ;;
                TESLAMATE_PORT) [ -n "$v" ] && CUR_TM_PORT="$v" ;;
                GRAFANA_PORT) [ -n "$v" ] && CUR_GF_PORT="$v" ;;
            esac
        done < "$CONFIG_FILE"
    fi
    if command -v uci >/dev/null 2>&1; then
        u_cd="$(uci -q get teslamate.main.compose_dir 2>/dev/null || true)"
        [ -n "$u_cd" ] && [ -z "$COMPOSE_DIR" ] && COMPOSE_DIR="$u_cd"
        if [ -z "$LAN_IP_ENV" ]; then
            u_ip="$(uci -q get teslamate.main.lan_ip 2>/dev/null || true)"
            [ -n "$u_ip" ] && LAN_IP="$u_ip"
            [ -n "$LAN_IP" ] || LAN_IP="$(uci -q get network.lan.ipaddr 2>/dev/null || echo '127.0.0.1')"
        fi
        if [ -z "$TM_PORT_ENV" ]; then
            u_tp="$(uci -q get teslamate.main.teslamate_port 2>/dev/null || true)"
            [ -n "$u_tp" ] && CUR_TM_PORT="$u_tp"
        fi
        if [ -z "$GF_PORT_ENV" ]; then
            u_gp="$(uci -q get teslamate.main.grafana_port 2>/dev/null || true)"
            [ -n "$u_gp" ] && CUR_GF_PORT="$u_gp"
        fi
    fi
    [ -n "$LAN_IP" ] || LAN_IP="127.0.0.1"
    if [ -n "$COMPOSE_DIR" ] && [ -f "${COMPOSE_DIR}/.env" ]; then
        e_ip="$(grep -E '^LAN_IP=' "${COMPOSE_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'\r" || true)"
        [ -n "$e_ip" ] && [ "$e_ip" != "REPLACE_WITH_LAN_IP" ] && LAN_IP="$e_ip"
        e_tp="$(grep -E '^TESLAMATE_PORT=' "${COMPOSE_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'\r" || true)"
        [ -n "$e_tp" ] && CUR_TM_PORT="$e_tp"
        e_gp="$(grep -E '^GRAFANA_PORT=' "${COMPOSE_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'\r" || true)"
        [ -n "$e_gp" ] && CUR_GF_PORT="$e_gp"
    fi
    return 0
}

validate_port_range() {
    p="$1"
    label="$2"
    tm_validate_positive_int "$p" || emit_err "${label}端口格式非法（必须为纯整数）: ${p}"
    if [ "$p" -lt 1024 ] || [ "$p" -gt 65535 ]; then
        emit_err "${label}端口超出允许范围（必须为 1024-65535，禁止特权端口）: ${p}"
    fi
}

# 检测端口是否已被宿主机监听（返回 0 表示已被占用，返回 1 表示空闲）
is_port_in_use() {
    port="$1"
    # 1. 优先使用 Python 实测 bind（跨平台最准确，Windows/Linux 均可测）
    PY="$(tm_find_python || true)"
    if [ -n "$PY" ]; then
        if "$PY" - "$port" "$LAN_IP" <<'PYEOF'
import socket, sys
port = int(sys.argv[1])
host = sys.argv[2]
# 检查能否连接 127.0.0.1 或目标 LAN_IP
for addr in ("127.0.0.1", host):
    if not addr:
        continue
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(0.4)
    try:
        if s.connect_ex((addr, port)) == 0:
            sys.exit(0) # 已占用
    except Exception:
        pass
    finally:
        s.close()
# 尝试监听探测冲突
s2 = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s2.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    s2.bind(("0.0.0.0", port))
except OSError:
    sys.exit(0) # 绑定失败，说明已被占用
finally:
    s2.close()
sys.exit(1) # 空闲
PYEOF
        then
            return 0
        else
            return 1
        fi
    fi

    # 2. 降级使用 ss / netstat
    if command -v ss >/dev/null 2>&1; then
        if ss -lnt 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\\.)${port}$"; then
            return 0
        fi
        return 1
    fi
    if command -v netstat >/dev/null 2>&1; then
        if netstat -lnt 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\\.)${port}$"; then
            return 0
        fi
        return 1
    fi
    return 1
}

validate_ports_and_conflicts() {
    validate_port_range "$NEW_TM_PORT" "TeslaMate"
    validate_port_range "$NEW_GF_PORT" "Grafana"
    if [ "$NEW_TM_PORT" = "$NEW_GF_PORT" ]; then
        emit_err "TeslaMate 端口与 Grafana 端口不能相同（当前均为 ${NEW_TM_PORT}）"
    fi

    if [ "$NEW_TM_PORT" != "$CUR_TM_PORT" ]; then
        if is_port_in_use "$NEW_TM_PORT"; then
            emit_err "端口冲突：目标 TeslaMate 端口 ${NEW_TM_PORT} 已被其他服务占用，已拒绝修改"
        fi
    fi
    if [ "$NEW_GF_PORT" != "$CUR_GF_PORT" ]; then
        if is_port_in_use "$NEW_GF_PORT"; then
            emit_err "端口冲突：目标 Grafana 端口 ${NEW_GF_PORT} 已被其他服务占用，已拒绝修改"
        fi
    fi
}

find_compose_file() {
    if [ -f "${COMPOSE_DIR}/docker-compose.yml" ]; then
        COMPOSE_FILE="${COMPOSE_DIR}/docker-compose.yml"
    elif [ -f "${COMPOSE_DIR}/compose.yml" ]; then
        COMPOSE_FILE="${COMPOSE_DIR}/compose.yml"
    else
        COMPOSE_FILE=""
    fi
}

# 支持两类现有部署：
# 1) compose 端口写成 ${TESLAMATE_PORT:-4000}:4000 / ${GRAFANA_PORT:-3000}:3000（只改 .env）
# 2) compose 端口写死 4000:4000 / 3000:3000（同步改 compose 映射，失败完整回滚）
# 只改 teslamate/grafana 两个 service 的 ports 列表，不碰环境变量与密钥。
update_compose_ports() {
    [ -n "$COMPOSE_FILE" ] || return 0
    PY="$(tm_find_python || true)"
    [ -n "$PY" ] || emit_err "缺少 python3，无法安全更新 compose 端口映射"
    "$PY" - "$COMPOSE_FILE" "$NEW_TM_PORT" "$NEW_GF_PORT" <<'PYEOF'
import re, sys
path, tm_port, gf_port = sys.argv[1], sys.argv[2], sys.argv[3]
targets = {"teslamate": (tm_port, "4000"), "grafana": (gf_port, "3000")}
lines = open(path, encoding="utf-8").read().splitlines(True)
service = None
in_ports = False
changed = {k: False for k in targets}
env_ref = {k: False for k in targets}
out = []
for line in lines:
    m = re.match(r'^  ([A-Za-z0-9_.-]+):\s*$', line)
    if m:
        service = m.group(1)
        in_ports = False
    elif re.match(r'^    ports:\s*$', line):
        in_ports = service in targets
    elif in_ports and re.match(r'^    [A-Za-z0-9_.-]+:', line):
        in_ports = False
    if in_ports and service in targets:
        new_port, container_port = targets[service]
        if '${TESLAMATE_PORT' in line or '${GRAFANA_PORT' in line:
            env_ref[service] = True
        else:
            # - 4000:4000 / - "192.168.1.1:4000:4000" / - 127.0.0.1:4000:4000/tcp
            pat = re.compile(r'^(\s*-\s*["\']?(?:[0-9.]+:)?)([0-9]+)(:' + container_port + r'(?:/tcp)?["\']?\s*)$')
            mm = pat.match(line.rstrip('\n'))
            if mm:
                line = f"{mm.group(1)}{new_port}{mm.group(3)}\n"
                changed[service] = True
    out.append(line)
missing = [k for k in targets if not changed[k] and not env_ref[k]]
if missing:
    sys.stderr.write("compose 中未找到可更新的端口映射: " + ",".join(missing) + "\n")
    sys.exit(2)
tmp = path + ".tmp.port"
with open(tmp, "w", encoding="utf-8") as f:
    f.writelines(out)
import os, stat
os.chmod(tmp, stat.S_IMODE(os.stat(path).st_mode))
os.replace(tmp, path)
PYEOF
}

update_env_kv() {
    file="$1"
    key="$2"
    val="$3"
    tmp="${file}.tmp.$$"
    umask 077
    if [ -f "$file" ]; then
        grep -v "^${key}=" "$file" > "$tmp" 2>/dev/null || true
    else
        : > "$tmp"
    fi
    printf '%s=%s\n' "$key" "$val" >> "$tmp"
    mv "$tmp" "$file"
    chmod 600 "$file"
}

update_grafana_env_port() {
    file="$1"
    new_port="$2"
    [ -f "$file" ] || return 0
    tmp="${file}.tmp.$$"
    umask 077
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            GRAFANA_URL=*)
                old_url="${line#GRAFANA_URL=}"
                old_url="${old_url#\"}"; old_url="${old_url%\"}"
                # 仅替换 http(s)://host:port 中的端口部分，不动其他路径或配置
                new_url="$(printf '%s' "$old_url" | sed -E "s|^(https?://[^/:]+)(:[0-9]+)?(.*)$|\1:${new_port}\3|")"
                printf 'GRAFANA_URL=%s\n' "$new_url" >> "$tmp"
                ;;
            *)
                printf '%s\n' "$line" >> "$tmp"
                ;;
        esac
    done < "$file"
    mv "$tmp" "$file"
    chmod 600 "$file"
}

update_uci_ports() {
    tp="$1"
    gp="$2"
    if command -v uci >/dev/null 2>&1; then
        uci set "teslamate.main.teslamate_port=${tp}" 2>/dev/null || true
        uci set "teslamate.main.grafana_port=${gp}" 2>/dev/null || true
        uci commit teslamate 2>/dev/null || true
    fi
}

run_compose_up() {
    cdir="$1"
    if docker compose version >/dev/null 2>&1; then
        (cd "$cdir" && docker compose up -d teslamate grafana) >/dev/null 2>&1
    elif command -v docker-compose >/dev/null 2>&1; then
        (cd "$cdir" && docker-compose up -d teslamate grafana) >/dev/null 2>&1
    else
        return 1
    fi
}

probe_url() {
    url="$1"
    if command -v curl >/dev/null 2>&1; then
        curl -fsS --max-time 4 "$url" >/dev/null 2>&1
        return $?
    elif command -v wget >/dev/null 2>&1; then
        wget -qO- -T 4 "$url" >/dev/null 2>&1
        return $?
    fi
    return 1
}

wait_health_check() {
    tp="$1"
    gp="$2"
    elapsed=0
    tm_ok=0
    gf_ok=0
    while [ "$elapsed" -lt "$HEALTH_TIMEOUT" ]; do
        [ "$tm_ok" -eq 1 ] || { probe_url "http://${LAN_IP}:${tp}/health_check" && tm_ok=1 || true; }
        [ "$gf_ok" -eq 1 ] || { probe_url "http://${LAN_IP}:${gp}/api/health" && gf_ok=1 || true; }
        if [ "$tm_ok" -eq 1 ] && [ "$gf_ok" -eq 1 ]; then
            return 0
        fi
        sleep 3
        elapsed=$((elapsed + 3))
    done
    return 1
}

rollback_ports() {
    if [ -n "$COMPOSE_FILE" ] && [ -f "${SNAP_DIR}/docker-compose.yml" ]; then
        cp "${SNAP_DIR}/docker-compose.yml" "$COMPOSE_FILE"
    fi
    if [ "$ENV_EXISTED" -eq 1 ] && [ -f "${SNAP_DIR}/compose.env" ] && [ -n "$COMPOSE_DIR" ]; then
        cp "${SNAP_DIR}/compose.env" "${COMPOSE_DIR}/.env"
        chmod 600 "${COMPOSE_DIR}/.env"
    elif [ "$ENV_EXISTED" -eq 0 ] && [ -n "$COMPOSE_DIR" ]; then
        rm -f "${COMPOSE_DIR}/.env"
    fi
    if [ -f "${SNAP_DIR}/grafana.env" ]; then
        cp "${SNAP_DIR}/grafana.env" "$GRAFANA_ENV"
        chmod 600 "$GRAFANA_ENV"
    fi
    update_uci_ports "$CUR_TM_PORT" "$CUR_GF_PORT"
    if [ -n "$COMPOSE_DIR" ]; then
        run_compose_up "$COMPOSE_DIR" || true
    fi
}

do_get() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '{"ok":true,"checked_at":"%s","lan_ip":"%s","teslamate_port":%s,"grafana_port":%s,"compose_dir":"%s","teslamate_url":"http://%s:%s","grafana_url":"http://%s:%s"}\n' \
        "$checked_at" \
        "$(tm_json_escape "$LAN_IP")" \
        "$CUR_TM_PORT" \
        "$CUR_GF_PORT" \
        "$(tm_json_escape "$COMPOSE_DIR")" \
        "$(tm_json_escape "$LAN_IP")" "$CUR_TM_PORT" \
        "$(tm_json_escape "$LAN_IP")" "$CUR_GF_PORT"
}

do_check_only() {
    validate_ports_and_conflicts
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '{"ok":true,"checked_at":"%s","teslamate_port":%s,"grafana_port":%s,"conflict":false,"message":"端口范围校验与占用冲突检测通过"}\n' \
        "$checked_at" "$NEW_TM_PORT" "$NEW_GF_PORT"
}

do_apply() {
    [ "$CONFIRM_PORT" = "YES" ] || emit_err "缺少确认参数 confirm_port=YES，已取消修改"
    validate_ports_and_conflicts

    if [ "$NEW_TM_PORT" = "$CUR_TM_PORT" ] && [ "$NEW_GF_PORT" = "$CUR_GF_PORT" ]; then
        printf '{"ok":true,"changed":false,"teslamate_port":%s,"grafana_port":%s,"message":"新端口与当前端口相同，无需变更"}\n' \
            "$CUR_TM_PORT" "$CUR_GF_PORT"
        exit 0
    fi

    [ -n "$COMPOSE_DIR" ] || emit_err "未配置 compose_dir（Docker Compose 目录），无法重建容器端口映射"
    [ -d "$COMPOSE_DIR" ] || emit_err "compose_dir 目录不存在: ${COMPOSE_DIR}"
    find_compose_file
    [ -n "$COMPOSE_FILE" ] || emit_err "在 ${COMPOSE_DIR} 中未找到 docker-compose.yml / compose.yml"
    command -v docker >/dev/null 2>&1 || emit_err "缺少 docker 依赖，无法重建容器"

    tm_acquire_lock "backup" || emit_err "当前有其他维护任务正在执行（互斥锁占用），请稍后再试"

    # 1. 快照原配置，确保失败可完整回滚
    umask 077
    SNAP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tm-port-snap.XXXXXX")"
    chmod 700 "$SNAP_DIR"
    if [ -f "${COMPOSE_DIR}/.env" ]; then
        ENV_EXISTED=1
        cp "${COMPOSE_DIR}/.env" "${SNAP_DIR}/compose.env"
    fi
    cp "$COMPOSE_FILE" "${SNAP_DIR}/docker-compose.yml"
    [ -f "$GRAFANA_ENV" ] && cp "$GRAFANA_ENV" "${SNAP_DIR}/grafana.env"

    # 2. 同步写入 compose 映射、.env、grafana.env、UCI
    if ! update_compose_ports; then
        rollback_ports
        emit_err "更新 compose 端口映射失败，已回滚，未重建容器"
    fi
    update_env_kv "${COMPOSE_DIR}/.env" "TESLAMATE_PORT" "$NEW_TM_PORT"
    update_env_kv "${COMPOSE_DIR}/.env" "GRAFANA_PORT" "$NEW_GF_PORT"
    update_grafana_env_port "$GRAFANA_ENV" "$NEW_GF_PORT"
    update_uci_ports "$NEW_TM_PORT" "$NEW_GF_PORT"

    # 3. 重建容器
    if ! run_compose_up "$COMPOSE_DIR"; then
        rollback_ports
        emit_err "重建容器失败，已自动回滚至原端口（TeslaMate: ${CUR_TM_PORT}, Grafana: ${CUR_GF_PORT}）"
    fi

    # 4. 改后健康验证；失败自动回滚
    if ! wait_health_check "$NEW_TM_PORT" "$NEW_GF_PORT"; then
        rollback_ports
        emit_err "新端口健康验证超时（${HEALTH_TIMEOUT}s），已自动回滚至原端口（TeslaMate: ${CUR_TM_PORT}, Grafana: ${CUR_GF_PORT}）"
    fi

    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '{"ok":true,"changed":true,"checked_at":"%s","old_teslamate_port":%s,"old_grafana_port":%s,"teslamate_port":%s,"grafana_port":%s,"teslamate_url":"http://%s:%s","grafana_url":"http://%s:%s","message":"端口修改成功并通过健康验证，入口链接已自动更新"}\n' \
        "$checked_at" "$CUR_TM_PORT" "$CUR_GF_PORT" "$NEW_TM_PORT" "$NEW_GF_PORT" \
        "$(tm_json_escape "$LAN_IP")" "$NEW_TM_PORT" \
        "$(tm_json_escape "$LAN_IP")" "$NEW_GF_PORT"
}

load_current_config

while [ $# -gt 0 ]; do
    case "$1" in
        --get) ACTION="get"; shift ;;
        --check-only) ACTION="check"; shift ;;
        --apply) ACTION="apply"; shift ;;
        --teslamate-port) [ $# -ge 2 ] || emit_err "缺少 --teslamate-port 参数"; NEW_TM_PORT="$2"; shift 2 ;;
        --grafana-port) [ $# -ge 2 ] || emit_err "缺少 --grafana-port 参数"; NEW_GF_PORT="$2"; shift 2 ;;
        --compose-dir) [ $# -ge 2 ] || emit_err "缺少 --compose-dir 参数"; COMPOSE_DIR="$2"; shift 2 ;;
        --config) [ $# -ge 2 ] || emit_err "缺少 --config 参数"; CONFIG_FILE="$2"; load_current_config; shift 2 ;;
        --grafana-env) [ $# -ge 2 ] || emit_err "缺少 --grafana-env 参数"; GRAFANA_ENV="$2"; shift 2 ;;
        --confirm-port) [ $# -ge 2 ] || emit_err "缺少 --confirm-port 参数"; CONFIRM_PORT="$2"; shift 2 ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help)
            printf '用法: port-change.sh [--get|--check-only|--apply] --teslamate-port <端口> --grafana-port <端口> [--compose-dir <目录>] [--confirm-port YES] [--json]\n'
            exit 0
            ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

case "$ACTION" in
    get) do_get ;;
    check) do_check_only ;;
    apply) do_apply ;;
    *) emit_err "不支持的操作: $ACTION" ;;
esac
