#!/bin/sh
# TeslaMate OneKey 部署向导状态机
# LuCI (rpcd) 与 common/tm-cli.sh 共用同一状态机脚本。
#
# 6 步线性状态机（支持断点续跑、每步幂等、状态落盘 600 不含明文密钥）：
#   1. preflight         环境体检（磁盘/内存/端口/Docker/Fake-IP + 镜像源模块 NTP 体检 + 镜像源模块 镜像源测活）
#   2. detect_existing   已有容器/卷检测（命中强制 readonly_takeover 只读接管，禁用覆盖与回滚删除）
#   3. version_decision  版本决策落盘（验证范围 [TM_VERIFIED_MIN, TM_VERIFIED_MAX] 内拉最新版，
#                        超范围或查询失败回退钉版 TM_PINNED_VERSION=4.5.0 并明示提示；PG 钉 17）
#   4. generate_config   生成配置（.env 600、强随机密钥不回显不进日志/状态文件、防 /www 目录）
#   5. deploy_containers 拉镜像并启动容器（可选中文仪表盘包导入）
#   6. health_check      健康检查与贴令牌指引（失败自动回滚：仅 fresh_install 且无真实数据可执行
#                        compose down，严禁 -v 删卷，并恢复旧 .env 配置）
#
# 安全边界：
#   - 任何情况下绝不执行 docker compose down -v / --volumes 或 docker volume rm
#   - readonly_takeover 态前后端双重硬拦截：禁止重写 .env、禁止重建容器、禁止回滚清理
#   - 破坏性动作（覆盖已有 .env、手动回滚、删除 .env、重置状态）均需多重显式确认

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

# ==============================================================================
# 可配版本策略常量（当前依据 common/docker-compose.yml 基线 4.5.0，未真机验证更高版本前不编造）
# ==============================================================================
TM_VERIFIED_MIN="${TM_VERIFIED_MIN:-4.5.0}"
TM_VERIFIED_MAX="${TM_VERIFIED_MAX:-4.5.0}"
TM_PINNED_VERSION="${TM_PINNED_VERSION:-4.5.0}"
TM_POSTGRES_PINNED="${TM_POSTGRES_PINNED:-17}"
TM_MOSQUITTO_PINNED="${TM_MOSQUITTO_PINNED:-2}"
TM_VERSION_CHECK_URL="${TM_VERSION_CHECK_URL:-https://api.github.com/repos/teslamate-org/teslamate/releases/latest}"

# 默认运行参数
ACTION="status"
TARGET_STEP=""
STATE_FILE="${TM_WIZARD_STATE:-/etc/teslamate-onekey/wizard-state.json}"
COMPOSE_DIR="${TM_COMPOSE_DIR:-/opt/teslamate}"
REGISTRY_CONFIG="${TM_REGISTRY_CONFIG:-}"
LAN_IP="${TM_LAN_IP:-}"
TESLAMATE_PORT="${TM_TESLAMATE_PORT:-4000}"
GRAFANA_PORT="${TM_GRAFANA_PORT:-3000}"
TZ_VAL="${TM_TZ:-Asia/Shanghai}"
LATEST_VERSION_OVERRIDE=""
SKIP_REGISTRY_CHECK=0
SKIP_NTP_CHECK=0
SKIP_FAKEIP_CHECK=0
SKIP_VERSION_FETCH=0
HEALTH_URL=""
HEALTH_RETRIES="3"
HEALTH_INTERVAL="1"
HEALTH_TIMEOUT="2"
NO_AUTO_ROLLBACK=0
CN_DASH_TARBALL=""
CN_DASH_DIR=""
OVERWRITE_ENV=0
CONFIRM_OVERWRITE=""
CONFIRM_ROLLBACK=""
CONFIRM_RESET=""
CONFIRM_ACK=""
DELETE_ENV=0
CONFIRM_DELETE_ENV=""
JSON_OUTPUT=1
LOCK_NAME="wizard"
HAS_REAL_DATA_HINT=""

emit_err() {
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    msg="$(tm_sanitize_text "$1")"
    code="${2:-wizard_error}"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"code":"%s","error":"%s","checked_at":"%s"}\n' \
            "$(tm_json_escape "$code")" "$(tm_json_escape "$msg")" "$now"
    else
        printf '[ERROR] (%s) %s\n' "$code" "$msg" >&2
    fi
    exit 1
}

