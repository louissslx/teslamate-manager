#!/bin/sh
# Grafana 仪表盘汉化应用脚本（只改标题，不动查询/变量/数据源，幂等可重跑）
# 映射优先级：uid_map.json (dashboard UID + panel ID) -> zh_map.json (英文标题回退) -> locales/zh.json (dashboards)
# 令牌仅从环境变量或 600 权限配置文件读取，绝不写死在脚本中。

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
CONFIG_FILE="${GRAFANA_ENV_FILE:-/etc/teslamate-onekey/grafana.env}"
UID_MAP_FILE="${SCRIPT_DIR}/uid_map.json"
ZH_MAP_FILE="${SCRIPT_DIR}/zh_map.json"
LOCALE_ZH_FILE="${SCRIPT_DIR}/../locales/zh.json"

GRAFANA_URL="${GRAFANA_URL:-}"
GRAFANA_TOKEN="${GRAFANA_TOKEN:-}"
MODE="apply"
DRY_RUN=0
JSON_OUTPUT=0

usage() {
    cat <<'EOF'
用法: apply-zh.sh [选项]

说明:
  调用本机 Grafana HTTP API，仅替换仪表盘与面板标题，不改动任何查询(targets)、
  变量(templating)或数据源(datasource)，支持重复执行（幂等）。

选项:
  --config <路径>      指定含 GRAFANA_URL 与 GRAFANA_TOKEN 的配置文件（默认 /etc/teslamate-onekey/grafana.env）
  --dry-run            仅预览将要修改的标题，不写回 Grafana
  --status             只读检查当前 Grafana 仪表盘汉化覆盖情况
  --export-uid-map     读取本机 Grafana 真实 UID + panel ID，结合 zh_map.json 生成/更新 uid_map.json
  --json               以 JSON 格式输出（供 LuCI 页面调用）
  -h, --help           显示帮助
EOF
}

emit_error() {
    msg="$1"
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        esc="$(printf '%s' "$msg" | tr '\000-\010\013\014\016-\037\177' ' ' | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g' | tr '\n' ' ')"
        printf '{"ok":false,"configured":false,"error":"%s","checked_at":"%s"}\n' "$esc" "$now"
    else
        printf '[ERROR] %s\n' "$msg" >&2
    fi
    exit 1
}

