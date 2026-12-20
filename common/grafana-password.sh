#!/bin/sh
# Grafana 管理员账号改密脚本（API 优先 + CLI 兜底）
# 安全硬要求：
# 1. 所有密码严格通过 stdin（JSON）传入，绝不进入命令行参数、环境变量、日志或仓库
# 2. 绝不回显旧密码或新密码明文
# 3. 改密后立刻验证新密码登录，失败明说具体原因
# 4. 不写死 Grafana 端口，从 grafana.env 或 UCI 动态获取

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

GRAFANA_ENV="${GRAFANA_ENV_FILE:-/etc/teslamate-onekey/grafana.env}"
GF_URL="${GRAFANA_URL:-}"
GF_CONTAINER="${GRAFANA_CONTAINER:-}"
JSON_OUTPUT=1

emit_err() {
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '{"ok":false,"verified":false,"error":"%s","checked_at":"%s"}\n' "$(tm_json_escape "$1")" "$now"
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --config) [ $# -ge 2 ] || emit_err "缺少 --config"; GRAFANA_ENV="$2"; shift 2 ;;
        --url) [ $# -ge 2 ] || emit_err "缺少 --url"; GF_URL="$2"; shift 2 ;;
        --container) [ $# -ge 2 ] || emit_err "缺少 --container"; GF_CONTAINER="$2"; shift 2 ;;
        --json) JSON_OUTPUT=1; shift ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

# 依赖自检：需要 python3 解析 stdin JSON 并通过受限内存完成 HTTP Basic 认证（避免密码进 ps 参数）
PY="$(tm_find_python || true)"
[ -n "$PY" ] || emit_err "依赖缺失：宿主机未安装 python3，无法安全执行 Grafana 改密与登录验证"

# 动态确定 Grafana URL（不写死 3000 端口）
if [ -z "$GF_URL" ] && [ -f "$GRAFANA_ENV" ]; then
    if tm_assert_not_web_dir "$GRAFANA_ENV" && tm_check_secret_perm "$GRAFANA_ENV"; then
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                GRAFANA_URL=*)
                    val="${line#*=}"
                    val="${val#\"}"; val="${val%\"}"
                    val="${val#\'}"; val="${val%\'}"
                    [ -n "$val" ] && GF_URL="$val"
                    ;;
            esac
        done < "$GRAFANA_ENV"
    fi
fi

if [ -z "$GF_URL" ]; then
    lan_ip="${LAN_IP:-}"
    gf_port="${GRAFANA_PORT:-}"
    onekey_cfg="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
    if [ -f "$onekey_cfg" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in ''|'#'*) continue ;; esac
            k="${line%%=*}"; v="${line#*=}"
            v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
            case "$k" in
                LAN_IP) [ -z "$lan_ip" ] && [ -n "$v" ] && lan_ip="$v" ;;
                GRAFANA_PORT) [ -z "$gf_port" ] && [ -n "$v" ] && gf_port="$v" ;;
            esac
        done < "$onekey_cfg"
    fi
    if command -v uci >/dev/null 2>&1; then
        [ -n "$lan_ip" ] || lan_ip="$(uci -q get teslamate.main.lan_ip 2>/dev/null || uci -q get network.lan.ipaddr 2>/dev/null || true)"
        if [ -z "$gf_port" ]; then
            p="$(uci -q get teslamate.main.grafana_port 2>/dev/null || true)"
            [ -n "$p" ] && gf_port="$p"
        fi
    fi
    GF_URL="http://${lan_ip:-127.0.0.1}:${gf_port:-3000}"
fi

# 自动探测 Grafana 容器名（供 CLI 重置模式使用）
if [ -z "$GF_CONTAINER" ] && command -v docker >/dev/null 2>&1; then
    for c in teslamate-grafana teslamate-grafana-1 teslamate_grafana_1 grafana; do
        if docker inspect "$c" >/dev/null 2>&1; then
            GF_CONTAINER="$c"
            break
        fi
    done
    if [ -z "$GF_CONTAINER" ]; then
        GF_CONTAINER="$(docker ps --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /grafana/ {print $1; exit}' || true)"
    fi