usage() {
    cat <<'EOF'
Usage: wizard.sh [ACTION] [OPTIONS]

Actions:
  --status                  Read current wizard state and live takeover hint (default)
  --step <1..6|name>        Execute one step idempotently:
                              1|preflight
                              2|detect_existing
                              3|version_decision
                              4|generate_config
                              5|deploy_containers
                              6|health_check
  --resume | --run          Run from first incomplete/failed step through step 6
  --rollback                Safe rollback (fresh_install only; NEVER -v; requires multi-confirm)
  --reset                   Reset wizard-state.json only (requires multi-confirm)

Options:
  --state-file <PATH>       State file path (default: /etc/teslamate-onekey/wizard-state.json, mode 600)
  --compose-dir <DIR>       Target docker compose dir (default: /opt/teslamate)
  --registry-config <FILE>  Registry config file passed to registry-check.sh
  --lan-ip <IP>             Host LAN IP (must not be 0.0.0.0)
  --teslamate-port <PORT>   TeslaMate port (default: 4000)
  --grafana-port <PORT>     Grafana port (default: 3000)
  --tz <TZ>                 Timezone (default: Asia/Shanghai)
  --verified-min <VER>      Verified SemVer min (default: 4.5.0)
  --verified-max <VER>      Verified SemVer max (default: 4.5.0)
  --pinned-version <VER>    Pinned fallback SemVer (default: 4.5.0)
  --version-url <URL>       Override upstream release API URL
  --latest-version <VER>    Override detected upstream version (for offline/test)
  --skip-registry-check     Skip 镜像源模块 registry-check in step 1
  --skip-ntp-check          Skip 镜像源模块 NTP check in step 1
  --skip-fakeip-check       Skip fakeip-check in step 1
  --skip-version-fetch      Skip remote release fetch in step 3 (falls back to pinned)
  --health-url <URL>        Override health check URL
  --health-retries <N>      Health check retry count (default: 3)
  --health-interval <SEC>   Seconds between retries (default: 1)
  --health-timeout <SEC>    Per-request curl timeout (default: 2)
  --no-auto-rollback        Disable automatic rollback when step 6 health check fails
  --cn-dashboards-tarball <FILE>  Optional offline CN dashboards tarball in step 5
  --cn-dashboards-dir <DIR>       Optional offline CN dashboards directory in step 5
  --overwrite               Allow overwriting existing .env in fresh_install (needs multi-confirm)
  --confirm-overwrite <STR> Must be OVERWRITE when --overwrite is used
  --confirm-rollback <STR>  Must be ROLLBACK for --rollback
  --confirm-reset <STR>     Must be RESET for --reset
  --confirm-ack <STR>       Second confirmation token: must be YES for destructive ops
  --delete-env              Also delete generated .env during --rollback (needs --confirm-delete-env DELETE_ENV)
  --confirm-delete-env <S>  Must be DELETE_ENV when --delete-env is used
  --has-real-data <0|1>     Explicit hint for real data guard (default auto-detect)
  --lock-name <NAME>        Mutex lock name (default: wizard)
  --json                    JSON output (default)
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --status) ACTION="status"; shift ;;
        --step) [ $# -ge 2 ] || emit_err "缺少 --step 参数值" "invalid_arg"; ACTION="step"; TARGET_STEP="$2"; shift 2 ;;
        --resume|--run) ACTION="resume"; shift ;;
        --rollback) ACTION="rollback"; shift ;;
        --reset) ACTION="reset"; shift ;;
        --state-file) [ $# -ge 2 ] || emit_err "缺少 --state-file 参数值" "invalid_arg"; STATE_FILE="$2"; shift 2 ;;
        --compose-dir) [ $# -ge 2 ] || emit_err "缺少 --compose-dir 参数值" "invalid_arg"; COMPOSE_DIR="$2"; shift 2 ;;
        --registry-config) [ $# -ge 2 ] || emit_err "缺少 --registry-config 参数值" "invalid_arg"; REGISTRY_CONFIG="$2"; shift 2 ;;
        --lan-ip) [ $# -ge 2 ] || emit_err "缺少 --lan-ip 参数值" "invalid_arg"; LAN_IP="$2"; shift 2 ;;
        --teslamate-port) [ $# -ge 2 ] || emit_err "缺少 --teslamate-port 参数值" "invalid_arg"; TESLAMATE_PORT="$2"; shift 2 ;;
        --grafana-port) [ $# -ge 2 ] || emit_err "缺少 --grafana-port 参数值" "invalid_arg"; GRAFANA_PORT="$2"; shift 2 ;;
        --tz) [ $# -ge 2 ] || emit_err "缺少 --tz 参数值" "invalid_arg"; TZ_VAL="$2"; shift 2 ;;
        --verified-min) [ $# -ge 2 ] || emit_err "缺少 --verified-min 参数值" "invalid_arg"; TM_VERIFIED_MIN="$2"; shift 2 ;;
        --verified-max) [ $# -ge 2 ] || emit_err "缺少 --verified-max 参数值" "invalid_arg"; TM_VERIFIED_MAX="$2"; shift 2 ;;
        --pinned-version) [ $# -ge 2 ] || emit_err "缺少 --pinned-version 参数值" "invalid_arg"; TM_PINNED_VERSION="$2"; shift 2 ;;
        --version-url) [ $# -ge 2 ] || emit_err "缺少 --version-url 参数值" "invalid_arg"; TM_VERSION_CHECK_URL="$2"; shift 2 ;;
        --latest-version) [ $# -ge 2 ] || emit_err "缺少 --latest-version 参数值" "invalid_arg"; LATEST_VERSION_OVERRIDE="$2"; shift 2 ;;
        --skip-registry-check) SKIP_REGISTRY_CHECK=1; shift ;;
        --skip-ntp-check) SKIP_NTP_CHECK=1; shift ;;
        --skip-fakeip-check) SKIP_FAKEIP_CHECK=1; shift ;;
        --skip-version-fetch) SKIP_VERSION_FETCH=1; shift ;;
        --health-url) [ $# -ge 2 ] || emit_err "缺少 --health-url 参数值" "invalid_arg"; HEALTH_URL="$2"; shift 2 ;;
        --health-retries) [ $# -ge 2 ] || emit_err "缺少 --health-retries 参数值" "invalid_arg"; HEALTH_RETRIES="$2"; shift 2 ;;
        --health-interval) [ $# -ge 2 ] || emit_err "缺少 --health-interval 参数值" "invalid_arg"; HEALTH_INTERVAL="$2"; shift 2 ;;
        --health-timeout) [ $# -ge 2 ] || emit_err "缺少 --health-timeout 参数值" "invalid_arg"; HEALTH_TIMEOUT="$2"; shift 2 ;;
        --no-auto-rollback) NO_AUTO_ROLLBACK=1; shift ;;
        --cn-dashboards-tarball) [ $# -ge 2 ] || emit_err "缺少 --cn-dashboards-tarball 参数值" "invalid_arg"; CN_DASH_TARBALL="$2"; shift 2 ;;
        --cn-dashboards-dir) [ $# -ge 2 ] || emit_err "缺少 --cn-dashboards-dir 参数值" "invalid_arg"; CN_DASH_DIR="$2"; shift 2 ;;
        --overwrite) OVERWRITE_ENV=1; shift ;;
        --confirm-overwrite) [ $# -ge 2 ] || emit_err "缺少 --confirm-overwrite 参数值" "invalid_arg"; CONFIRM_OVERWRITE="$2"; shift 2 ;;
        --confirm-rollback) [ $# -ge 2 ] || emit_err "缺少 --confirm-rollback 参数值" "invalid_arg"; CONFIRM_ROLLBACK="$2"; shift 2 ;;
        --confirm-reset) [ $# -ge 2 ] || emit_err "缺少 --confirm-reset 参数值" "invalid_arg"; CONFIRM_RESET="$2"; shift 2 ;;
        --confirm-ack) [ $# -ge 2 ] || emit_err "缺少 --confirm-ack 参数值" "invalid_arg"; CONFIRM_ACK="$2"; shift 2 ;;
        --delete-env) DELETE_ENV=1; shift ;;
        --confirm-delete-env) [ $# -ge 2 ] || emit_err "缺少 --confirm-delete-env 参数值" "invalid_arg"; CONFIRM_DELETE_ENV="$2"; shift 2 ;;
        --has-real-data) [ $# -ge 2 ] || emit_err "缺少 --has-real-data 参数值" "invalid_arg"; HAS_REAL_DATA_HINT="$2"; shift 2 ;;
        --lock-name) [ $# -ge 2 ] || emit_err "缺少 --lock-name 参数值" "invalid_arg"; LOCK_NAME="$2"; shift 2 ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) emit_err "不支持的参数: $1" "invalid_arg" ;;
    esac
done

PY_BIN="$(tm_find_python || true)"
[ -n "$PY_BIN" ] || emit_err "系统缺少 python3/python，无法运行向导状态机" "missing_python"

# 安全校验：禁止在 Web 目录下存放状态文件或 compose 目录
tm_assert_not_web_dir "$COMPOSE_DIR" || emit_err "安全拦截：compose 目录禁止位于 Web 目录 ($COMPOSE_DIR)" "web_dir_blocked"
STATE_DIR="$(dirname -- "$STATE_FILE")"
tm_assert_not_web_dir "$STATE_DIR" || emit_err "安全拦截：状态文件目录禁止位于 Web 目录 ($STATE_DIR)" "web_dir_blocked"

# 路径穿越防护
case "$COMPOSE_DIR" in
    *".."*) emit_err "安全拦截：compose 目录包含非法路径片段 ($COMPOSE_DIR)" "path_traversal" ;;
esac
case "$STATE_FILE" in
    *".."*) emit_err "安全拦截：状态文件路径包含非法路径片段 ($STATE_FILE)" "path_traversal" ;;
esac

# 端口校验
validate_port() {
    p="$1"
    tm_validate_positive_int "$p" || return 1
    [ "$p" -ge 1024 ] && [ "$p" -le 65535 ]
}

validate_port "$TESLAMATE_PORT" || emit_err "无效的 TeslaMate 端口（需 1024-65535）: $TESLAMATE_PORT" "invalid_port"
validate_port "$GRAFANA_PORT" || emit_err "无效的 Grafana 端口（需 1024-65535）: $GRAFANA_PORT" "invalid_port"
[ "$TESLAMATE_PORT" != "$GRAFANA_PORT" ] || emit_err "TeslaMate 端口与 Grafana 端口不能相同 ($TESLAMATE_PORT)" "port_conflict"
tm_validate_positive_int "$HEALTH_RETRIES" || emit_err "无效的 --health-retries: $HEALTH_RETRIES" "invalid_arg"
tm_validate_positive_int "$HEALTH_TIMEOUT" || emit_err "无效的 --health-timeout: $HEALTH_TIMEOUT" "invalid_arg"

# ==============================================================================
# 基础辅助函数
# ==============================================================================
detect_docker_compose_cmd() {
    if command -v docker >/dev/null 2>&1; then
        if docker compose version >/dev/null 2>&1; then
            printf 'docker compose'
            return 0
        fi
    fi
    if command -v docker-compose >/dev/null 2>&1; then
        printf 'docker-compose'
        return 0
    fi
    return 1
}

run_compose() {
    cdir="$1"
    shift
    cf="${cdir}/docker-compose.yml"
    ef="${cdir}/.env"
    cmd_type="$(detect_docker_compose_cmd || true)"
    [ -n "$cmd_type" ] || return 127
    if [ "$cmd_type" = "docker compose" ]; then
        if [ -f "$ef" ]; then
            docker compose -f "$cf" --env-file "$ef" "$@"
        else
            docker compose -f "$cf" "$@"
        fi
    else
        if [ -f "$ef" ]; then
            docker-compose -f "$cf" --env-file "$ef" "$@"
        else
            docker-compose -f "$cf" "$@"
        fi
    fi
}

gen_random_hex() {
    bytes="$1"
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex "$bytes"
    elif [ -r /dev/urandom ]; then
        od -An -tx1 -N "$bytes" /dev/urandom | tr -d ' \n\r'
    else
        "$PY_BIN" -c "import secrets, sys; sys.stdout.write(secrets.token_hex(int(sys.argv[1])))" "$bytes"
    fi
}

detect_lan_ip() {
    if [ -n "$LAN_IP" ]; then
        printf '%s' "$LAN_IP"
        return 0
    fi
    if command -v ip >/dev/null 2>&1; then
        ip_found="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
        if [ -n "$ip_found" ] && [ "$ip_found" != "0.0.0.0" ]; then
            printf '%s' "$ip_found"
            return 0
        fi
    fi
    printf '127.0.0.1'
}

validate_lan_ip() {
    ip="$1"
    case "$ip" in
        ""|"0.0.0.0"|"::"|"[::]"|*[[:space:]]*) return 1 ;;
    esac
    return 0
}

