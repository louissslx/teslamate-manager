#!/bin/sh
# TeslaMate 统一告警聚合与 Webhook 防刷屏引擎
#
# 功能：
# 1. 统一接入六大告警源：
#    - token_invalid       令牌失效/缺失/即将过期（复用 token-status.sh）
#    - backup_failed       备份失败或 pg_restore -l 验真失败（消费 备份模块 backup-status.json）
#    - disk_low            备份目录/宿主机可用磁盘空间低于阈值
#    - container_down      核心容器（teslamate/database/grafana/mosquitto）异常退出
#    - cn_dashboards_update 仪表盘包有新版本（消费 cn-dashboards-state.json 多包状态，逐包判断）
#    - perm_600_violation  敏感配置 .env/webhook/rclone 权限非 600（消费 安全模块 verify-install.sh --perm-audit-json）
# 2. 可选 Webhook 通用 POST，兼容五种格式（按 type 组包）：
#    - generic  通用 JSON（可选 X-TeslaMate-Signature HMAC-SHA256 签名）
#    - wecom    企业微信群机器人（msgtype=markdown）
#    - dingtalk 钉钉自定义机器人（msgtype=markdown，可选 SEC... HMAC-SHA256 自动加签）
#    - telegram Telegram Bot API sendMessage（chat_id + text）
#    - bark     Bark POST JSON（title/body/group/level）
# 3. 防刷屏状态机：
#    - 活跃告警集合计算稳定 SHA256 状态指纹
#    - 同指纹 6 小时（默认 21600s，可配置）冷却去重，不重复刷屏
#    - 状态变化（新增/变更告警）立即通知
#    - 告警全部解除后发送一条「已恢复」通知并重置状态
# 4. 安全边界：
#    - 配置存 600 权限 /etc/teslamate-onekey/alert.json（状态存 600 权限 alert-state.json）
#    - webhook_url 与 secret 仅走 stdin JSON 写入，绝不回显、不进命令行参数与日志
#    - 发送短超时（默认 5s）、克制重试（最多 1 次）、失败绝不阻塞主流程

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

CONFIG_DIR="${ONEKEY_CONFIG_DIR:-/etc/teslamate-onekey}"
ONEKEY_ENV="${ONEKEY_CONFIG:-${CONFIG_DIR}/onekey.env}"
ALERT_CONFIG="${ALERT_CONFIG_FILE:-${CONFIG_DIR}/alert.json}"
ALERT_STATE="${ALERT_STATE_FILE:-${CONFIG_DIR}/alert-state.json}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
BACKUP_STATUS_FILE="${BACKUP_STATUS_FILE:-${CONFIG_DIR}/backup-status.json}"
CN_DASH_STATE="${CN_DASHBOARDS_STATE:-${CONFIG_DIR}/cn-dashboards-state.json}"
COMPOSE_DIR="${COMPOSE_DIR:-}"

ACTION="status"
DO_NOTIFY=0
WITH_ONLINE=0
DRY_RUN_PAYLOAD=0
SNAPSHOT_FILE=""
NOW_EPOCH=""
TIMEOUT_SEC="5"
TRIGGER_SOURCE="manual"

emit_err() {
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    clean="$(tm_sanitize_text "$1")"
    printf '{"ok":false,"error":"%s","checked_at":"%s"}\n' "$(tm_json_escape "$clean")" "$now"
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --status) ACTION="status"; shift ;;
        --evaluate) ACTION="evaluate"; shift ;;
        --config-get) ACTION="config_get"; shift ;;
        --config-set) ACTION="config_set"; shift ;;
        --test) ACTION="test"; shift ;;
        --notify) DO_NOTIFY=1; shift ;;
        --with-online-check) WITH_ONLINE=1; shift ;;
        --dry-run-payload) DRY_RUN_PAYLOAD=1; shift ;;
        --config) [ $# -ge 2 ] || emit_err "缺少 --config"; ONEKEY_ENV="$2"; shift 2 ;;
        --alert-config) [ $# -ge 2 ] || emit_err "缺少 --alert-config"; ALERT_CONFIG="$2"; shift 2 ;;
        --alert-state) [ $# -ge 2 ] || emit_err "缺少 --alert-state"; ALERT_STATE="$2"; shift 2 ;;
        --backup-dir) [ $# -ge 2 ] || emit_err "缺少 --backup-dir"; BACKUP_DIR="$2"; shift 2 ;;
        --backup-status) [ $# -ge 2 ] || emit_err "缺少 --backup-status"; BACKUP_STATUS_FILE="$2"; shift 2 ;;
        --cn-state) [ $# -ge 2 ] || emit_err "缺少 --cn-state"; CN_DASH_STATE="$2"; shift 2 ;;
        --compose-dir) [ $# -ge 2 ] || emit_err "缺少 --compose-dir"; COMPOSE_DIR="$2"; shift 2 ;;
        --snapshot-file) [ $# -ge 2 ] || emit_err "缺少 --snapshot-file"; SNAPSHOT_FILE="$2"; shift 2 ;;
        --now) [ $# -ge 2 ] || emit_err "缺少 --now"; NOW_EPOCH="$2"; shift 2 ;;
        --timeout) [ $# -ge 2 ] || emit_err "缺少 --timeout"; TIMEOUT_SEC="$2"; shift 2 ;;
        --trigger) [ $# -ge 2 ] || emit_err "缺少 --trigger"; TRIGGER_SOURCE="$2"; shift 2 ;;
        --json) shift ;;
        -h|--help)
            cat <<'EOF'