load_safe_grafana_env() {
    file="$1"
    [ -f "$file" ] || return 0

    case "$file" in
        /www|/www/*|*/www/*)
            emit_error "安全拦截：Grafana 令牌配置文件禁止放在 Web 目录 ($file)"
            ;;
    esac

    # 检查文件权限（拒绝 group/other 可读）
    perm="$(stat -c '%a' "$file" 2>/dev/null || ls -l "$file" | awk '{print $1}')"
    case "$perm" in
        600|400|-rw-------|-r--------) ;;
        *)
            emit_error "安全拦截：$file 权限过于宽松 ($perm)，请先执行 chmod 600 $file"
            ;;
    esac

    while IFS= read -r line || [ -n "$line" ]; do
        line="$(printf '%s' "$line" | tr -d '\r')"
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
            GRAFANA_URL) [ -z "$GRAFANA_URL" ] && GRAFANA_URL="$val" ;;
            GRAFANA_TOKEN) [ -z "$GRAFANA_TOKEN" ] && GRAFANA_TOKEN="$val" ;;
        esac
    done < "$file"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --config)
            [ $# -ge 2 ] || emit_error "缺少 --config 参数值"
            CONFIG_FILE="$2"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --status)
            MODE="status"
            shift
            ;;
        --export-uid-map)
            MODE="export_uid_map"
            shift
            ;;
        --json)
            JSON_OUTPUT=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            emit_error "不支持的参数: $1"
            ;;
    esac
done

load_safe_grafana_env "$CONFIG_FILE"

if [ -z "$GRAFANA_URL" ] || [ -z "$GRAFANA_TOKEN" ]; then
    msg="未配置 GRAFANA_URL 或 GRAFANA_TOKEN。请在 ${CONFIG_FILE} 中配置（权限 600）或通过环境变量传入。"
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"configured":false,"error":"%s","checked_at":"%s"}\n' "$msg" "$now"
        exit 0
    else
        printf '[WARN] %s\n' "$msg" >&2
        exit 1
    fi
fi

if ! command -v python3 >/dev/null 2>&1; then
    emit_error "未找到 python3，请在宿主机安装 python3-light（opkg update && opkg install python3-light）"
fi

[ -f "$ZH_MAP_FILE" ] || emit_error "缺少标题对照表: $ZH_MAP_FILE"
[ -f "$UID_MAP_FILE" ] || emit_error "缺少 UID 映射表: $UID_MAP_FILE"

export GRAFANA_URL GRAFANA_TOKEN UID_MAP_FILE ZH_MAP_FILE LOCALE_ZH_FILE MODE DRY_RUN JSON_OUTPUT

python3 - <<'PYEOF'
import json
import os
import re
import sys
import urllib.error
import urllib.request
from datetime import datetime

grafana_url = os.environ["GRAFANA_URL"].rstrip("/")
grafana_token = os.environ["GRAFANA_TOKEN"]
uid_map_file = os.environ["UID_MAP_FILE"]
zh_map_file = os.environ["ZH_MAP_FILE"]
locale_zh_file = os.environ["LOCALE_ZH_FILE"]
mode = os.environ["MODE"]
dry_run = os.environ["DRY_RUN"] == "1"
json_output = os.environ["JSON_OUTPUT"] == "1"
checked_at = datetime.now().strftime("%Y-%m-%d %H:%M:%S")


def api_request(path, method="GET", payload=None):
    url = f"{grafana_url}{path}"
    headers = {
        "Authorization": f"Bearer {grafana_token}",
        "Accept": "application/json",
    }
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=15) as resp:
        raw = resp.read().decode("utf-8")
        return json.loads(raw) if raw else {}


def load_json(path, default):
    if not os.path.isfile(path):
        return default
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


uid_map_doc = load_json(uid_map_file, {"_meta": {}, "dashboards": {}})
uid_dashboards = uid_map_doc.get("dashboards", {}) if isinstance(uid_map_doc, dict) else {}
zh_map = load_json(zh_map_file, {})
locale_doc = load_json(locale_zh_file, {})
locale_dashboards = locale_doc.get("dashboards", {}) if isinstance(locale_doc, dict) else {}

# 合并标题回退表：zh_map 优先，locale dashboards 补充
title_fallback = {}
title_fallback.update(locale_dashboards)
title_fallback.update(zh_map)
zh_values = set(title_fallback.values())

# 统计口径：已汉化按标题含中文字符计（上游自带中文也算，不只数词典译文命中）；
# 变量名标题（如 $car_id）不是给人看的文案，单独计数、不进分母。
CJK_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]")
VARIABLE_TITLE_RE = re.compile(r"^\$\{?[A-Za-z_][A-Za-z0-9_]*\}?$")


def classify_title(stats, cur_title, new_title):
    """按新口径记一笔标题统计，返回是否计入分母。"""
    if VARIABLE_TITLE_RE.match(cur_title.strip()):
        stats["variable_titles"] += 1
        return False
    stats["total_titles"] += 1
    if cur_title in zh_values or (new_title and new_title == cur_title):
        stats["dict_zh"] += 1
    # 已汉化按含中文计：当前标题含中文就算（哪怕词典还想换成另一译文、同时记待替换）；
    # apply 真执行（非 dry-run）时刚刷成中文的也算，避免刷完报的已汉化数比实际少一截。
    # pending 与 already_zh 因此可重叠，unmapped 只记非中文且无译文的。
    will_apply = mode == "apply" and not dry_run
    if CJK_RE.search(cur_title) or (
        will_apply and new_title and new_title != cur_title and CJK_RE.search(new_title)
    ):
        stats["already_zh"] += 1
    if new_title and new_title != cur_title:
        stats["pending_updates"] += 1
    elif not CJK_RE.search(cur_title):
        stats["unmapped"] += 1
    return True


def lookup_dashboard_title(uid, current_title):
    entry = uid_dashboards.get(uid)
    if isinstance(entry, dict) and entry.get("title"):
        return entry["title"], "uid_map"
    if current_title in title_fallback:
        return title_fallback[current_title], "title_fallback"
    return None, None


def lookup_panel_title(uid, panel_id, current_title):
    entry = uid_dashboards.get(uid)
    if isinstance(entry, dict):
        panels = entry.get("panels", {})
        pid_key = str(panel_id)
        if pid_key in panels and panels[pid_key]:
            return panels[pid_key], "uid_map"
    if current_title in title_fallback:
        return title_fallback[current_title], "title_fallback"
    return None, None


def walk_panels(uid, panels, stats, apply_changes, export_panels=None):
    if not isinstance(panels, list):
        return
    for panel in panels:
        if not isinstance(panel, dict):
            continue
        pid = panel.get("id")
        cur_title = panel.get("title")
        if isinstance(cur_title, str) and cur_title.strip():
            new_title, source = lookup_panel_title(uid, pid, cur_title)
            if export_panels is not None and pid is not None:
                if new_title:
                    export_panels[str(pid)] = new_title
            classify_title(stats, cur_title, new_title)
            if new_title and new_title != cur_title and apply_changes:
                panel["title"] = new_title
                stats["changed_in_dash"] += 1
        # 仅递归处理折叠行内嵌套 panels，不触碰 targets / templating / datasource
        nested = panel.get("panels")
        if isinstance(nested, list):
            walk_panels(uid, nested, stats, apply_changes, export_panels)


try:
    dash_list = api_request("/api/search?type=dash-db&limit=500")
except urllib.error.HTTPError as e:
    err_msg = f"Grafana API 返回 HTTP {e.code}，请检查 GRAFANA_TOKEN 权限（需要仪表盘读写权限）与 GRAFANA_URL。"
    if json_output:
        print(json.dumps({"ok": False, "configured": True, "error": err_msg, "checked_at": checked_at}, ensure_ascii=False))
        sys.exit(0)
    print(f"[ERROR] {err_msg}", file=sys.stderr)
    sys.exit(1)
except Exception as e:
    err_msg = f"连接 Grafana 失败: {e}"
    if json_output:
        print(json.dumps({"ok": False, "configured": True, "error": err_msg, "checked_at": checked_at}, ensure_ascii=False))
        sys.exit(0)
    print(f"[ERROR] {err_msg}", file=sys.stderr)
    sys.exit(1)

stats = {
    "dashboards_scanned": 0,
    "dashboards_updated": 0,
    "dashboards_skipped": 0,
    "dashboards_failed": 0,
    "total_titles": 0,
    "variable_titles": 0,
    "already_zh": 0,
    "dict_zh": 0,
    "pending_updates": 0,
    "unmapped": 0,
    "changed_in_dash": 0,
}
exported = {}
errors = []

for item in dash_list:
    uid = item.get("uid")
    if not uid:
        continue
    stats["dashboards_scanned"] += 1
    stats["changed_in_dash"] = 0
    try:
        detail = api_request(f"/api/dashboards/uid/{uid}")
    except Exception as e:
        stats["dashboards_failed"] += 1
        errors.append(f"{uid}: 读取失败 ({e})")
        continue

    dash = detail.get("dashboard")
    meta = detail.get("meta", {})
    if not isinstance(dash, dict):
        stats["dashboards_skipped"] += 1
        continue

    # 跳过只读/外部预置不可覆写的仪表盘时记录失败而非崩溃
    cur_dash_title = dash.get("title", "")
    export_panels = {} if mode == "export_uid_map" else None
    export_dash_title = None

    if isinstance(cur_dash_title, str) and cur_dash_title.strip():
        new_dash_title, _ = lookup_dashboard_title(uid, cur_dash_title)
        if new_dash_title:
            export_dash_title = new_dash_title
        classify_title(stats, cur_dash_title, new_dash_title)
        if new_dash_title and new_dash_title != cur_dash_title and mode == "apply":
            dash["title"] = new_dash_title
            stats["changed_in_dash"] += 1

    walk_panels(uid, dash.get("panels", []), stats, mode == "apply", export_panels)

    if mode == "export_uid_map" and (export_dash_title or export_panels):
        exported[uid] = {
            "title": export_dash_title or cur_dash_title,
            "panels": export_panels,
        }

    if mode == "apply":
        if stats["changed_in_dash"] > 0:
            if dry_run:
                stats["dashboards_updated"] += 1
            else:
                payload = {
                    "dashboard": dash,
                    "overwrite": True,
                    "message": "teslamate-onekey zh-pack title update",
                }
                if meta.get("folderUid"):
                    payload["folderUid"] = meta["folderUid"]
                elif meta.get("folderId") is not None:
                    payload["folderId"] = meta["folderId"]
                try:
                    api_request("/api/dashboards/db", method="POST", payload=payload)
                    stats["dashboards_updated"] += 1
                except Exception as e:
                    stats["dashboards_failed"] += 1
                    errors.append(f"{uid}: 写回失败 ({e})")
        else:
            stats["dashboards_skipped"] += 1

if mode == "export_uid_map":
    uid_map_doc.setdefault("_meta", {})
    uid_map_doc["_meta"]["generated_at"] = checked_at
    uid_map_doc["dashboards"] = exported
    with open(uid_map_file, "w", encoding="utf-8") as f:
        json.dump(uid_map_doc, f, ensure_ascii=False, indent=2)
        f.write("\n")

result = {
    "ok": stats["dashboards_failed"] == 0,
    "configured": True,
    "mode": mode,
    "dry_run": dry_run,
    "checked_at": checked_at,
    "dashboards_scanned": stats["dashboards_scanned"],
    "dashboards_updated": stats["dashboards_updated"],
    "dashboards_skipped": stats["dashboards_skipped"],
    "dashboards_failed": stats["dashboards_failed"],
    "total_titles": stats["total_titles"],
    "all_titles": stats["total_titles"] + stats["variable_titles"],
    "variable_titles": stats["variable_titles"],
    "already_zh": stats["already_zh"],
    "chinese_titles": stats["already_zh"],
    "dict_zh": stats["dict_zh"],
    "pending_updates": stats["pending_updates"],
    "unmapped": stats["unmapped"],
    "errors": errors,
}

if json_output:
    print(json.dumps(result, ensure_ascii=False))
else:
    print(f"=== Grafana 仪表盘汉化 ({mode}, dry_run={dry_run}) [{checked_at}] ===")
    print(f"扫描仪表盘: {stats['dashboards_scanned']} | 已更新: {stats['dashboards_updated']} | 跳过(无变更): {stats['dashboards_skipped']} | 失败: {stats['dashboards_failed']}")
    print(f"标题统计:   已汉化(含中文) {stats['already_zh']} / {stats['total_titles']} | 其中词典译文 {stats['dict_zh']} | 待替换 {stats['pending_updates']} | 词典外非中文标题 {stats['unmapped']} | 变量名标题(不计入) {stats['variable_titles']}")
    if mode == "export_uid_map":
        print(f"已导出 {len(exported)} 个仪表盘的 UID+Panel ID 映射到: {uid_map_file}")
    if errors:
        print("错误详情:")
        for err in errors:
            print(f"  - {err}")
PYEOF