fi

# 从 stdin 读取 JSON 并放入受限 600 临时文件（仅本进程可读，退出自动销毁）
umask 077
TMP_IN="$(mktemp /tmp/tm_gf_pw.XXXXXX 2>/dev/null || printf '/tmp/tm_gf_pw.%s' "$$")"
chmod 600 "$TMP_IN" 2>/dev/null || true
cleanup() {
    rm -f "$TMP_IN" 2>/dev/null || true
}
trap cleanup EXIT

cat > "$TMP_IN"

# 由 Python 读取受限临时文件：校验参数、执行 API 或 CLI 改密、并验证新密码登录
"$PY" - "$TMP_IN" "$GF_URL" "$GF_CONTAINER" <<'PYEOF'
import base64
import datetime
import json
import subprocess
import sys
import urllib.error
import urllib.request

tmp_path, gf_url, gf_container = sys.argv[1], sys.argv[2].rstrip("/"), sys.argv[3]
now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")

def out(obj):
    obj.setdefault("checked_at", now)
    print(json.dumps(obj, ensure_ascii=False))
    sys.exit(0 if obj.get("ok") else 1)

try:
    with open(tmp_path, "r", encoding="utf-8") as f:
        payload = json.load(f)
except Exception:
    out({"ok": False, "verified": False, "error": "输入格式错误：无法解析改密请求"})

mode = str(payload.get("mode") or "api").strip().lower()
username = str(payload.get("username") or "admin").strip()
old_pw = str(payload.get("old_password") or "")
new_pw = str(payload.get("new_password") or "")
confirm_pw = str(payload.get("confirm_password") or new_pw)

if mode not in ("api", "cli"):
    out({"ok": False, "verified": False, "error": "不支持的改密模式（仅限 api 或 cli）"})
if not username or any(c in username for c in "\r\n:/@ "):
    out({"ok": False, "verified": False, "error": "管理员用户名格式非法"})
if len(new_pw) < 8:
    out({"ok": False, "verified": False, "error": "新密码长度不能少于 8 位"})
if len(new_pw) > 128:
    out({"ok": False, "verified": False, "error": "新密码长度不能超过 128 位"})
if new_pw != confirm_pw:
    out({"ok": False, "verified": False, "error": "两次输入的新密码不一致"})