用法: alert-engine.sh [--status|--evaluate|--config-get|--config-set|--test] [选项]
  --status              聚合六大告警源并返回顶部红点与告警列表（默认，只读不发推送）
  --evaluate            聚合告警源并按指纹/冷却/恢复状态机评估（配合 --notify 触发推送）
  --notify              在 --evaluate 模式下启用实际 Webhook 发送
  --config-get          获取告警与 Webhook 配置摘要（绝不回显 URL/secret）
  --config-set          从 stdin 读取 JSON 保存配置到 600 权限 alert.json
  --test                发送一条测试告警（可配合 --dry-run-payload 仅返回组包结果）
  --snapshot-file <f>   注入离线采集快照 JSON（用于离线验证与单测）
  --now <epoch>         注入假时钟 Unix 秒（用于冷却/恢复状态机单测）
EOF
            exit 0
            ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

PY="$(tm_find_python || true)"
[ -n "$PY" ] || emit_err "依赖缺失：宿主机未安装 python3，无法运行告警引擎"

tm_assert_not_web_dir "$ALERT_CONFIG" || emit_err "安全拦截：告警配置文件禁止位于 Web 目录"
tm_assert_not_web_dir "$ALERT_STATE" || emit_err "安全拦截：告警状态文件禁止位于 Web 目录"

# 若配置/状态文件在标准目录外，仍校验不在 Web 目录
if [ -n "$SNAPSHOT_FILE" ]; then
    tm_assert_not_web_dir "$SNAPSHOT_FILE" || emit_err "安全拦截：快照文件禁止位于 Web 目录"
fi

# 限制超时范围（1..10 秒）
if ! tm_validate_positive_int "$TIMEOUT_SEC" || [ "$TIMEOUT_SEC" -lt 1 ] || [ "$TIMEOUT_SEC" -gt 10 ]; then
    TIMEOUT_SEC="5"
fi

# 安全读取 stdin 到 600 临时文件（避免 heredoc 占用 fd 0，同时不进命令行参数与环境变量）
umask 077
STDIN_TMP=""
cleanup_tmp() {
    [ -n "$STDIN_TMP" ] && rm -f "$STDIN_TMP" 2>/dev/null || true
}
trap cleanup_tmp EXIT INT TERM

if [ "$ACTION" = "config_set" ] || { [ "$ACTION" = "test" ] && [ "$DRY_RUN_PAYLOAD" -eq 1 ]; }; then
    if [ ! -t 0 ]; then
        STDIN_TMP="$(mktemp /tmp/tm-alert-in.XXXXXX)"
        chmod 600 "$STDIN_TMP" 2>/dev/null || true
        cat > "$STDIN_TMP" || true
    fi
fi

# 查找 verify-install.sh
VERIFY_SCRIPT=""
if [ -f "${SCRIPT_DIR}/../istoreos/verify-install.sh" ]; then
    VERIFY_SCRIPT="${SCRIPT_DIR}/../istoreos/verify-install.sh"
elif [ -f "/usr/share/teslamate-onekey/istoreos/verify-install.sh" ]; then
    VERIFY_SCRIPT="/usr/share/teslamate-onekey/istoreos/verify-install.sh"
fi

umask 077

export TM_ALERT_ACTION="$ACTION"
export TM_ALERT_DO_NOTIFY="$DO_NOTIFY"
export TM_ALERT_WITH_ONLINE="$WITH_ONLINE"
export TM_ALERT_DRY_RUN="$DRY_RUN_PAYLOAD"
export TM_ALERT_SCRIPT_DIR="$SCRIPT_DIR"
export TM_ALERT_VERIFY_SCRIPT="$VERIFY_SCRIPT"
export TM_ALERT_ONEKEY_ENV="$ONEKEY_ENV"
export TM_ALERT_CONFIG="$ALERT_CONFIG"
export TM_ALERT_STATE="$ALERT_STATE"
export TM_ALERT_BACKUP_DIR="$BACKUP_DIR"
export TM_ALERT_BACKUP_STATUS="$BACKUP_STATUS_FILE"
export TM_ALERT_CN_STATE="$CN_DASH_STATE"
export TM_ALERT_COMPOSE_DIR="$COMPOSE_DIR"
export TM_ALERT_SNAPSHOT_FILE="$SNAPSHOT_FILE"
export TM_ALERT_NOW_EPOCH="$NOW_EPOCH"
export TM_ALERT_TIMEOUT="$TIMEOUT_SEC"
export TM_ALERT_TRIGGER="$TRIGGER_SOURCE"
export TM_ALERT_STDIN_FILE="$STDIN_TMP"

"$PY" - <<'PYEOF'
import base64
import datetime
import hashlib
import hmac
import json
import os
import re
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ACTION = os.environ.get("TM_ALERT_ACTION", "status")
DO_NOTIFY = os.environ.get("TM_ALERT_DO_NOTIFY", "0") == "1"
WITH_ONLINE = os.environ.get("TM_ALERT_WITH_ONLINE", "0") == "1"
DRY_RUN = os.environ.get("TM_ALERT_DRY_RUN", "0") == "1"
SCRIPT_DIR = os.environ.get("TM_ALERT_SCRIPT_DIR", "")
VERIFY_SCRIPT = os.environ.get("TM_ALERT_VERIFY_SCRIPT", "")
ONEKEY_ENV = os.environ.get("TM_ALERT_ONEKEY_ENV", "/etc/teslamate-onekey/onekey.env")
ALERT_CONFIG = os.environ.get("TM_ALERT_CONFIG", "/etc/teslamate-onekey/alert.json")
ALERT_STATE = os.environ.get("TM_ALERT_STATE", "/etc/teslamate-onekey/alert-state.json")
BACKUP_DIR = os.environ.get("TM_ALERT_BACKUP_DIR", "/var/backups/teslamate-onekey")
BACKUP_STATUS = os.environ.get("TM_ALERT_BACKUP_STATUS", "/etc/teslamate-onekey/backup-status.json")
CN_STATE = os.environ.get("TM_ALERT_CN_STATE", "/etc/teslamate-onekey/cn-dashboards-state.json")
COMPOSE_DIR = os.environ.get("TM_ALERT_COMPOSE_DIR", "")
SNAPSHOT_FILE = os.environ.get("TM_ALERT_SNAPSHOT_FILE", "")
NOW_EPOCH_RAW = os.environ.get("TM_ALERT_NOW_EPOCH", "").strip()
TIMEOUT_SEC = max(1, min(10, int(os.environ.get("TM_ALERT_TIMEOUT", "5") or "5")))
TRIGGER_SOURCE = os.environ.get("TM_ALERT_TRIGGER", "manual")
STDIN_FILE = os.environ.get("TM_ALERT_STDIN_FILE", "")