check_port_in_use() {
    port="$1"
    if command -v ss >/dev/null 2>&1; then
        if ss -lnt 2>/dev/null | awk '{print $4}' | grep -E "[:.]${port}$" >/dev/null 2>&1; then
            printf 'in_use'
            return 0
        fi
        printf 'free'
        return 0
    fi
    if command -v netstat >/dev/null 2>&1; then
        if netstat -lnt 2>/dev/null | awk '{print $4}' | grep -E "[:.]${port}$" >/dev/null 2>&1; then
            printf 'in_use'
            return 0
        fi
        printf 'free'
        return 0
    fi
    printf 'unknown'
}

# 实时检测已有 TeslaMate 容器 / 卷 / 既有 .env，输出 JSON
probe_existing_json() {
    c_raw=""
    v_raw=""
    docker_avail=0
    if command -v docker >/dev/null 2>&1; then
        docker_avail=1
        c_raw="$(docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}' 2>/dev/null || true)"
        v_raw="$(docker volume ls --format '{{.Name}}' 2>/dev/null || true)"
    fi
    env_exists=0
    [ -f "${COMPOSE_DIR}/.env" ] && env_exists=1
    compose_exists=0
    [ -f "${COMPOSE_DIR}/docker-compose.yml" ] && compose_exists=1

    TM_C_RAW="$c_raw" \
    TM_V_RAW="$v_raw" \
    TM_DOCKER_AVAIL="$docker_avail" \
    TM_ENV_EXISTS="$env_exists" \
    TM_COMPOSE_EXISTS="$compose_exists" \
    TM_STATE_FILE="$STATE_FILE" \
    TM_HAS_REAL_DATA_HINT="$HAS_REAL_DATA_HINT" \
    "$PY_BIN" - <<'PYEOF'
import json, os, re

c_raw = os.environ.get("TM_C_RAW", "")
v_raw = os.environ.get("TM_V_RAW", "")
docker_avail = os.environ.get("TM_DOCKER_AVAIL", "0") == "1"
env_exists = os.environ.get("TM_ENV_EXISTS", "0") == "1"
compose_exists = os.environ.get("TM_COMPOSE_EXISTS", "0") == "1"
state_file = os.environ.get("TM_STATE_FILE", "")
real_data_hint = os.environ.get("TM_HAS_REAL_DATA_HINT", "")

# 读取既有状态，判断是否由本向导全新部署创建
wizard_created_env = False
wizard_prev_mode = ""
wizard_created_stack = False
if state_file and os.path.isfile(state_file):
    try:
        with open(state_file, "r", encoding="utf-8") as f:
            st = json.load(f)
        wizard_prev_mode = st.get("mode", "")
        wizard_created_env = bool(st.get("config", {}).get("created_by_wizard", False))
        wizard_created_stack = bool(st.get("deploy", {}).get("started_by_wizard", False))
    except Exception:
        pass

known_c_names = {"teslamate", "teslamate-database", "teslamate-grafana", "teslamate-mosquitto"}
known_v_names = {"teslamate-db", "teslamate-grafana-data", "mosquitto-conf", "mosquitto-data"}

containers = []
running_containers = []
for line in c_raw.splitlines():
    line = line.strip("\r\n")
    if not line:
        continue
    parts = line.split("\t")
    name = parts[0].strip() if len(parts) > 0 else ""
    img = parts[1].strip() if len(parts) > 1 else ""
    status = parts[2].strip() if len(parts) > 2 else ""
    lname = name.lower()
    limg = img.lower()
    if (name in known_c_names) or ("teslamate" in lname) or ("teslamate/teslamate" in limg) or ("teslamate/grafana" in limg):
        item = {"name": name, "image": img, "status": status}
        containers.append(item)
        if status.lower().startswith("up"):
            running_containers.append(name)

volumes = []
for line in v_raw.splitlines():
    v = line.strip()
    if not v:
        continue
    lv = v.lower()
    if (v in known_v_names) or ("teslamate" in lv):
        volumes.append(v)

# 若已有容器/卷不是本向导 fresh_install 刚启动的，或者已有非向导生成的 .env+容器，则强制只读接管
preexisting_env = env_exists and (not wizard_created_env)
has_containers = len(containers) > 0
has_volumes = len(volumes) > 0

if wizard_prev_mode == "readonly_takeover":
    existing_detected = True
elif wizard_prev_mode == "fresh_install" and wizard_created_stack:
    # 本向导 fresh_install 启动的容器在 step 6/rollback 检测时仍保留 fresh_install，除非发现外部真实数据
    existing_detected = False
else:
    existing_detected = has_containers or has_volumes or (preexisting_env and compose_exists)

mode = "readonly_takeover" if existing_detected else "fresh_install"
if real_data_hint == "1":
    has_real_data = True
elif real_data_hint == "0":
    has_real_data = False
else:
    has_real_data = (mode == "readonly_takeover") or (has_volumes and not wizard_created_stack)

reasons = []
if has_containers and mode == "readonly_takeover":
    reasons.append("检测到已有 TeslaMate 相关容器: " + ", ".join(c["name"] for c in containers))
if has_volumes and mode == "readonly_takeover":
    reasons.append("检测到已有数据卷: " + ", ".join(volumes))
if preexisting_env and compose_exists and mode == "readonly_takeover":
    reasons.append("检测到目录中已存在 .env 与 docker-compose.yml")

print(json.dumps({
    "docker_available": docker_avail,
    "existing_detected": existing_detected,
    "mode": mode,
    "has_real_data": has_real_data,
    "containers": containers,
    "running_containers": running_containers,
    "volumes": volumes,
    "env_exists": env_exists,
    "compose_exists": compose_exists,
    "allow_overwrite": False,
    "allow_rollback_cleanup": (mode == "fresh_install" and not has_real_data),
    "reasons": reasons
}, ensure_ascii=False))
PYEOF
}

# 原子写入 wizard-state.json（chmod 600，绝不写入任何明文密钥）
state_mutate() {
    payload_json="$1"
    mkdir -p "$STATE_DIR" 2>/dev/null || emit_err "无法创建状态目录: $STATE_DIR" "io_error"
    chmod 700 "$STATE_DIR" 2>/dev/null || true

    TM_STATE_FILE="$STATE_FILE" \
    TM_COMPOSE_DIR="$COMPOSE_DIR" \
    TM_PAYLOAD="$payload_json" \
    "$PY_BIN" - <<'PYEOF'
import json, os, stat, tempfile, datetime

state_file = os.environ["TM_STATE_FILE"]
compose_dir = os.environ["TM_COMPOSE_DIR"]
payload = json.loads(os.environ["TM_PAYLOAD"])
now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")

STEP_ORDER = [
    ("1", "preflight"),
    ("2", "detect_existing"),
    ("3", "version_decision"),
    ("4", "generate_config"),
    ("5", "deploy_containers"),
    ("6", "health_check"),
]

def default_state():
    return {
        "schema_version": 1,
        "created_at": now,
        "updated_at": now,
        "compose_dir": compose_dir,
        "mode": "unknown",
        "completed": False,
        "has_real_data": False,
        "allow_rollback_cleanup": False,
        "current_step": 1,
        "next_step": 1,
        "steps": {
            "preflight": {"index": 1, "status": "pending", "updated_at": "", "message": ""},
            "detect_existing": {"index": 2, "status": "pending", "updated_at": "", "message": ""},
            "version_decision": {"index": 3, "status": "pending", "updated_at": "", "message": ""},
            "generate_config": {"index": 4, "status": "pending", "updated_at": "", "message": ""},
            "deploy_containers": {"index": 5, "status": "pending", "updated_at": "", "message": ""},
            "health_check": {"index": 6, "status": "pending", "updated_at": "", "message": ""},
        },
        "preflight": {},
        "existing": {},
        "version_decision": {},
        "config": {},
        "deploy": {},
        "health": {},
        "rollback": {},
    }

state = default_state()
if os.path.isfile(state_file):
    try:
        with open(state_file, "r", encoding="utf-8") as f:
            loaded = json.load(f)
        if isinstance(loaded, dict):
            state.update(loaded)
            if "steps" not in state or not isinstance(state["steps"], dict):
                state["steps"] = default_state()["steps"]
    except Exception:
        pass

# 过滤任何潜在敏感键，防止明文密钥落盘
FORBIDDEN_KEYS = {
    "encryption_key", "database_pass", "postgres_password",
    "gf_security_admin_password", "password", "secret", "token", "api_key"
}

def strip_secrets(obj):
    if isinstance(obj, dict):
        return {k: strip_secrets(v) for k, v in obj.items() if k.lower() not in FORBIDDEN_KEYS}
    if isinstance(obj, list):
        return [strip_secrets(x) for x in obj]
    return obj

payload = strip_secrets(payload)

for k in ("mode", "compose_dir", "has_real_data", "allow_rollback_cleanup", "completed"):
    if k in payload:
        state[k] = payload[k]

for sec in ("preflight", "existing", "version_decision", "config", "deploy", "health", "rollback"):
    if sec in payload and isinstance(payload[sec], dict):
        cur = state.get(sec, {})
        if not isinstance(cur, dict):
            cur = {}
        cur.update(payload[sec])
        state[sec] = cur

if "step_update" in payload and isinstance(payload["step_update"], dict):
    su = payload["step_update"]
    sname = su.get("name", "")
    if sname in state["steps"]:
        state["steps"][sname]["status"] = su.get("status", "done")
        state["steps"][sname]["updated_at"] = now
        state["steps"][sname]["message"] = su.get("message", "")

# 若为 readonly_takeover，强制把第 4/5 步标记为 blocked（若非 done）
if state.get("mode") == "readonly_takeover":
    state["allow_rollback_cleanup"] = False
    for locked_step in ("generate_config", "deploy_containers"):
        if state["steps"][locked_step]["status"] in ("pending", "failed"):
            state["steps"][locked_step]["status"] = "blocked"
            state["steps"][locked_step]["message"] = "只读接管模式已硬锁定，禁止覆盖配置或重建容器"

# 计算 next_step 与 completed
next_step = None
for idx_s, sname in STEP_ORDER:
    st_val = state["steps"][sname]["status"]
    if state.get("mode") == "readonly_takeover" and sname in ("generate_config", "deploy_containers"):
        continue
    if st_val not in ("done", "skipped"):
        next_step = int(idx_s)
        break

if next_step is None:
    state["next_step"] = 6
    state["current_step"] = 6
    state["completed"] = True
else:
    state["next_step"] = next_step
    state["current_step"] = next_step
    state["completed"] = False

state["updated_at"] = now

d = os.path.dirname(os.path.abspath(state_file))
fd, tmp_path = tempfile.mkstemp(prefix=".wizard-state.", dir=d)
try:
    os.chmod(tmp_path, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp_path, state_file)
    os.chmod(state_file, 0o600)
finally:
    if os.path.exists(tmp_path):
        try:
            os.remove(tmp_path)
        except Exception:
            pass
PYEOF
    chmod 600 "$STATE_FILE" 2>/dev/null || true
}