def login_session(user, pw):
    """TeslaMate Grafana 镜像禁用 Basic Auth，必须走 /login session。"""
    body = json.dumps({"user": user, "password": pw}).encode("utf-8")
    req = urllib.request.Request(
        f"{gf_url}/login",
        data=body,
        method="POST",
        headers={"Content-Type": "application/json", "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            cookies = resp.headers.get_all("Set-Cookie") or []
            cookie = "; ".join(c.split(";", 1)[0] for c in cookies if "=" in c)
            if resp.status == 200 and cookie:
                return True, cookie, ""
            return False, "", f"登录返回 HTTP {resp.status} 但未取得 session"
    except urllib.error.HTTPError as e:
        if e.code == 401:
            return False, "", "用户名或密码错误（Grafana 返回 HTTP 401）"
        return False, "", f"登录失败（HTTP {e.code}）"
    except Exception as e:
        return False, "", f"无法连接 Grafana ({gf_url})：{type(e).__name__}"

def verify_login(user, pw):
    ok, cookie, err = login_session(user, pw)
    if not ok:
        return False, err
    req = urllib.request.Request(
        f"{gf_url}/api/user",
        method="GET",
        headers={"Cookie": cookie, "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            if resp.status == 200:
                body = json.loads(resp.read().decode("utf-8", errors="replace"))
                login_name = body.get("login") or user
                return True, f"已通过 Grafana session 登录验证（当前用户：{login_name}）"
            return False, f"登录验证返回异常 HTTP 状态码: {resp.status}"
    except urllib.error.HTTPError as e:
        return False, f"登录验证失败（HTTP {e.code}）"
    except Exception as e:
        return False, f"无法连接 Grafana ({gf_url}) 完成登录验证：{type(e).__name__}"

if mode == "api":
    if not old_pw:
        out({"ok": False, "verified": False, "error": "API 模式必须填写当前旧密码（忘记旧密码请切换到「容器 CLI 重置」模式）"})
    if old_pw == new_pw:
        out({"ok": False, "verified": False, "error": "新密码不能与旧密码相同"})

    ok_login, cookie, login_err = login_session(username, old_pw)
    if not ok_login:
        out({"ok": False, "verified": False, "error": "旧密码验证失败：" + login_err})

    body_bytes = json.dumps({
        "oldPassword": old_pw,
        "newPassword": new_pw,
        "confirmNew": new_pw,
    }).encode("utf-8")

    req = urllib.request.Request(
        f"{gf_url}/api/user/password",
        data=body_bytes,
        method="PUT",
        headers={
            "Cookie": cookie,
            "Content-Type": "application/json",
            "Accept": "application/json",
            "Referer": gf_url + "/profile/password",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=12) as resp:
            if resp.status not in (200, 204):
                out({"ok": False, "verified": False, "error": f"Grafana API 返回非预期状态码 HTTP {resp.status}"})
    except urllib.error.HTTPError as e:
        if e.code == 401:
            out({"ok": False, "verified": False, "error": "旧密码错误或用户名不存在（Grafana 返回 HTTP 401）"})
        elif e.code == 400:
            out({"ok": False, "verified": False, "error": "Grafana 拒绝了该密码（HTTP 400，可能不符合密码策略）"})
        elif e.code == 403:
            out({"ok": False, "verified": False, "error": "当前账号无权通过 API 修改密码（HTTP 403）"})
        else:
            out({"ok": False, "verified": False, "error": f"调用 Grafana 改密接口失败（HTTP {e.code}）"})
    except Exception as e:
        out({"ok": False, "verified": False, "error": f"无法连接 Grafana ({gf_url})：{type(e).__name__}，请检查容器状态与端口配置"})

    ok_verify, verify_msg = verify_login(username, new_pw)
    if not ok_verify:
        out({"ok": False, "verified": False, "error": "密码修改请求已提交，但改后登录验证失败：" + verify_msg})

    out({
        "ok": True,
        "mode": "api",
        "verified": True,
        "grafana_url": gf_url,
        "message": "Grafana 密码已修改成功！" + verify_msg + "（密码未写入日志，也不会回显）",
    })

else:
    # CLI 模式：通过 stdin 管道重置 admin 密码，严禁将密码放入命令行参数
    if not gf_container:
        out({"ok": False, "verified": False, "error": "未检测到运行中的 Grafana 容器，无法执行 CLI 重置"})
    if username != "admin":
        out({"ok": False, "verified": False, "error": "CLI 重置模式仅支持重置默认管理员账号 admin；其他账号请使用 API 模式"})

    try:
        proc = subprocess.run(
            ["docker", "exec", "-i", gf_container, "grafana", "cli", "admin", "reset-admin-password", "--password-from-stdin"],
            input=(new_pw + "\n").encode("utf-8"),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=20,
        )
    except FileNotFoundError:
        out({"ok": False, "verified": False, "error": "宿主机未找到 docker 命令"})
    except subprocess.TimeoutExpired:
        out({"ok": False, "verified": False, "error": "执行 Grafana CLI 重置超时"})
    except Exception as e:
        out({"ok": False, "verified": False, "error": f"执行 Grafana CLI 失败：{type(e).__name__}"})

    if proc.returncode != 0:
        out({
            "ok": False,
            "verified": False,
            "error": "Grafana CLI 重置失败（退出码 %d）：请确认 Grafana 容器处于运行状态且版本支持 --password-from-stdin（Grafana 9+/13.x）" % proc.returncode,
        })

    ok_verify, verify_msg = verify_login("admin", new_pw)
    if not ok_verify:
        out({"ok": False, "verified": False, "error": "CLI 重置命令已返回成功，但新密码登录验证失败：" + verify_msg})

    out({
        "ok": True,
        "mode": "cli",
        "verified": True,
        "grafana_url": gf_url,
        "message": "Grafana 管理员密码已通过 CLI 重置成功！" + verify_msg + "（密码未进命令行参数，未写入日志）",
    })
PYEOF