def read_stdin_payload():
    if STDIN_FILE and os.path.isfile(STDIN_FILE):
        try:
            with open(STDIN_FILE, "r", encoding="utf-8", errors="replace") as f:
                return f.read().strip()
        finally:
            try:
                os.unlink(STDIN_FILE)
            except Exception:
                pass
    return ""

VALID_TYPES = ("generic", "wecom", "dingtalk", "telegram", "bark")
DEFAULT_COOLDOWN = 21600  # 6 hours
DEFAULT_DISK_WARN_MB = 2048

if NOW_EPOCH_RAW.isdigit():
    NOW_EPOCH = int(NOW_EPOCH_RAW)
else:
    NOW_EPOCH = int(time.time())

NOW_STR = datetime.datetime.fromtimestamp(NOW_EPOCH).strftime("%Y-%m-%d %H:%M:%S")


def sanitize_text(text):
    """与 lib.sh 对齐的敏感串脱敏，确保任何异常与摘要不泄露 webhook URL/token/secret。"""
    if text is None:
        return ""
    s = str(text)
    patterns = [
        (r"(api\.telegram\.org/bot)[0-9]{6,15}:[A-Za-z0-9_-]{20,}", r"\1[REDACTED_TG_BOT_TOKEN]"),
        (r"(^|[^A-Za-z0-9_])([0-9]{8,12}:[A-Za-z0-9_-]{25,})", r"\1[REDACTED_TG_BOT_TOKEN]"),
        (r"(https?://api\.day\.app/)[^/\s\"'?#]+", r"\1[REDACTED_BARK_KEY]"),
        (r"([?&](?:key|access_token|secret|sign|token)=)[^&\s\"']+", r"\1[REDACTED]"),
        (r"(^|[^A-Za-z0-9_])(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9_]|$)", r"\1[REDACTED_S3_ACCESS_KEY]\3"),
        (r"(^|[^A-Za-z0-9_])SEC[0-9a-fA-F]{24,}([^A-Za-z0-9_]|$)", r"\1[REDACTED_DINGTALK_SECRET]\2"),
        (r"((?:https?|ftps?|sftp|s3|postgres(?:ql)?|redis|mqtts?|amqps?)://)[^/@\s:]+:[^/@\s]+@", r"\1[REDACTED_AUTH]@"),
        (r"(Authorization:\s*(?:Bearer|Basic)\s+)[A-Za-z0-9._+/=-]+", r"\1[REDACTED]"),
        (r"(Bearer\s+)[A-Za-z0-9._+/=-]{8,}", r"\1[REDACTED]"),
        (r"glsa_[A-Za-z0-9_-]{12,}", "[REDACTED_GRAFANA_TOKEN]"),
        (r"qts-[A-Za-z0-9._-]{16,}", "[REDACTED_TESLA_TOKEN]"),
        (r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}", "[REDACTED_JWT]"),
        (r"https?://[^\s\"']+", "[REDACTED_URL]"),
    ]
    for pat, repl in patterns:
        s = re.sub(pat, repl, s, flags=re.IGNORECASE)
    return s


def read_json_file(path, default):
    if not path or not os.path.isfile(path):
        return default
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict):
            return data
    except Exception:
        pass
    return default