read_state_field() {
    expr="$1"
    [ -f "$STATE_FILE" ] || return 0
    "$PY_BIN" -c "
import json, sys
try:
    d = json.load(open(sys.argv[1], 'r', encoding='utf-8'))
    val = eval(sys.argv[2], {'__builtins__': {}}, {'d': d})
    if val is None:
        sys.stdout.write('')
    elif isinstance(val, bool):
        sys.stdout.write('true' if val else 'false')
    else:
        sys.stdout.write(str(val))
except Exception:
    sys.stdout.write('')
" "$STATE_FILE" "$expr"
}

# ==============================================================================
# Step 1: 环境体检（磁盘/内存/端口/Docker/Fake-IP + 镜像源模块 NTP + 镜像源模块 镜像源测活）
# ==============================================================================
do_step_1_preflight() {
    disk_avail_mb="null"
    if command -v df >/dev/null 2>&1; then
        check_path="$COMPOSE_DIR"
        [ -d "$check_path" ] || check_path="$(dirname -- "$COMPOSE_DIR")"
        [ -d "$check_path" ] || check_path="/"
        kb="$(df -k "$check_path" 2>/dev/null | awk 'NR==2 {print $4}' || true)"
        if tm_validate_positive_int "$kb"; then
            disk_avail_mb="$((kb / 1024))"
        fi
    fi

    mem_total_mb="null"
    mem_avail_mb="null"
    if [ -r /proc/meminfo ]; then
        mt="$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null || true)"
        ma="$(awk '/^MemAvailable:/ {print $2; exit}' /proc/meminfo 2>/dev/null || true)"
        tm_validate_positive_int "$mt" && mem_total_mb="$((mt / 1024))"
        tm_validate_positive_int "$ma" && mem_avail_mb="$((ma / 1024))"
    fi

    docker_ok=0
    compose_cmd=""
    if command -v docker >/dev/null 2>&1; then
        if docker info >/dev/null 2>&1 || docker --version >/dev/null 2>&1; then
            docker_ok=1
        fi
    fi
    compose_cmd="$(detect_docker_compose_cmd || true)"

    tm_port_status="$(check_port_in_use "$TESLAMATE_PORT")"
    gf_port_status="$(check_port_in_use "$GRAFANA_PORT")"

    # 镜像源模块 NTP 体检
    ntp_json='{"ok":true,"status":"skipped","offset_sec":null,"offset_known":false,"message":"已跳过 NTP 体检"}'
    if [ "$SKIP_NTP_CHECK" -eq 0 ] && [ -f "${SCRIPT_DIR}/registry-check.sh" ]; then
        ntp_out="$(sh "${SCRIPT_DIR}/registry-check.sh" --check-ntp --json 2>/dev/null || true)"
        [ -n "$ntp_out" ] && ntp_json="$ntp_out"
    fi

    # 镜像源模块 镜像源测活
    reg_json='{"ok":true,"best_registry":"","best_url":"","summary":{"total":0,"reachable":0},"results":[]}'
    if [ "$SKIP_REGISTRY_CHECK" -eq 0 ] && [ -f "${SCRIPT_DIR}/registry-check.sh" ]; then
        if [ -n "$REGISTRY_CONFIG" ]; then
            reg_out="$(sh "${SCRIPT_DIR}/registry-check.sh" --check --config "$REGISTRY_CONFIG" --json 2>/dev/null || true)"
        else
            reg_out="$(sh "${SCRIPT_DIR}/registry-check.sh" --check --json 2>/dev/null || true)"
        fi
        [ -n "$reg_out" ] && reg_json="$reg_out"
    fi

    # Fake-IP 体检（可选）
    fakeip_json='{"ok":true,"status":"skipped"}'
    if [ "$SKIP_FAKEIP_CHECK" -eq 0 ] && [ -f "${SCRIPT_DIR}/fakeip-check.sh" ]; then
        fk_out="$(sh "${SCRIPT_DIR}/fakeip-check.sh" --json 2>/dev/null || true)"
        [ -n "$fk_out" ] && fakeip_json="$fk_out"
    fi

    payload="$(
        TM_DISK_MB="$disk_avail_mb" \
        TM_MEM_TOTAL="$mem_total_mb" \
        TM_MEM_AVAIL="$mem_avail_mb" \
        TM_DOCKER_OK="$docker_ok" \
        TM_COMPOSE_CMD="$compose_cmd" \
        TM_TM_PORT="$TESLAMATE_PORT" \
        TM_GF_PORT="$GRAFANA_PORT" \
        TM_TM_PORT_ST="$tm_port_status" \
        TM_GF_PORT_ST="$gf_port_status" \
        TM_NTP_JSON="$ntp_json" \
        TM_REG_JSON="$reg_json" \
        TM_FAKEIP_JSON="$fakeip_json" \
        "$PY_BIN" - <<'PYEOF'
import json, os

def safe_json(raw, fallback):
    try:
        return json.loads(raw)
    except Exception:
        return fallback

def to_int_or_none(v):
    try:
        return int(v)
    except Exception:
        return None

ntp = safe_json(os.environ.get("TM_NTP_JSON", ""), {"ok": False, "status": "unknown", "offset_sec": None, "offset_known": False})
reg = safe_json(os.environ.get("TM_REG_JSON", ""), {"ok": False, "best_registry": "", "best_url": "", "summary": {}, "results": []})
fakeip = safe_json(os.environ.get("TM_FAKEIP_JSON", ""), {"ok": False, "status": "unknown"})

docker_ok = os.environ.get("TM_DOCKER_OK") == "1"
compose_cmd = os.environ.get("TM_COMPOSE_CMD", "")
disk_mb = to_int_or_none(os.environ.get("TM_DISK_MB", ""))
mem_total = to_int_or_none(os.environ.get("TM_MEM_TOTAL", ""))
mem_avail = to_int_or_none(os.environ.get("TM_MEM_AVAIL", ""))

warnings = []
blockers = []
if not docker_ok:
    blockers.append("未检测到可用 Docker 引擎")
if not compose_cmd:
    blockers.append("未检测到 docker compose 或 docker-compose")
if disk_mb is not None and disk_mb < 1024:
    warnings.append(f"可用磁盘空间偏低 ({disk_mb} MB < 1024 MB)")
if ntp.get("status") in ("warn", "critical"):
    warnings.append(ntp.get("message") or "系统时钟偏差过大，可能影响 Tesla OAuth 令牌刷新")
elif ntp.get("status") == "unknown":
    warnings.append("未能检测 NTP 同步状态（未知不算 0）")

reg_summary = reg.get("summary") or {}
if reg_summary.get("total", 0) > 0 and reg_summary.get("reachable", 0) == 0:
    if reg_summary.get("rate_limited", 0) > 0:
        warnings.append("镜像源触发 429 限流，建议登录 Docker Hub 或切换镜像源")
    else:
        warnings.append("未检测到可用镜像源，拉取镜像可能失败")

step_ok = len(blockers) == 0
preflight = {
    "ok": step_ok,
    "disk_avail_mb": disk_mb,
    "mem_total_mb": mem_total,
    "mem_avail_mb": mem_avail,
    "docker_ok": docker_ok,
    "compose_cmd": compose_cmd,
    "ports": {
        "teslamate_port": int(os.environ["TM_TM_PORT"]),
        "teslamate_status": os.environ["TM_TM_PORT_ST"],
        "grafana_port": int(os.environ["TM_GF_PORT"]),
        "grafana_status": os.environ["TM_GF_PORT_ST"],
    },
    "ntp": ntp,
    "registry": {
        "best_registry": reg.get("best_registry", ""),
        "best_url": reg.get("best_url", ""),
        "summary": reg_summary,
        "results": reg.get("results", []),
    },
    "fakeip": fakeip,
    "warnings": warnings,
    "blockers": blockers,
}

out = {
    "preflight": preflight,
    "step_update": {
        "name": "preflight",
        "status": "done" if step_ok else "failed",
        "message": "环境体检通过" if step_ok else ("; ".join(blockers)),
    }
}
print(json.dumps(out, ensure_ascii=False))
PYEOF
    )"

    state_mutate "$payload"
    st="$(read_state_field "d['steps']['preflight']['status']")"
    [ "$st" = "done" ]
}