def atomic_write_json_600(path, obj):
    d = os.path.dirname(path)
    if d:
        os.makedirs(d, mode=0o700, exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(obj, f, ensure_ascii=False, indent=2)
            f.write("\n")
        try:
            os.chmod(tmp, 0o600)
        except Exception:
            pass
        os.replace(tmp, path)
        try:
            os.chmod(path, 0o600)
        except Exception:
            pass
    except Exception:
        try:
            os.unlink(tmp)
        except Exception:
            pass
        raise


def load_config():
    raw = read_json_file(ALERT_CONFIG, {})
    ch_type = str(raw.get("type") or "generic").strip().lower()
    if ch_type not in VALID_TYPES:
        ch_type = "generic"
    try:
        cooldown = int(raw.get("cooldown_seconds", DEFAULT_COOLDOWN))
    except Exception:
        cooldown = DEFAULT_COOLDOWN
    cooldown = max(60, min(86400, cooldown))
    try:
        disk_warn = int(raw.get("disk_warn_mb", DEFAULT_DISK_WARN_MB))
    except Exception:
        disk_warn = DEFAULT_DISK_WARN_MB
    disk_warn = max(128, min(1048576, disk_warn))
    return {
        "enabled": bool(raw.get("enabled", False)),
        "type": ch_type,
        "webhook_url": str(raw.get("webhook_url") or "").strip(),
        "secret": str(raw.get("secret") or "").strip(),
        "telegram_chat_id": str(raw.get("telegram_chat_id") or "").strip(),
        "cooldown_seconds": cooldown,
        "disk_warn_mb": disk_warn,
        "updated_at": str(raw.get("updated_at") or ""),
    }


def load_state():
    raw = read_json_file(ALERT_STATE, {})
    return {
        "last_checked_at": str(raw.get("last_checked_at") or ""),
        "last_fingerprint": str(raw.get("last_fingerprint") or ""),
        "last_active_codes": list(raw.get("last_active_codes") or []),
        "last_sent_at": int(raw.get("last_sent_at") or 0),
        "last_sent_fingerprint": str(raw.get("last_sent_fingerprint") or ""),
        "last_send_status": str(raw.get("last_send_status") or "idle"),
        "last_send_message": str(raw.get("last_send_message") or ""),
        "last_recovered_at": int(raw.get("last_recovered_at") or 0),
    }


def public_config_view(cfg, st):
    """对外返回配置摘要：绝不回显 webhook_url 与 secret 原文。"""
    return {
        "enabled": bool(cfg["enabled"]),
        "type": cfg["type"],
        "url_configured": bool(cfg["webhook_url"]),
        "secret_configured": bool(cfg["secret"]),
        "telegram_chat_id": cfg["telegram_chat_id"],
        "cooldown_seconds": cfg["cooldown_seconds"],
        "cooldown_hours": round(cfg["cooldown_seconds"] / 3600.0, 2),
        "disk_warn_mb": cfg["disk_warn_mb"],
        "updated_at": cfg["updated_at"],
        "config_file": ALERT_CONFIG,
        "supported_types": list(VALID_TYPES),
        "last_send_status": st.get("last_send_status", "idle"),
        "last_send_message": st.get("last_send_message", ""),
        "last_sent_at": st.get("last_sent_at", 0),
        "last_recovered_at": st.get("last_recovered_at", 0),
    }


def validate_webhook_url(url):
    if not url:
        return True, ""
    if any(ch.isspace() for ch in url) or any(ord(ch) < 32 for ch in url):
        return False, "Webhook 地址包含非法空白或控制字符"
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        return False, "Webhook 地址必须为合法的 http:// 或 https:// URL"
    return True, ""


def run_cmd_json(cmd, timeout=8):
    try:
        proc = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        out = (proc.stdout or "").strip()
        if out:
            # 容错：取最后一行合法 JSON
            for line in reversed(out.splitlines()):
                line = line.strip()
                if line.startswith("{") and line.endswith("}"):
                    return json.loads(line)
            return json.loads(out)
    except Exception:
        pass
    return None


def collect_snapshot(cfg):
    if SNAPSHOT_FILE and os.path.isfile(SNAPSHOT_FILE):
        snap = read_json_file(SNAPSHOT_FILE, {})
        if isinstance(snap, dict):
            return snap

    snap = {}

    # 1. 令牌状态（token-status.sh）
    token_sh = os.path.join(SCRIPT_DIR, "token-status.sh")
    if os.path.isfile(token_sh):
        snap["token"] = run_cmd_json(["sh", token_sh, "--config", ONEKEY_ENV, "--json"], timeout=8) or {}

    # 2. 备份状态（备份模块 backup-status.json，降级 BACKUP_DIR/.backup-status.json）
    bk_file = BACKUP_STATUS
    if not os.path.isfile(bk_file):
        alt = os.path.join(BACKUP_DIR, ".backup-status.json")
        if os.path.isfile(alt):
            bk_file = alt
    snap["backup"] = read_json_file(bk_file, {})

    # 3. 宿主机磁盘剩余空间（MB）
    disk_path = BACKUP_DIR
    if not os.path.isdir(disk_path):
        parent = os.path.dirname(disk_path)
        disk_path = parent if os.path.isdir(parent) else "/"
    try:
        st_vfs = os.statvfs(disk_path)
        free_mb = int((st_vfs.f_bavail * st_vfs.f_frsize) // (1024 * 1024))
        snap["disk"] = {"path": disk_path, "free_mb": free_mb}
    except Exception:
        # Windows / 精简环境回退
        snap["disk"] = {"path": disk_path, "free_mb": None}

    # 4. 核心容器状态
    containers = []
    try:
        proc = subprocess.run(
            ["docker", "ps", "-a", "--format", "{{.Names}}\t{{.Image}}\t{{.State}}"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=5,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        if proc.returncode == 0:
            rows = [line.split("\t") for line in (proc.stdout or "").splitlines() if "\t" in line]
            patterns = [
                ("teslamate", r"teslamate/teslamate"),
                ("database", r"^postgres(:|$)"),
                ("grafana", r"grafana"),
                ("mosquitto", r"mosquitto"),
            ]
            for svc, pat in patterns:
                matched = None
                for r in rows:
                    name, image, state = r[0], r[1], r[2] if len(r) > 2 else "unknown"
                    if re.search(pat, image, re.IGNORECASE) or svc in name.lower():
                        matched = {"service": svc, "name": name, "status": state, "running": state.lower() == "running"}
                        break
                if matched:
                    containers.append(matched)
    except Exception:
        pass
    snap["containers"] = containers

    # 5. 仪表盘包状态（可选联网检查：已装的每个包都查，不只默认包）
    if WITH_ONLINE:
        cn_sh = os.path.join(SCRIPT_DIR, "cn-dashboards.sh")
        if os.path.isfile(cn_sh):
            cn_before = read_json_file(CN_STATE, {})
            repos = []
            pkgs = cn_before.get("packages") if isinstance(cn_before.get("packages"), dict) else {}
            for pk in pkgs.values():
                if isinstance(pk, dict) and pk.get("installed") is True and pk.get("repo"):
                    repos.append(str(pk["repo"]))
            if not repos and cn_before.get("installed") and cn_before.get("repo"):
                repos = [str(cn_before["repo"])]
            if not repos:
                repos = ["wjsall/teslamate-chinese-dashboards"]
            for repo in sorted(set(repos)):
                if re.match(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$", repo):
                    run_cmd_json(["sh", cn_sh, "--check-update", "--repo", repo,
                                  "--state-file", CN_STATE, "--json"], timeout=12)
    snap["cn_dashboards"] = read_json_file(CN_STATE, {})

    # 6. 敏感配置 600 权限巡检（安全模块 verify-install.sh --perm-audit-json）
    if VERIFY_SCRIPT and os.path.isfile(VERIFY_SCRIPT):
        cmd = ["sh", VERIFY_SCRIPT, "--perm-audit-json"]
        if COMPOSE_DIR:
            cmd.extend(["--compose-dir", COMPOSE_DIR])
        snap["perm_audit"] = run_cmd_json(cmd, timeout=8) or {}
    else:
        snap["perm_audit"] = {}

    return snap


def evaluate_alerts(snap, cfg):
    alerts = []

    # 1. 令牌失效 / 缺失 / 过期预警
    tok = snap.get("token") if isinstance(snap.get("token"), dict) else {}
    t_status = str(tok.get("status") or "unknown").lower()
    if t_status in ("invalid", "missing"):
        alerts.append({
            "code": "token_invalid",
            "severity": "error",
            "source": "token_status",
            "tab": "status",
            "title": "Tesla 令牌已失效或未登录" if t_status == "invalid" else "未检测到 Tesla 令牌",
            "detail": sanitize_text(tok.get("summary") or tok.get("status_label") or t_status),
            "key_detail": t_status,
        })
    elif t_status == "expiring_soon" or tok.get("expiring_soon") is True:
        alerts.append({
            "code": "token_invalid",
            "severity": "warning",
            "source": "token_status",
            "tab": "status",
            "title": "Tesla 令牌长期未刷新",
            "detail": sanitize_text(tok.get("summary") or "建议检查车辆同步状态或按需重新登录"),
            "key_detail": "expiring_soon",
        })

    # 2. 备份失败（备份模块 backup-status.json）
    bk = snap.get("backup") if isinstance(snap.get("backup"), dict) else {}
    if bk.get("status") == "failed" or bk.get("alert_active") is True:
        bk_code = str(bk.get("code") or "BACKUP_FAILED")
        bk_msg = sanitize_text(bk.get("message") or "最近一次数据库备份或 pg_restore -l 验真失败")
        alerts.append({
            "code": "backup_failed",
            "severity": "error",
            "source": "backup_status",
            "tab": "backup",
            "title": "数据库备份或验真失败",
            "detail": f"[{bk_code}] {bk_msg}",
            "key_detail": bk_code,
        })

    # 3. 磁盘可用空间低
    disk = snap.get("disk") if isinstance(snap.get("disk"), dict) else {}
    free_mb = disk.get("free_mb")
    disk_warn_mb = cfg["disk_warn_mb"]
    if isinstance(free_mb, (int, float)) and free_mb >= 0:
        free_mb_int = int(free_mb)
        if free_mb_int < disk_warn_mb:
            sev = "error" if free_mb_int < 512 else "warning"
            dpath = str(disk.get("path") or BACKUP_DIR)
            alerts.append({
                "code": "disk_low",
                "severity": sev,
                "source": "disk_space",
                "tab": "upgrade",
                "title": "宿主机磁盘可用空间偏低",
                "detail": f"路径 {dpath} 仅剩 {free_mb_int} MB（阈值 {disk_warn_mb} MB）",
                "key_detail": f"{sev}:{dpath}",
            })

    # 4. 核心容器挂掉
    containers = snap.get("containers") if isinstance(snap.get("containers"), list) else []
    down_list = []
    for c in containers:
        if not isinstance(c, dict):
            continue
        st = str(c.get("status") or "未知")
        if st == "未知":
            continue
        if c.get("running") is False or st.lower() != "running":
            down_list.append(f"{c.get('service') or c.get('name')}({st})")
    if down_list:
        down_list = sorted(set(down_list))
        alerts.append({
            "code": "container_down",
            "severity": "error",
            "source": "docker_containers",
            "tab": "status",
            "title": "TeslaMate 核心容器异常停止",
            "detail": "异常容器：" + ", ".join(down_list),
            "key_detail": ",".join(down_list),
        })

    # 5. 仪表盘包有新版（多包逐个判断；顶层镜像只是最近包，不能只看顶层漏报其它包）
    cn = snap.get("cn_dashboards") if isinstance(snap.get("cn_dashboards"), dict) else {}
    cn_packs = []
    pkgs = cn.get("packages") if isinstance(cn.get("packages"), dict) else {}
    for pk in pkgs.values():
        if isinstance(pk, dict) and pk.get("installed") is True:
            cn_packs.append(pk)
    if not cn_packs and cn.get("installed"):
        cn_packs = [cn]  # 旧单包状态兼容
    updating = []
    for pk in cn_packs:
        cur = str(pk.get("installed_version") or "")
        latest = str(pk.get("latest_version") or "")
        has = bool(pk.get("has_update"))
        if not has and latest and cur and cur != latest and not cur.startswith(("local:", "offline:")):
            has = True
        if has and latest:
            updating.append((str(pk.get("repo") or "仪表盘包"), cur, latest))
    updating.sort()
    if updating:
        detail = "；".join(
            f"{repo} 最新 {latest}（当前 {cur or '未导入'}）" for repo, cur, latest in updating)
        alerts.append({
            "code": "cn_dashboards_update",
            "severity": "info",
            "source": "cn_dashboards",
            "tab": "settings",
            "title": "仪表盘包发现新版本",
            "detail": detail + "，可在「系统设置」一键更新",
            "key_detail": ",".join(f"{repo}@{latest}" for repo, _cur, latest in updating),
        })

    # 6. 敏感配置 600 权限异常（安全模块 信号）
    pa = snap.get("perm_audit") if isinstance(snap.get("perm_audit"), dict) else {}
    pa_failed = int(pa.get("failed_count") or 0)
    if pa.get("alert_red_dot") is True or pa_failed > 0:
        bad_paths = [
            str(it.get("path"))
            for it in (pa.get("items") or [])
            if isinstance(it, dict) and it.get("ok") is False and it.get("path")
        ]
        bad_paths = sorted(set(bad_paths))
        detail = f"发现 {pa_failed or len(bad_paths)} 项敏感文件非 600 权限"
        if bad_paths:
            detail += "：" + ", ".join(bad_paths[:5])
        alerts.append({
            "code": "perm_600_violation",
            "severity": "error",
            "source": "perm_audit",
            "tab": "status",
            "title": "敏感配置文件权限非 600 异常",
            "detail": detail,
            "key_detail": ",".join(bad_paths) if bad_paths else str(pa_failed),
        })

    # 固定排序确保指纹稳定
    alerts.sort(key=lambda x: (x["code"], x["severity"], x.get("key_detail", "")))
    return alerts


def compute_fingerprint(alerts):
    if not alerts:
        return ""
    canonical = [
        {"code": a["code"], "severity": a["severity"], "key_detail": a.get("key_detail", "")}
        for a in alerts
    ]
    raw = json.dumps(canonical, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()[:16]


def build_text_lines(event_kind, alerts, recovered_codes, host_label, now_str):
    if event_kind == "test":
        title = f"[TeslaMate 告警测试] {host_label}"
        lines = [
            f"时间：{now_str}",
            "状态：Webhook 测试通知",
            "说明：如果你收到本条消息，说明告警通道配置与格式组包正常。",
        ]
        return title, lines
    if event_kind == "recovered":
        title = f"[TeslaMate 已恢复] {host_label}"
        lines = [
            f"时间：{now_str}",
            "状态：全部告警已恢复正常",
            "已恢复项：" + (", ".join(recovered_codes) if recovered_codes else "全部"),
        ]
        return title, lines
    title = f"[TeslaMate 告警 ({len(alerts)})] {host_label}"
    lines = [f"时间：{now_str}", f"当前活跃告警：{len(alerts)} 项"]
    for a in alerts:
        lines.append(f"- [{a['severity'].upper()}] {a['title']}：{a['detail']}")
    return title, lines


def build_webhook_request(cfg, event_kind, alerts, recovered_codes, fingerprint, host_label, now_str):
    """按五种通道类型组包，返回 (url, headers, payload_dict)。"""
    ch_type = cfg["type"]
    url = cfg["webhook_url"]
    secret = cfg["secret"]
    title, lines = build_text_lines(event_kind, alerts, recovered_codes, host_label, now_str)
    body_text = "\n".join(lines)
    headers = {"Content-Type": "application/json; charset=utf-8", "User-Agent": "teslamate-onekey-alert/1.0"}

    if ch_type == "wecom":
        md = f"### {title}\n" + "\n".join(lines)
        payload = {
            "msgtype": "markdown",
            "markdown": {"content": md},
        }
        return url, headers, payload

    if ch_type == "dingtalk":
        # 钉钉加签：若配置了 secret（如 SEC...），按官方文档拼接 timestamp & sign
        target_url = url
        if secret and target_url:
            ts_ms = str(NOW_EPOCH * 1000)
            string_to_sign = f"{ts_ms}\n{secret}".encode("utf-8")
            hmac_code = hmac.new(secret.encode("utf-8"), string_to_sign, digestmod=hashlib.sha256).digest()
            sign = urllib.parse.quote_plus(base64.b64encode(hmac_code).decode("utf-8"))
            sep = "&" if "?" in target_url else "?"
            target_url = f"{target_url}{sep}timestamp={ts_ms}&sign={sign}"
        md = f"### {title}\n\n" + "\n\n".join(lines)
        payload = {
            "msgtype": "markdown",
            "markdown": {"title": title, "text": md},
        }
        return target_url, headers, payload

    if ch_type == "telegram":
        payload = {
            "chat_id": cfg["telegram_chat_id"],
            "text": f"{title}\n{body_text}",
            "disable_web_page_preview": True,
        }
        return url, headers, payload

    if ch_type == "bark":
        has_err = any(a.get("severity") == "error" for a in alerts)
        payload = {
            "title": title,
            "body": body_text,
            "group": "TeslaMate",
            "level": "timeSensitive" if (event_kind == "firing" and has_err) else "active",
        }
        return url, headers, payload

    # generic: 通用 JSON
    event_map = {"firing": "teslamate.alert", "recovered": "teslamate.recovered", "test": "teslamate.test"}
    sev = "info"
    if event_kind == "firing":
        if any(a.get("severity") == "error" for a in alerts):
            sev = "error"
        elif any(a.get("severity") == "warning" for a in alerts):
            sev = "warning"
    payload = {
        "event": event_map.get(event_kind, "teslamate.alert"),
        "status": event_kind,
        "severity": sev,
        "fingerprint": fingerprint,
        "host": host_label,
        "timestamp": now_str,
        "trigger": TRIGGER_SOURCE,
        "title": title,
        "summary": body_text,
        "alerts": [
            {"code": a["code"], "severity": a["severity"], "title": a["title"], "detail": a["detail"]}
            for a in alerts
        ],
        "recovered_codes": list(recovered_codes or []),
    }
    if secret:
        raw_bytes = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        sig = hmac.new(secret.encode("utf-8"), raw_bytes, digestmod=hashlib.sha256).hexdigest()
        headers["X-TeslaMate-Signature"] = f"sha256={sig}"
    return url, headers, payload


def send_webhook(cfg, event_kind, alerts, recovered_codes, fingerprint):
    host_label = socket.gethostname() or "teslamate-host"
    if not cfg["webhook_url"] and not DRY_RUN:
        return {"ok": False, "sent": False, "attempts": 0, "http_status": 0, "message": "未配置 Webhook 地址"}
    if cfg["type"] == "telegram" and not cfg["telegram_chat_id"]:
        return {"ok": False, "sent": False, "attempts": 0, "http_status": 0, "message": "Telegram 通道缺少 chat_id"}

    url, headers, payload = build_webhook_request(
        cfg, event_kind, alerts, recovered_codes, fingerprint, host_label, NOW_STR
    )
    if DRY_RUN:
        return {
            "ok": True,
            "sent": False,
            "dry_run": True,
            "channel_type": cfg["type"],
            "header_keys": sorted(headers.keys()),
            "payload": payload,
            "message": f"dry-run 组包成功（类型：{cfg['type']}）",
        }

    body_bytes = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    max_attempts = 2  # 最多重试 1 次，克制不阻塞
    last_err = ""
    last_code = 0
    for attempt in range(1, max_attempts + 1):
        try:
            req = urllib.request.Request(url, data=body_bytes, method="POST", headers=headers)
            with urllib.request.urlopen(req, timeout=TIMEOUT_SEC) as resp:
                code = int(getattr(resp, "status", 200) or 200)
                _ = resp.read(512)
                if 200 <= code < 300:
                    return {
                        "ok": True,
                        "sent": True,
                        "attempts": attempt,
                        "http_status": code,
                        "channel_type": cfg["type"],
                        "message": f"Webhook 发送成功（HTTP {code}，类型：{cfg['type']}）",
                    }
                last_code = code
                last_err = f"HTTP {code}"
                if 400 <= code < 500:
                    break  # 4xx 不重试
        except urllib.error.HTTPError as e:
            last_code = int(getattr(e, "code", 0) or 0)
            last_err = sanitize_text(f"HTTP {last_code} {getattr(e, 'reason', '')}")
            if 400 <= last_code < 500:
                break
        except Exception as e:
            last_err = sanitize_text(f"{type(e).__name__}: {e}")
        if attempt < max_attempts:
            time.sleep(1)

    return {
        "ok": False,
        "sent": False,
        "attempts": attempt,
        "http_status": last_code,
        "channel_type": cfg["type"],
        "message": f"Webhook 发送失败（不阻塞主流程）：{last_err}",
    }


def out(obj, exit_code=0):
    print(json.dumps(obj, ensure_ascii=False))
    sys.exit(exit_code)


if ACTION == "config_get":
    cfg = load_config()
    st = load_state()
    out({"ok": True, "checked_at": NOW_STR, "config": public_config_view(cfg, st)})

elif ACTION == "config_set":
    raw_in = read_stdin_payload()
    try:
        req = json.loads(raw_in) if raw_in else {}
    except Exception:
        out({"ok": False, "checked_at": NOW_STR, "error": "配置 JSON 格式非法"}, 1)
    if not isinstance(req, dict):
        out({"ok": False, "checked_at": NOW_STR, "error": "配置主体必须为 JSON 对象"}, 1)

    old_cfg = load_config()
    ch_type = str(req.get("type", old_cfg["type"]) or "generic").strip().lower()
    if ch_type not in VALID_TYPES:
        out({"ok": False, "checked_at": NOW_STR, "error": f"不支持的 Webhook 类型：{ch_type}"}, 1)

    enabled = bool(req.get("enabled", old_cfg["enabled"]))
    clear_url = bool(req.get("clear_url", False))
    new_url = str(req.get("webhook_url") or "").strip()
    if clear_url:
        final_url = ""
    elif new_url:
        ok_u, err_u = validate_webhook_url(new_url)
        if not ok_u:
            out({"ok": False, "checked_at": NOW_STR, "error": err_u}, 1)
        final_url = new_url
    else:
        final_url = old_cfg["webhook_url"]

    clear_secret = bool(req.get("clear_secret", False))
    new_secret = str(req.get("secret") or "").strip()
    if clear_secret:
        final_secret = ""
    elif new_secret:
        final_secret = new_secret
    else:
        final_secret = old_cfg["secret"]

    tg_chat_id = str(req.get("telegram_chat_id", old_cfg["telegram_chat_id"]) or "").strip()
    if ch_type == "telegram" and tg_chat_id and not re.match(r"^-?[A-Za-z0-9_@]{2,64}$", tg_chat_id):
        out({"ok": False, "checked_at": NOW_STR, "error": "Telegram chat_id 格式非法"}, 1)

    try:
        if "cooldown_seconds" in req and str(req.get("cooldown_seconds")).strip() != "":
            cooldown = int(req["cooldown_seconds"])
        elif "cooldown_hours" in req and str(req.get("cooldown_hours")).strip() != "":
            cooldown = int(float(req["cooldown_hours"]) * 3600)
        else:
            cooldown = old_cfg["cooldown_seconds"]
    except Exception:
        out({"ok": False, "checked_at": NOW_STR, "error": "冷却时间必须为数字"}, 1)
    cooldown = max(60, min(86400, cooldown))

    try:
        if "disk_warn_mb" in req and str(req.get("disk_warn_mb")).strip() != "":
            disk_warn_mb = int(req["disk_warn_mb"])
        else:
            disk_warn_mb = old_cfg["disk_warn_mb"]
    except Exception:
        out({"ok": False, "checked_at": NOW_STR, "error": "磁盘告警阈值必须为整数"}, 1)
    disk_warn_mb = max(128, min(1048576, disk_warn_mb))

    if enabled and not final_url:
        out({"ok": False, "checked_at": NOW_STR, "error": "启用 Webhook 前请先填写有效的 Webhook 地址"}, 1)
    if enabled and ch_type == "telegram" and not tg_chat_id:
        out({"ok": False, "checked_at": NOW_STR, "error": "启用 Telegram 推送必须填写 chat_id"}, 1)

    saved = {
        "enabled": enabled,
        "type": ch_type,
        "webhook_url": final_url,
        "secret": final_secret,
        "telegram_chat_id": tg_chat_id,
        "cooldown_seconds": cooldown,
        "disk_warn_mb": disk_warn_mb,
        "updated_at": NOW_STR,
    }
    atomic_write_json_600(ALERT_CONFIG, saved)
    st = load_state()
    out({
        "ok": True,
        "checked_at": NOW_STR,
        "message": "告警与 Webhook 配置已保存到 600 权限文件（地址与密钥不回显）",
        "config": public_config_view(saved, st),
    })

elif ACTION == "test":
    cfg = load_config()
    st = load_state()
    # 允许测试时通过 stdin 仅覆盖 channel type（供 dry-run 组包测试），但不接受未保存的明文直接落盘
    raw_in = read_stdin_payload()
    if raw_in:
        try:
            override = json.loads(raw_in)
            if isinstance(override, dict) and override.get("type") in VALID_TYPES and DRY_RUN:
                cfg["type"] = override["type"]
                if override.get("telegram_chat_id"):
                    cfg["telegram_chat_id"] = str(override["telegram_chat_id"])
                if override.get("secret"):
                    cfg["secret"] = str(override["secret"])
        except Exception:
            pass
    res = send_webhook(cfg, "test", [], [], "test")
    if not DRY_RUN:
        st["last_checked_at"] = NOW_STR
        st["last_send_status"] = "sent" if res.get("ok") else "failed"
        st["last_send_message"] = sanitize_text(res.get("message") or "")
        try:
            atomic_write_json_600(ALERT_STATE, st)
        except Exception:
            pass
    out({
        "ok": bool(res.get("ok")),
        "checked_at": NOW_STR,
        "notify": res,
        "config": public_config_view(cfg, st),
    }, 0 if res.get("ok") else 0)

elif ACTION in ("status", "evaluate"):
    cfg = load_config()
    st = load_state()
    snap = collect_snapshot(cfg)
    alerts = evaluate_alerts(snap, cfg)
    fp = compute_fingerprint(alerts)
    active_codes = [a["code"] for a in alerts]
    has_alert = len(alerts) > 0
    cooldown_sec = cfg["cooldown_seconds"]

    decision = "idle"
    cooldown_remaining = 0
    recovered_codes = []
    notify_res = None

    if has_alert:
        if fp != st["last_sent_fingerprint"]:
            decision = "send_new"
        else:
            elapsed = max(0, NOW_EPOCH - int(st["last_sent_at"] or 0))
            if elapsed < cooldown_sec:
                decision = "suppressed_cooldown"
                cooldown_remaining = cooldown_sec - elapsed
            else:
                decision = "send_cooldown_expired"
    else:
        if st["last_sent_fingerprint"] and st["last_active_codes"]:
            decision = "send_recovered"
            recovered_codes = list(st["last_active_codes"])
        else:
            decision = "idle"

    if ACTION == "evaluate" and DO_NOTIFY:
        if decision in ("send_new", "send_cooldown_expired"):
            if not cfg["enabled"] or not cfg["webhook_url"]:
                notify_res = {"ok": True, "sent": False, "skipped": True, "message": "Webhook 未启用或未配置，仅页面红点展示"}
                st["last_send_status"] = "disabled"
                st["last_send_message"] = notify_res["message"]
            else:
                notify_res = send_webhook(cfg, "firing", alerts, [], fp)
                if notify_res.get("ok"):
                    st["last_sent_at"] = NOW_EPOCH
                    st["last_sent_fingerprint"] = fp
                    st["last_active_codes"] = active_codes
                    st["last_send_status"] = "sent"
                else:
                    st["last_send_status"] = "failed"
                st["last_send_message"] = sanitize_text(notify_res.get("message") or "")
        elif decision == "send_recovered":
            if not cfg["enabled"] or not cfg["webhook_url"]:
                notify_res = {"ok": True, "sent": False, "skipped": True, "message": "告警已恢复（Webhook 未启用）"}
                st["last_sent_fingerprint"] = ""
                st["last_active_codes"] = []
                st["last_recovered_at"] = NOW_EPOCH
                st["last_send_status"] = "recovered"
                st["last_send_message"] = notify_res["message"]
            else:
                notify_res = send_webhook(cfg, "recovered", [], recovered_codes, "")
                if notify_res.get("ok"):
                    st["last_sent_fingerprint"] = ""
                    st["last_active_codes"] = []
                    st["last_recovered_at"] = NOW_EPOCH
                    st["last_send_status"] = "recovered"
                else:
                    st["last_send_status"] = "failed"
                st["last_send_message"] = sanitize_text(notify_res.get("message") or "")
        elif decision == "suppressed_cooldown":
            notify_res = {
                "ok": True,
                "sent": False,
                "suppressed": True,
                "cooldown_remaining": cooldown_remaining,
                "message": f"同状态指纹冷却中，剩余 {cooldown_remaining} 秒（防刷屏）",
            }
            st["last_send_status"] = "suppressed_cooldown"
            st["last_send_message"] = notify_res["message"]
        else:
            notify_res = {"ok": True, "sent": False, "message": "当前无活跃告警"}

        st["last_checked_at"] = NOW_STR
        st["last_fingerprint"] = fp
        try:
            atomic_write_json_600(ALERT_STATE, st)
        except Exception:
            pass

    out({
        "ok": True,
        "checked_at": NOW_STR,
        "alert_red_dot": has_alert,
        "alert_count": len(alerts),
        "fingerprint": fp,
        "decision": decision,
        "cooldown_remaining": cooldown_remaining,
        "recovered_codes": recovered_codes,
        "alerts": alerts,
        "notify": notify_res,
        "config": public_config_view(cfg, st),
    })

else:
    out({"ok": False, "checked_at": NOW_STR, "error": f"不支持的操作：{ACTION}"}, 1)
PYEOF