# ==============================================================================
# Step 2: 已有容器/卷检测（命中强制 readonly_takeover）
# ==============================================================================
do_step_2_detect_existing() {
    ex_json="$(probe_existing_json)"
    payload="$(
        TM_EX_JSON="$ex_json" \
        "$PY_BIN" - <<'PYEOF'
import json, os

ex = json.loads(os.environ["TM_EX_JSON"])
mode = ex["mode"]
msg = "未检测到已有容器或数据卷，允许全新部署 (fresh_install)"
if mode == "readonly_takeover":
    msg = "检测到已有 TeslaMate 容器/数据卷，已强制进入只读接管模式 (readonly_takeover)，禁用覆盖配置与回滚删除"

out = {
    "mode": mode,
    "has_real_data": bool(ex.get("has_real_data", False)),
    "allow_rollback_cleanup": bool(ex.get("allow_rollback_cleanup", False)),
    "existing": ex,
    "step_update": {
        "name": "detect_existing",
        "status": "done",
        "message": msg,
    }
}
print(json.dumps(out, ensure_ascii=False))
PYEOF
    )"
    state_mutate "$payload"
    return 0
}

# ==============================================================================
# Step 3: 版本决策落盘（[TM_VERIFIED_MIN, TM_VERIFIED_MAX] 内拉最新，超范围拉钉版）
# ==============================================================================
do_step_3_version_decision() {
    raw_latest=""
    fetch_status="skipped"
    fetch_http=""

    if [ -n "$LATEST_VERSION_OVERRIDE" ]; then
        raw_latest="$LATEST_VERSION_OVERRIDE"
        fetch_status="override"
    elif [ "$SKIP_VERSION_FETCH" -eq 0 ] && command -v curl >/dev/null 2>&1; then
        tmp_resp="/tmp/tm-wizard-ver.$$.json"
        fetch_http="$(curl -sS --connect-timeout 2 -m 3 -o "$tmp_resp" -w '%{http_code}' "$TM_VERSION_CHECK_URL" 2>/dev/null || printf '000')"
        if [ "$fetch_http" = "200" ] && [ -f "$tmp_resp" ]; then
            raw_latest="$("$PY_BIN" -c "
import json, sys
try:
    d = json.load(open(sys.argv[1], 'r', encoding='utf-8'))
    tag = str(d.get('tag_name') or d.get('version') or d.get('latest') or '').strip()
    sys.stdout.write(tag)
except Exception:
    sys.stdout.write('')
" "$tmp_resp" 2>/dev/null || true)"
            fetch_status="fetched"
        else
            fetch_status="fetch_failed"
        fi
        rm -f "$tmp_resp" 2>/dev/null || true
    else
        fetch_status="fetch_unavailable"
    fi

    payload="$(
        TM_RAW_LATEST="$raw_latest" \
        TM_FETCH_STATUS="$fetch_status" \
        TM_FETCH_HTTP="$fetch_http" \
        TM_VMIN="$TM_VERIFIED_MIN" \
        TM_VMAX="$TM_VERIFIED_MAX" \
        TM_VPIN="$TM_PINNED_VERSION" \
        TM_PGPIN="$TM_POSTGRES_PINNED" \
        TM_MQPIN="$TM_MOSQUITTO_PINNED" \
        "$PY_BIN" - <<'PYEOF'
import json, os, re

raw_latest = os.environ.get("TM_RAW_LATEST", "").strip()
fetch_status = os.environ.get("TM_FETCH_STATUS", "")
fetch_http = os.environ.get("TM_FETCH_HTTP", "")
vmin = os.environ.get("TM_VMIN", "4.5.0").strip().lstrip("vV")
vmax = os.environ.get("TM_VMAX", "4.5.0").strip().lstrip("vV")
vpin = os.environ.get("TM_VPIN", "4.5.0").strip().lstrip("vV")
pgpin = os.environ.get("TM_PGPIN", "17").strip()
mqpin = os.environ.get("TM_MQPIN", "2").strip()

SEMVER_RE = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)$")

def parse_semver(s):
    m = SEMVER_RE.match((s or "").strip())
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)))

t_min = parse_semver(vmin) or (4, 5, 0)
t_max = parse_semver(vmax) or (4, 5, 0)
t_lat = parse_semver(raw_latest)
clean_latest = f"{t_lat[0]}.{t_lat[1]}.{t_lat[2]}" if t_lat else ""

if t_lat is not None and t_min <= t_lat <= t_max:
    target_version = clean_latest
    policy = "latest_in_range"
    in_range = True
    notice = f"上游最新版本 {clean_latest} 在已验证范围 [{vmin}, {vmax}] 内，将拉取 {target_version}（Postgres 钉死主版本 {pgpin}）"
else:
    target_version = vpin
    policy = "pinned_fallback"
    in_range = False
    if t_lat is not None:
        notice = f"上游最新版本 {clean_latest} 超出当前已验证范围 [{vmin}, {vmax}]，已自动回退至钉版 {vpin} 并锁定版本标签（绝不拉取裸 latest）"
    else:
        notice = f"未能获取有效上游版本号（状态: {fetch_status}），已自动回退至钉版 {vpin}（绝不拉取裸 latest）"

vd = {
    "target_version": target_version,
    "upstream_latest": clean_latest or None,
    "fetch_status": fetch_status,
    "fetch_http_code": fetch_http,
    "version_policy": policy,
    "in_verified_range": in_range,
    "verified_min": vmin,
    "verified_max": vmax,
    "pinned_version": vpin,
    "postgres_version": pgpin,
    "mosquitto_version": mqpin,
    "version_notice": notice,
}

out = {
    "version_decision": vd,
    "step_update": {
        "name": "version_decision",
        "status": "done",
        "message": notice,
    }
}
print(json.dumps(out, ensure_ascii=False))
PYEOF
    )"
    state_mutate "$payload"
    return 0
}

# ==============================================================================
# Step 4: 生成配置（.env 600、强随机密钥不回显不进日志）
# ==============================================================================
do_step_4_generate_config() {
    # 后端二次强检：绝不允许绕过 Step 2 在 readonly_takeover 态写 .env
    live_ex="$(probe_existing_json)"
    live_mode="$(printf '%s' "$live_ex" | "$PY_BIN" -c "import json,sys; print(json.load(sys.stdin)['mode'])")"
    cur_mode="$(read_state_field "d.get('mode','')")"
    if [ "$live_mode" = "readonly_takeover" ] || [ "$cur_mode" = "readonly_takeover" ]; then
        state_mutate '{"mode":"readonly_takeover","allow_rollback_cleanup":false,"step_update":{"name":"generate_config","status":"blocked","message":"只读接管模式禁止覆盖或生成 .env"}}'
        emit_err "安全拦截：当前为只读接管模式 (readonly_takeover)，严禁重写 .env 或生成新密钥" "readonly_takeover_blocked"
    fi

    resolved_ip="$(detect_lan_ip)"
    validate_lan_ip "$resolved_ip" || emit_err "无效的局域网 LAN_IP（禁止 0.0.0.0 或空值）: $resolved_ip" "invalid_lan_ip"

    target_ver="$(read_state_field "d.get('version_decision',{}).get('target_version','')")"
    [ -n "$target_ver" ] || target_ver="$TM_PINNED_VERSION"

    mkdir -p "$COMPOSE_DIR" 2>/dev/null || emit_err "无法创建部署目录: $COMPOSE_DIR" "io_error"
    target_env="${COMPOSE_DIR}/.env"
    target_compose="${COMPOSE_DIR}/docker-compose.yml"
    env_backup=""
    reused=0

    if [ -f "$target_env" ]; then
        created_by_wiz="$(read_state_field "d.get('config',{}).get('created_by_wizard',False)")"
        if [ "$OVERWRITE_ENV" -eq 0 ]; then
            if [ "$created_by_wiz" = "true" ]; then
                # 幂等复用：已由本向导生成过，不再重复覆盖
                reused=1
            else
                emit_err "目标 .env 已存在，拒绝无确认覆盖（如需在全新部署下覆盖请传入 --overwrite --confirm-overwrite OVERWRITE --confirm-ack YES）" "env_exists"
            fi
        else
            # 破坏性操作多重确认
            if [ "$CONFIRM_OVERWRITE" != "OVERWRITE" ] || [ "$CONFIRM_ACK" != "YES" ]; then
                emit_err "覆盖已有 .env 必须通过多重确认（--confirm-overwrite OVERWRITE --confirm-ack YES）" "confirm_required"
            fi
            ts="$(date '+%Y%m%d%H%M%S')"
            env_backup="${COMPOSE_DIR}/.env.bak.${ts}"
            umask 077
            cp "$target_env" "$env_backup"
            chmod 600 "$env_backup"
        fi
    fi

    if [ "$reused" -eq 0 ]; then
        env_tpl="${SCRIPT_DIR}/.env.example"
        [ -f "$env_tpl" ] || emit_err "缺少 .env.example 模板: $env_tpl" "missing_template"

        enc_key="$(gen_random_hex 32)"
        db_pass="$(gen_random_hex 24)"
        gf_pass="$(gen_random_hex 16)"

        umask 077
        tmp_env="${COMPOSE_DIR}/.env.tmp.$$"
        # 使用环境变量传给 python 安全渲染，避免密钥出现在命令行参数(ps)或日志中
        TM_ENV_TPL="$env_tpl" \
        TM_ENV_OUT="$tmp_env" \
        TM_SET_LAN_IP="$resolved_ip" \
        TM_SET_TM_PORT="$TESLAMATE_PORT" \
        TM_SET_GF_PORT="$GRAFANA_PORT" \
        TM_SET_TZ="$TZ_VAL" \
        TM_SET_VER="$target_ver" \
        TM_SET_PG_VER="$TM_POSTGRES_PINNED" \
        TM_SET_MQ_VER="$TM_MOSQUITTO_PINNED" \
        TM_SET_ENC="$enc_key" \
        TM_SET_DBPASS="$db_pass" \
        TM_SET_GFPASS="$gf_pass" \
        "$PY_BIN" - <<'PYEOF'
import os

tpl_path = os.environ["TM_ENV_TPL"]
out_path = os.environ["TM_ENV_OUT"]
repl = {
    "LAN_IP": os.environ["TM_SET_LAN_IP"],
    "VIRTUAL_HOST": os.environ["TM_SET_LAN_IP"],
    "TESLAMATE_PORT": os.environ["TM_SET_TM_PORT"],
    "GRAFANA_PORT": os.environ["TM_SET_GF_PORT"],
    "TZ": os.environ["TM_SET_TZ"],
    "TESLAMATE_VERSION": os.environ["TM_SET_VER"],
    "GRAFANA_IMAGE_TAG": os.environ["TM_SET_VER"],
    "POSTGRES_VERSION": os.environ["TM_SET_PG_VER"],
    "MOSQUITTO_VERSION": os.environ["TM_SET_MQ_VER"],
    "ENCRYPTION_KEY": os.environ["TM_SET_ENC"],
    "DATABASE_PASS": os.environ["TM_SET_DBPASS"],
    "GF_SECURITY_ADMIN_PASSWORD": os.environ["TM_SET_GFPASS"],
}

lines = []
seen = set()
with open(tpl_path, "r", encoding="utf-8") as f:
    for line in f:
        stripped = line.strip()
        if stripped and not stripped.startswith("#") and "=" in line:
            k = line.split("=", 1)[0].strip()
            if k in repl:
                lines.append(f"{k}={repl[k]}\n")
                seen.add(k)
                continue
        lines.append(line)

for k, v in repl.items():
    if k not in seen:
        lines.append(f"{k}={v}\n")

fd = os.open(out_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.writelines(lines)
os.chmod(out_path, 0o600)
PYEOF
        # 立即清空 shell 中的密钥变量
        enc_key=""
        db_pass=""
        gf_pass=""
        unset enc_key db_pass gf_pass || true

        mv "$tmp_env" "$target_env"
        chmod 600 "$target_env"
    fi

    compose_tpl="${SCRIPT_DIR}/docker-compose.yml"
    if [ ! -f "$target_compose" ] && [ -f "$compose_tpl" ]; then
        cp "$compose_tpl" "$target_compose"
        chmod 644 "$target_compose"
    fi

    payload="$(
        TM_ENV_PATH="$target_env" \
        TM_COMPOSE_PATH="$target_compose" \
        TM_ENV_BAK="$env_backup" \
        TM_REUSED="$reused" \
        TM_LAN_IP_VAL="$resolved_ip" \
        TM_TM_PORT_VAL="$TESLAMATE_PORT" \
        TM_GF_PORT_VAL="$GRAFANA_PORT" \
        TM_VER_VAL="$target_ver" \
        "$PY_BIN" - <<'PYEOF'
import json, os

reused = os.environ["TM_REUSED"] == "1"
cfg = {
    "env_path": os.environ["TM_ENV_PATH"],
    "compose_path": os.environ["TM_COMPOSE_PATH"],
    "env_perm_expected": "600",
    "secrets_generated": True,
    "secrets_redacted": True,
    "created_by_wizard": True,
    "reused": reused,
    "lan_ip": os.environ["TM_LAN_IP_VAL"],
    "teslamate_port": int(os.environ["TM_TM_PORT_VAL"]),
    "grafana_port": int(os.environ["TM_GF_PORT_VAL"]),
    "target_version": os.environ["TM_VER_VAL"],
}
if os.environ.get("TM_ENV_BAK"):
    cfg["env_backup_path"] = os.environ["TM_ENV_BAK"]

msg = "已复用本向导生成的 .env (600)" if reused else "已生成 .env (600) 与高强度随机密钥（密钥不回显、不写入状态或日志）"
print(json.dumps({
    "config": cfg,
    "step_update": {
        "name": "generate_config",
        "status": "done",
        "message": msg,
    }
}, ensure_ascii=False))
PYEOF
    )"
    state_mutate "$payload"
    return 0
}

# ==============================================================================
# Step 5: 拉镜像并启动容器（+ 可选中文仪表盘包导入）
# ==============================================================================
do_step_5_deploy_containers() {
    live_ex="$(probe_existing_json)"
    live_mode="$(printf '%s' "$live_ex" | "$PY_BIN" -c "import json,sys; print(json.load(sys.stdin)['mode'])")"
    cur_mode="$(read_state_field "d.get('mode','')")"
    if [ "$live_mode" = "readonly_takeover" ] || [ "$cur_mode" = "readonly_takeover" ]; then
        state_mutate '{"mode":"readonly_takeover","allow_rollback_cleanup":false,"step_update":{"name":"deploy_containers","status":"blocked","message":"只读接管模式禁止拉镜像或重建容器"}}'
        emit_err "安全拦截：当前为只读接管模式 (readonly_takeover)，严禁重建容器或触碰旧卷" "readonly_takeover_blocked"
    fi

    [ -f "${COMPOSE_DIR}/.env" ] || emit_err "缺少 .env 配置，请先执行 Step 4" "missing_env"
    [ -f "${COMPOSE_DIR}/docker-compose.yml" ] || emit_err "缺少 docker-compose.yml，请先执行 Step 4" "missing_compose"
    tm_check_secret_perm "${COMPOSE_DIR}/.env" || emit_err "安全拦截：.env 权限必须为 600" "bad_env_perm"

    # 拉取镜像
    pull_out="$(run_compose "$COMPOSE_DIR" pull 2>&1)" && pull_rc=0 || pull_rc=$?
    pull_out_clean="$(printf '%s' "$pull_out" | tm_sanitize_stream)"
    if [ "$pull_rc" -ne 0 ]; then
        fail_payload="$(TM_PULL_MSG="$pull_out_clean" "$PY_BIN" -c '
import json, os
m = os.environ.get("TM_PULL_MSG","")[:300]
print(json.dumps({"deploy":{"pull_ok":False,"up_ok":False,"last_error":m},"step_update":{"name":"deploy_containers","status":"failed","message":"镜像拉取失败，可检查镜像源后断点重试"}} , ensure_ascii=False))
')"
        state_mutate "$fail_payload"
        return 1
    fi

    # 启动容器（幂等 up -d）
    up_out="$(run_compose "$COMPOSE_DIR" up -d 2>&1)" && up_rc=0 || up_rc=$?
    up_out_clean="$(printf '%s' "$up_out" | tm_sanitize_stream)"
    if [ "$up_rc" -ne 0 ]; then
        fail_payload="$(TM_UP_MSG="$up_out_clean" "$PY_BIN" -c '
import json, os
m = os.environ.get("TM_UP_MSG","")[:300]
print(json.dumps({"deploy":{"pull_ok":True,"up_ok":False,"last_error":m},"step_update":{"name":"deploy_containers","status":"failed","message":"容器启动失败，可排查后断点重试"}} , ensure_ascii=False))
')"
        state_mutate "$fail_payload"
        return 1
    fi

    # 可选：离线中文仪表盘包导入（走 镜像源模块 cn-dashboards.sh）
    cn_status="skipped"
    if [ -n "$CN_DASH_TARBALL" ] && [ -f "${SCRIPT_DIR}/cn-dashboards.sh" ]; then
        if sh "${SCRIPT_DIR}/cn-dashboards.sh" --import --source-tarball "$CN_DASH_TARBALL" --json >/dev/null 2>&1; then
            cn_status="imported"
        else
            cn_status="failed"
        fi
    elif [ -n "$CN_DASH_DIR" ] && [ -f "${SCRIPT_DIR}/cn-dashboards.sh" ]; then
        if sh "${SCRIPT_DIR}/cn-dashboards.sh" --import --source-dir "$CN_DASH_DIR" --json >/dev/null 2>&1; then
            cn_status="imported"
        else
            cn_status="failed"
        fi
    fi

    payload="$(
        TM_CN_ST="$cn_status" \
        "$PY_BIN" - <<'PYEOF'
import json, os
print(json.dumps({
    "deploy": {
        "pull_ok": True,
        "up_ok": True,
        "started_by_wizard": True,
        "cn_dashboards_status": os.environ["TM_CN_ST"],
        "last_error": "",
    },
    "step_update": {
        "name": "deploy_containers",
        "status": "done",
        "message": "镜像拉取并启动容器成功",
    }
}, ensure_ascii=False))
PYEOF
    )"
    state_mutate "$payload"
    return 0
}

# ==============================================================================
# 安全回滚核心（仅 fresh_install 且无真实数据；绝不 -v 删卷；恢复旧配置）
# ==============================================================================
perform_safe_rollback() {
    reason="$1"
    allow_del_env="$2"

    live_ex="$(probe_existing_json)"
    live_mode="$(printf '%s' "$live_ex" | "$PY_BIN" -c "import json,sys; print(json.load(sys.stdin)['mode'])")"
    live_real="$(printf '%s' "$live_ex" | "$PY_BIN" -c "import json,sys; print('true' if json.load(sys.stdin)['has_real_data'] else 'false')")"
    cur_mode="$(read_state_field "d.get('mode','')")"

    if [ "$live_mode" = "readonly_takeover" ] || [ "$cur_mode" = "readonly_takeover" ]; then
        state_mutate '{"rollback":{"triggered":false,"blocked":true,"reason":"readonly_takeover_blocked","actions":[]}}'
        return 2
    fi
    if [ "$live_real" = "true" ]; then
        state_mutate '{"rollback":{"triggered":false,"blocked":true,"reason":"real_data_detected_blocked","actions":[]}}'
        return 3
    fi

    down_ok=0
    down_err=""
    if [ -f "${COMPOSE_DIR}/docker-compose.yml" ]; then
        # 安全硬规：严禁带 -v 或 --volumes！
        down_out="$(run_compose "$COMPOSE_DIR" down 2>&1)" && down_ok=1 || { down_ok=0; down_err="$(printf '%s' "$down_out" | tm_sanitize_stream)"; }
    else
        down_ok=1
    fi

    env_action="kept"
    env_bak="$(read_state_field "d.get('config',{}).get('env_backup_path','')")"
    if [ -n "$env_bak" ] && [ -f "$env_bak" ]; then
        umask 077
        cp "$env_bak" "${COMPOSE_DIR}/.env"
        chmod 600 "${COMPOSE_DIR}/.env"
        env_action="restored_backup"
    elif [ -f "${COMPOSE_DIR}/.env" ]; then
        if [ "$allow_del_env" -eq 1 ]; then
            rm -f "${COMPOSE_DIR}/.env"
            env_action="deleted_by_explicit_confirm"
        else
            ts="$(date '+%Y%m%d%H%M%S')"
            umask 077
            cp "${COMPOSE_DIR}/.env" "${COMPOSE_DIR}/.env.rollback.${ts}"
            chmod 600 "${COMPOSE_DIR}/.env.rollback.${ts}"
            env_action="preserved_with_backup"
        fi
    fi

    payload="$(
        TM_RB_REASON="$reason" \
        TM_DOWN_OK="$down_ok" \
        TM_DOWN_ERR="$down_err" \
        TM_ENV_ACT="$env_action" \
        "$PY_BIN" - <<'PYEOF'
import json, os
actions = ["docker_compose_down_no_volumes"]
if os.environ["TM_ENV_ACT"]:
    actions.append("env:" + os.environ["TM_ENV_ACT"])
print(json.dumps({
    "deploy": {"started_by_wizard": False},
    "rollback": {
        "triggered": True,
        "blocked": False,
        "reason": os.environ["TM_RB_REASON"],
        "compose_down_ok": os.environ["TM_DOWN_OK"] == "1",
        "volumes_deleted": False,
        "env_action": os.environ["TM_ENV_ACT"],
        "error": os.environ["TM_DOWN_ERR"][:300],
        "actions": actions,
    }
}, ensure_ascii=False))
PYEOF
    )"
    state_mutate "$payload"
    return 0
}

# ==============================================================================
# Step 6: 健康检查 & 失败自动回滚 & 贴令牌指引
# ==============================================================================
do_step_6_health_check() {
    cfg_ip="$(read_state_field "d.get('config',{}).get('lan_ip','')")"
    cfg_port="$(read_state_field "d.get('config',{}).get('teslamate_port','')")"
    [ -n "$cfg_ip" ] || cfg_ip="$(detect_lan_ip)"
    [ -n "$cfg_port" ] || cfg_port="$TESLAMATE_PORT"

    url="$HEALTH_URL"
    [ -n "$url" ] || url="http://${cfg_ip}:${cfg_port}/health_check"

    health_ok=0
    http_code="000"
    attempts=0
    i=1
    while [ "$i" -le "$HEALTH_RETRIES" ]; do
        attempts="$i"
        if command -v curl >/dev/null 2>&1; then
            http_code="$(curl -sS --connect-timeout "$HEALTH_TIMEOUT" -m "$HEALTH_TIMEOUT" -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || printf '000')"
        else
            http_code="000"
        fi
        if [ "$http_code" = "200" ]; then
            health_ok=1
            break
        fi
        if [ "$i" -lt "$HEALTH_RETRIES" ] && [ "$HEALTH_INTERVAL" -gt 0 ]; then
            sleep "$HEALTH_INTERVAL" 2>/dev/null || true
        fi
        i=$((i + 1))
    done

    if [ "$health_ok" -eq 1 ]; then
        payload="$(
            TM_H_URL="$url" \
            TM_H_CODE="$http_code" \
            TM_H_ATT="$attempts" \
            TM_IP="$cfg_ip" \
            TM_PORT="$cfg_port" \
            "$PY_BIN" - <<'PYEOF'
import json, os
ip = os.environ["TM_IP"]
port = os.environ["TM_PORT"]
print(json.dumps({
    "health": {
        "ok": True,
        "url": os.environ["TM_H_URL"],
        "http_code": os.environ["TM_H_CODE"],
        "attempts": int(os.environ["TM_H_ATT"]),
        "token_guide": {
            "teslamate_url": f"http://{ip}:{port}",
            "steps": [
                "使用 Tesla Auth 工具获取 Access Token 与 Refresh Token",
                f"在浏览器打开 http://{ip}:{port} 粘贴令牌完成登录",
                "请务必离线备份 .env 中的 ENCRYPTION_KEY"
            ]
        }
    },
    "step_update": {
        "name": "health_check",
        "status": "done",
        "message": "健康检查通过（HTTP 200），可按指引粘贴 Tesla 令牌",
    }
}, ensure_ascii=False))
PYEOF
        )"
        state_mutate "$payload"
        return 0
    fi

    # 健康检查失败：按回滚边界决定是否自动回滚
    rb_status="skipped_by_flag"
    if [ "$NO_AUTO_ROLLBACK" -eq 0 ]; then
        if perform_safe_rollback "health_check_failed" 0; then
            rb_status="auto_rolled_back"
        else
            rb_rc=$?
            if [ "$rb_rc" -eq 2 ]; then
                rb_status="blocked_readonly_takeover"
            elif [ "$rb_rc" -eq 3 ]; then
                rb_status="blocked_real_data"
            else
                rb_status="rollback_failed"
            fi
        fi
    fi

    payload="$(
        TM_H_URL="$url" \
        TM_H_CODE="$http_code" \
        TM_H_ATT="$attempts" \
        TM_RB_ST="$rb_status" \
        "$PY_BIN" - <<'PYEOF'
import json, os
rb = os.environ["TM_RB_ST"]
msg = f"健康检查失败（HTTP {os.environ['TM_H_CODE']}）"
if rb == "auto_rolled_back":
    msg += "，已自动安全回滚（compose down 无 -v，已保留/恢复配置）"
elif rb == "blocked_readonly_takeover":
    msg += "；只读接管模式下已拦截自动回滚，未触碰既有容器与卷"
elif rb == "blocked_real_data":
    msg += "；检测到真实数据，已拦截自动回滚"
print(json.dumps({
    "health": {
        "ok": False,
        "url": os.environ["TM_H_URL"],
        "http_code": os.environ["TM_H_CODE"],
        "attempts": int(os.environ["TM_H_ATT"]),
        "auto_rollback_status": rb,
    },
    "step_update": {
        "name": "health_check",
        "status": "failed",
        "message": msg,
    }
}, ensure_ascii=False))
PYEOF
    )"
    state_mutate "$payload"
    return 1
}

# ==============================================================================
# 输出当前状态 JSON
# ==============================================================================
emit_state_json() {
    ok_flag="$1"
    action_label="$2"
    live_ex="$(probe_existing_json)"
    TM_OK="$ok_flag" \
    TM_ACTION="$action_label" \
    TM_STATE_FILE="$STATE_FILE" \
    TM_LIVE_EX="$live_ex" \
    TM_VMIN="$TM_VERIFIED_MIN" \
    TM_VMAX="$TM_VERIFIED_MAX" \
    TM_VPIN="$TM_PINNED_VERSION" \
    "$PY_BIN" - <<'PYEOF'
import json, os

ok_flag = os.environ["TM_OK"] == "1"
action_label = os.environ["TM_ACTION"]
state_file = os.environ["TM_STATE_FILE"]
live_ex = json.loads(os.environ["TM_LIVE_EX"])

state = None
if os.path.isfile(state_file):
    try:
        with open(state_file, "r", encoding="utf-8") as f:
            state = json.load(f)
    except Exception:
        state = None

mode = (state or {}).get("mode", "unknown")
if mode == "unknown":
    mode = live_ex.get("mode", "fresh_install")

wizard_needed = (not live_ex.get("existing_detected", False)) and (not bool((state or {}).get("completed", False)))
can_rollback = (mode == "fresh_install") and (not live_ex.get("has_real_data", False))

resp = {
    "ok": ok_flag,
    "action": action_label,
    "state_file": state_file,
    "mode": mode,
    "wizard_needed": wizard_needed,
    "can_rollback": can_rollback,
    "verified_range": {
        "min": os.environ["TM_VMIN"],
        "max": os.environ["TM_VMAX"],
        "pinned": os.environ["TM_VPIN"],
    },
    "live_detection": live_ex,
    "state": state,
}
print(json.dumps(resp, ensure_ascii=False))
PYEOF
}

normalize_step_name() {
    case "$1" in
        1|preflight) printf 'preflight' ;;
        2|detect_existing) printf 'detect_existing' ;;
        3|version_decision) printf 'version_decision' ;;
        4|generate_config) printf 'generate_config' ;;
        5|deploy_containers) printf 'deploy_containers' ;;
        6|health_check) printf 'health_check' ;;
        *) printf '' ;;
    esac
}

run_single_step() {
    sname="$1"
    case "$sname" in
        preflight) do_step_1_preflight ;;
        detect_existing) do_step_2_detect_existing ;;
        version_decision) do_step_3_version_decision ;;
        generate_config) do_step_4_generate_config ;;
        deploy_containers) do_step_5_deploy_containers ;;
        health_check) do_step_6_health_check ;;
        *) emit_err "未知步骤: $sname" "invalid_step" ;;
    esac
}

# ==============================================================================
# 主分发（写操作加互斥锁）
# ==============================================================================
if [ "$ACTION" = "status" ]; then
    emit_state_json 1 "status"
    exit 0
fi

# 互斥锁保护所有状态变更操作
if ! tm_acquire_lock "$LOCK_NAME"; then
    emit_err "向导正在执行其他操作，请稍后重试（互斥锁占用）" "locked"
fi
trap 'tm_release_lock' EXIT INT TERM

case "$ACTION" in
    step)
        sname="$(normalize_step_name "$TARGET_STEP")"
        [ -n "$sname" ] || emit_err "不支持的步骤名: $TARGET_STEP" "invalid_step"
        if run_single_step "$sname"; then
            emit_state_json 1 "step:${sname}"
            exit 0
        else
            emit_state_json 0 "step:${sname}"
            exit 1
        fi
        ;;
    resume)
        # 断点续跑：按顺序跳过已 done 的步骤；readonly_takeover 跳过被硬锁定的 4/5 步
        for sname in preflight detect_existing version_decision generate_config deploy_containers health_check; do
            cur_st="$(read_state_field "d.get('steps',{}).get('${sname}',{}).get('status','pending')")"
            cur_mode="$(read_state_field "d.get('mode','')")"
            if [ "$cur_st" = "done" ] || [ "$cur_st" = "skipped" ]; then
                continue
            fi
            if [ "$cur_mode" = "readonly_takeover" ] && { [ "$sname" = "generate_config" ] || [ "$sname" = "deploy_containers" ]; }; then
                continue
            fi
            if ! run_single_step "$sname"; then
                emit_state_json 0 "resume_stopped_at:${sname}"
                exit 1
            fi
        done
        emit_state_json 1 "resume_complete"
        exit 0
        ;;
    rollback)
        # 破坏性操作多重确认
        if [ "$CONFIRM_ROLLBACK" != "ROLLBACK" ] || [ "$CONFIRM_ACK" != "YES" ]; then
            emit_err "回滚操作必须通过多重确认（--confirm-rollback ROLLBACK --confirm-ack YES）" "confirm_required"
        fi
        allow_del=0
        if [ "$DELETE_ENV" -eq 1 ]; then
            if [ "$CONFIRM_DELETE_ENV" != "DELETE_ENV" ]; then
                emit_err "删除 .env 必须显式确认（--confirm-delete-env DELETE_ENV）" "confirm_required"
            fi
            allow_del=1
        fi
        if perform_safe_rollback "manual_rollback" "$allow_del"; then
            emit_state_json 1 "rollback"
            exit 0
        else
            rb_rc=$?
            if [ "$rb_rc" -eq 2 ]; then
                emit_err "安全拦截：只读接管模式 (readonly_takeover) 严禁执行回滚清理" "readonly_takeover_blocked"
            elif [ "$rb_rc" -eq 3 ]; then
                emit_err "安全拦截：检测到真实数据卷，严禁执行回滚清理" "real_data_blocked"
            else
                emit_err "回滚执行失败" "rollback_failed"
            fi
        fi
        ;;
    reset)
        if [ "$CONFIRM_RESET" != "RESET" ] || [ "$CONFIRM_ACK" != "YES" ]; then
            emit_err "重置向导状态必须通过多重确认（--confirm-reset RESET --confirm-ack YES）" "confirm_required"
        fi
        rm -f "$STATE_FILE" 2>/dev/null || true
        emit_state_json 1 "reset"
        exit 0
        ;;
    *)
        emit_err "不支持的操作: $ACTION" "invalid_action"
        ;;
esac
