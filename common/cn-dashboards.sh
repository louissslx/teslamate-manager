#!/bin/sh
# TeslaMate 中文仪表盘包一键导入 / 更新检查 / 升级后核对重导脚本（二期第一批变更项）
#
# 上游出处与开源许可声明：
# - 出处：wjsall 维护的 TeslaMate 中文仪表盘包（含峰谷电价等社区增强图表）
# - 许可证：GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later)
# - 分发边界：本仓库不打包、不内置、不分发任何上游仪表盘 JSON 文件；
#   所有导入均在用户本机按需从上游公开仓库或用户本地目录读取，并通过 Grafana HTTP API 写入本机 Grafana。
# - 安全约束：绝不修改 TeslaMate 本体数据库表结构；Grafana Token 直接由 Python 从 600 权限 grafana.env 读取，不进命令行参数与日志。

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

GRAFANA_ENV="${GRAFANA_ENV_FILE:-/etc/teslamate-onekey/grafana.env}"
STATE_FILE="${CN_DASHBOARDS_STATE:-/etc/teslamate-onekey/cn-dashboards-state.json}"
REPO_SLUG="${CN_DASHBOARDS_REPO:-wjsall/teslamate-chinese-dashboards}"
SOURCE_DIR=""
SOURCE_TARBALL=""
BACKUP_FILE=""
REGISTRY_CONFIG=""
ACTION="status"

emit_err() {
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '{"ok":false,"error":"%s","checked_at":"%s"}\n' "$(tm_json_escape "$1")" "$now"
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --status) ACTION="status"; shift ;;
        --check-update) ACTION="check_update"; shift ;;
        --import) ACTION="import"; shift ;;
        --offline-import) ACTION="import"; shift ;;
        --verify-reimport) ACTION="verify_reimport"; shift ;;
        --rollback) ACTION="rollback"; shift ;;
        --grafana-env) [ $# -ge 2 ] || emit_err "缺少 --grafana-env"; GRAFANA_ENV="$2"; shift 2 ;;
        --state-file) [ $# -ge 2 ] || emit_err "缺少 --state-file"; STATE_FILE="$2"; shift 2 ;;
        --repo) [ $# -ge 2 ] || emit_err "缺少 --repo"; REPO_SLUG="$2"; shift 2 ;;
        --source-dir) [ $# -ge 2 ] || emit_err "缺少 --source-dir"; SOURCE_DIR="$2"; shift 2 ;;
        --source-tarball) [ $# -ge 2 ] || emit_err "缺少 --source-tarball"; SOURCE_TARBALL="$2"; shift 2 ;;
        --backup-file) [ $# -ge 2 ] || emit_err "缺少 --backup-file"; BACKUP_FILE="$2"; shift 2 ;;
        --registry-config) [ $# -ge 2 ] || emit_err "缺少 --registry-config"; REGISTRY_CONFIG="$2"; shift 2 ;;
        --json) shift ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

# 校验仓库名格式（owner/repo），防止 URL 注入
printf '%s' "$REPO_SLUG" | grep -Eq '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' || emit_err "上游仓库格式非法（应为 owner/repo）: $REPO_SLUG"

PY="$(tm_find_python || true)"
[ -n "$PY" ] || emit_err "依赖缺失：宿主机未安装 python3，无法执行中文仪表盘包检查或导入"

tm_assert_not_web_dir "$STATE_FILE" || emit_err "安全拦截：状态文件禁止位于 Web 目录"
tm_assert_not_web_dir "$GRAFANA_ENV" || emit_err "安全拦截：grafana.env 禁止位于 Web 目录"

if [ -n "$SOURCE_DIR" ]; then
    tm_assert_not_web_dir "$SOURCE_DIR" || emit_err "安全拦截：导入源目录禁止位于 Web 目录"
fi
if [ -n "$SOURCE_TARBALL" ]; then
    tm_assert_not_web_dir "$SOURCE_TARBALL" || emit_err "安全拦截：离线压缩包禁止位于 Web 目录"
fi
if [ -n "$BACKUP_FILE" ]; then
    tm_assert_not_web_dir "$BACKUP_FILE" || emit_err "安全拦截：回滚备份文件禁止位于 Web 目录"
fi

if [ "$ACTION" = "import" ] || [ "$ACTION" = "verify_reimport" ]; then
    if [ ! -f "$GRAFANA_ENV" ]; then
        emit_err "未找到 ${GRAFANA_ENV}，请先配置 GRAFANA_URL 与 GRAFANA_TOKEN（600 权限）"
    fi
    tm_check_secret_perm "$GRAFANA_ENV" || emit_err "安全拦截：${GRAFANA_ENV} 权限过于宽松，请先执行 chmod 600 ${GRAFANA_ENV}"
fi

# 支持 --source-dir 直接传入 .tar.gz / .tgz 文件，自动切换为离线压缩包模式
if [ -n "$SOURCE_DIR" ] && [ -f "$SOURCE_DIR" ] && [ -z "$SOURCE_TARBALL" ]; then
    case "$SOURCE_DIR" in
        *.tar.gz|*.tgz)
            SOURCE_TARBALL="$SOURCE_DIR"
            SOURCE_DIR=""
            ;;
    esac
fi

"$PY" - "$ACTION" "$GRAFANA_ENV" "$STATE_FILE" "$REPO_SLUG" "$SOURCE_DIR" "$SOURCE_TARBALL" "$BACKUP_FILE" "$SCRIPT_DIR" "$REGISTRY_CONFIG" <<'PYEOF'
import datetime
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.error
import urllib.request

action, gf_env_path, state_path, repo_slug, source_dir, source_tarball, backup_file, script_dir, registry_cfg = sys.argv[1:10]
now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
PACK_TAG = "teslamate-onekey-wjsall-zh"
FOLDER_TITLE = "TeslaMate 中文仪表盘包 (wjsall)"
LICENSE_NOTICE = "出处：wjsall 中文仪表盘包（含峰谷电价等增强图表）｜许可证：AGPL-3.0-or-later｜本工具按需本机导入，不分发上游 JSON，不改 TeslaMate 表结构。"

def out(obj):
    obj.setdefault("checked_at", now)
    obj.setdefault("attribution", "wjsall")
    obj.setdefault("license", "AGPL-3.0-or-later")
    obj.setdefault("repo", repo_slug)
    obj.setdefault("notice", LICENSE_NOTICE)
    print(json.dumps(obj, ensure_ascii=False))
    sys.exit(0 if obj.get("ok") else 1)

def load_state():
    if os.path.isfile(state_path):
        try:
            with open(state_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict):
                return data
        except Exception:
            pass
    return {
        "installed": False,
        "installed_version": "未导入",
        "imported_count": 0,
        "imported_uids": [],
        "last_imported_at": "",
        "repo": repo_slug,
    }

def save_state(st):
    d = os.path.dirname(state_path)
    if d:
        os.makedirs(d, mode=0o700, exist_ok=True)
    with open(state_path, "w", encoding="utf-8") as f:
        json.dump(st, f, ensure_ascii=False, indent=2)
    try:
        os.chmod(state_path, 0o600)
    except Exception:
        pass

def create_state_backup():
    if not os.path.isfile(state_path):
        return ""
    d = os.path.dirname(state_path) or "."
    os.makedirs(d, mode=0o700, exist_ok=True)
    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    bak_path = os.path.join(d, f"cn-dashboards-backup-{ts}.json")
    shutil.copy2(state_path, bak_path)
    try:
        os.chmod(bak_path, 0o600)
    except Exception:
        pass
    return bak_path

def restore_state_backup(bak_path):
    if not bak_path or not os.path.isfile(bak_path):
        return False
    d = os.path.dirname(state_path)
    if d:
        os.makedirs(d, mode=0o700, exist_ok=True)
    shutil.copy2(bak_path, state_path)
    try:
        os.chmod(state_path, 0o600)
    except Exception:
        pass
    return True

def find_latest_backup():
    d = os.path.dirname(state_path) or "."
    if not os.path.isdir(d):
        return ""
    cands = sorted(
        [os.path.join(d, fn) for fn in os.listdir(d) if fn.startswith("cn-dashboards-backup-") and fn.endswith(".json")],
        reverse=True,
    )
    return cands[0] if cands else ""

def probe_registry_hint():
    reg_script = os.path.join(script_dir, "registry-check.sh")
    if not os.path.isfile(reg_script):
        return None
    cmd = ["sh", reg_script, "--check", "--json"]
    if registry_cfg:
        cmd.extend(["--config", registry_cfg])
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        if proc.stdout.strip():
            return json.loads(proc.stdout.strip().splitlines()[-1])
    except Exception:
        pass
    return None

MAX_TAR_MEMBERS = 500
MAX_MEMBER_BYTES = 5 * 1024 * 1024
MAX_TOTAL_BYTES = 20 * 1024 * 1024

def validate_safe_tar_name(name):
    if not name or "\x00" in name:
        return False, "压缩包条目包含空路径或 NUL 字符"
    norm = name.replace("\\", "/")
    if norm.startswith("/"):
        return False, f"安全拦截：压缩包包含绝对路径 ({name})"
    if re.match(r"^[A-Za-z]:", norm):
        return False, f"安全拦截：压缩包包含盘符绝对路径 ({name})"
    parts = [p for p in norm.split("/") if p != ""]
    if any(p == ".." for p in parts):
        return False, f"安全拦截：压缩包包含路径穿越 ({name})"
    return True, ""

def collect_dashboards_from_tar_obj(tf):
    dashboards = []
    members = tf.getmembers()
    if len(members) > MAX_TAR_MEMBERS:
        raise ValueError(f"压缩包文件数量超限（{len(members)} > {MAX_TAR_MEMBERS}），疑似异常包")
    total_size = 0
    for member in members:
        ok_name, err_msg = validate_safe_tar_name(member.name)
        if not ok_name:
            raise ValueError(err_msg)
        if member.issym() or member.islnk():
            raise ValueError(f"安全拦截：压缩包禁止包含符号链接或硬链接 ({member.name})")
        if member.isdev() or member.isfifo() or (not member.isfile() and not member.isdir()):
            raise ValueError(f"安全拦截：压缩包包含非法特殊文件 ({member.name})")
        if not member.isfile():
            continue
        if member.size < 0 or member.size > MAX_MEMBER_BYTES:
            raise ValueError(f"压缩包单文件大小超限 ({member.name}: {member.size} bytes)")
        total_size += member.size
        if total_size > MAX_TOTAL_BYTES:
            raise ValueError(f"压缩包总解压大小超限（> {MAX_TOTAL_BYTES} bytes）")
        if not member.name.lower().endswith(".json"):
            continue
        f = tf.extractfile(member)
        if not f:
            continue
        try:
            obj = json.loads(f.read().decode("utf-8", errors="replace"))
            if isinstance(obj, dict) and ("panels" in obj or "rows" in obj) and "title" in obj:
                dashboards.append((os.path.basename(member.name.replace("\\", "/")), obj))
        except Exception:
            continue
    return dashboards

def collect_dashboards_from_local_tarball(tar_path):
    if not os.path.isfile(tar_path):
        raise FileNotFoundError(f"指定的本地离线包不存在: {tar_path}")
    with tarfile.open(tar_path, mode="r:gz") as tf:
        return collect_dashboards_from_tar_obj(tf)

def load_grafana_env():
    gf_url, gf_token = "", ""
    if not os.path.isfile(gf_env_path):
        return gf_url, gf_token
    with open(gf_env_path, "r", encoding="utf-8") as ef:
        for raw_line in ef:
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            v = v.strip().strip('"').strip("'")
            if k == "GRAFANA_URL":
                gf_url = v.rstrip("/")
            elif k == "GRAFANA_TOKEN":
                gf_token = v
    return gf_url, gf_token

def http_json(url, method="GET", headers=None, body=None, timeout=15):
    hdrs = {"User-Agent": "teslamate-onekey-cn-dashboards", "Accept": "application/json"}
    if headers:
        hdrs.update(headers)
    data = json.dumps(body).encode("utf-8") if body is not None else None
    if data is not None:
        hdrs["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, method=method, headers=hdrs)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8", errors="replace"))

def gf_api(gf_url, gf_token, method, path, body=None):
    return http_json(
        gf_url + path,
        method=method,
        headers={"Authorization": f"Bearer {gf_token}"},
        body=body,
        timeout=20,
    )

def fetch_latest_upstream_info():
    # 先查最新 Release，若上游无 Release 则回退查默认分支最新 Commit
    try:
        rel = http_json(f"https://api.github.com/repos/{repo_slug}/releases/latest", timeout=12)
        tag = rel.get("tag_name") or ""
        tarball = rel.get("tarball_url") or f"https://api.github.com/repos/{repo_slug}/tarball/{tag}"
        if tag:
            return {
                "version": tag,
                "published_at": rel.get("published_at") or "",
                "tarball_url": tarball,
                "html_url": rel.get("html_url") or f"https://github.com/{repo_slug}",
            }
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
    # 回退到默认分支最新 commit
    commits = http_json(f"https://api.github.com/repos/{repo_slug}/commits?per_page=1", timeout=12)
    if isinstance(commits, list) and commits:
        sha = str(commits[0].get("sha") or "")[:12]
        cdate = ((commits[0].get("commit") or {}).get("committer") or {}).get("date") or ""
        return {
            "version": f"commit-{sha}",
            "published_at": cdate,
            "tarball_url": f"https://api.github.com/repos/{repo_slug}/tarball/{sha}",
            "html_url": commits[0].get("html_url") or f"https://github.com/{repo_slug}",
        }
    return None

def collect_dashboards_from_dir(dpath):
    dashboards = []
    real_base = os.path.realpath(dpath)
    for root, dirs, files in os.walk(dpath, followlinks=False):
        # 拒绝跟随符号链接目录，防路径穿越
        dirs[:] = [dn for dn in sorted(dirs) if not os.path.islink(os.path.join(root, dn))]
        for fn in sorted(files):
            if not fn.endswith(".json"):
                continue
            full = os.path.join(root, fn)
            if os.path.islink(full):
                raise ValueError(f"安全拦截：导入目录包含符号链接 ({fn})")
            real_full = os.path.realpath(full)
            if not (real_full == real_base or real_full.startswith(real_base + os.sep)):
                raise ValueError(f"安全拦截：文件路径越界 ({fn})")
            try:
                with open(full, "r", encoding="utf-8") as f:
                    obj = json.load(f)
                if isinstance(obj, dict) and ("panels" in obj or "rows" in obj) and "title" in obj:
                    dashboards.append((fn, obj))
            except Exception:
                continue
    return dashboards

def collect_dashboards_from_tarball(tarball_url):
    req = urllib.request.Request(tarball_url, headers={"User-Agent": "teslamate-onekey-cn-dashboards"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        raw_bytes = resp.read()
    with tarfile.open(fileobj=io.BytesIO(raw_bytes), mode="r:gz") as tf:
        return collect_dashboards_from_tar_obj(tf)

def rewrite_datasource_uid(obj, ds_uid):
    if isinstance(obj, dict):
        ds = obj.get("datasource")
        if isinstance(ds, dict) and ds.get("type") in ("postgres", "grafana-postgresql-datasource"):
            ds["uid"] = ds_uid
        elif isinstance(ds, str) and ("teslamate" in ds.lower() or "postgres" in ds.lower() or ds.startswith("${DS_")):
            obj["datasource"] = {"type": "postgres", "uid": ds_uid}
        for k, v in list(obj.items()):
            if k != "datasource":
                rewrite_datasource_uid(v, ds_uid)
    elif isinstance(obj, list):
        for it in obj:
            rewrite_datasource_uid(it, ds_uid)

def ensure_folder(gf_url, gf_token):
    try:
        folders = gf_api(gf_url, gf_token, "GET", "/api/folders")
        for f in folders:
            if f.get("title") == FOLDER_TITLE:
                return f.get("uid") or ""
        created = gf_api(gf_url, gf_token, "POST", "/api/folders", {"title": FOLDER_TITLE})
        return created.get("uid") or ""
    except Exception:
        return ""

def find_pg_datasource_uid(gf_url, gf_token):
    ds_list = gf_api(gf_url, gf_token, "GET", "/api/datasources")
    for ds in ds_list:
        if ds.get("type") in ("postgres", "grafana-postgresql-datasource"):
            if "teslamate" in str(ds.get("name", "")).lower():
                return ds.get("uid")
    for ds in ds_list:
        if ds.get("type") in ("postgres", "grafana-postgresql-datasource"):
            return ds.get("uid")
    return None

def do_import(source_override="", tarball_override="", is_reimport=False):
    gf_url, gf_token = load_grafana_env()
    if not gf_url or not gf_token:
        out({"ok": False, "error": f"{gf_env_path} 缺少 GRAFANA_URL 或 GRAFANA_TOKEN"})

    ver_label = "local"
    dashboards = []
    offline_mode = bool(source_override or tarball_override)
    if tarball_override:
        try:
            dashboards = collect_dashboards_from_local_tarball(tarball_override)
        except FileNotFoundError as e:
            out({"ok": False, "offline": True, "error": str(e)})
        except ValueError as e:
            out({"ok": False, "offline": True, "error": str(e)})
        except Exception as e:
            out({"ok": False, "offline": True, "error": f"离线压缩包校验失败（请确认是合法的 .tar.gz）：{type(e).__name__}"})
        ver_label = "offline:" + os.path.basename(tarball_override)
    elif source_override:
        if not os.path.isdir(source_override):
            out({"ok": False, "offline": True, "error": f"指定的本地仪表盘目录不存在: {source_override}"})
        try:
            dashboards = collect_dashboards_from_dir(source_override)
        except ValueError as e:
            out({"ok": False, "offline": True, "error": str(e)})
        ver_label = "local:" + os.path.basename(source_override.rstrip("/\\"))
    else:
        try:
            up = fetch_latest_upstream_info()
            if not up:
                out({"ok": False, "error": f"无法从上游仓库 {repo_slug} 获取版本信息"})
            ver_label = up["version"]
            dashboards = collect_dashboards_from_tarball(up["tarball_url"])
        except Exception as e:
            hint = probe_registry_hint()
            err_obj = {
                "ok": False,
                "error": f"拉取上游仓库 {repo_slug} 失败：{type(e).__name__}（如网络受限，可先手动下载后通过 --source-tarball 或 --source-dir 离线导入）",
            }
            if hint is not None:
                err_obj["registry_check"] = hint
            out(err_obj)

    if not dashboards:
        out({"ok": False, "offline": offline_mode, "error": "未在上游包或指定本地源中发现合法的 Grafana 仪表盘 JSON 文件"})

    # 导入前先备份现有状态文件（权限 600），便于失败自动回滚或 --rollback
    backup_path = ""
    try:
        backup_path = create_state_backup()
    except Exception as e:
        out({"ok": False, "offline": offline_mode, "error": f"创建导入前备份失败，已中止导入：{type(e).__name__}"})

    try:
        ds_uid = find_pg_datasource_uid(gf_url, gf_token)
    except urllib.error.HTTPError as e:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": f"读取 Grafana 数据源失败（HTTP {e.code}），请检查 GRAFANA_TOKEN 权限",
        })
    except Exception as e:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": f"无法连接 Grafana ({gf_url})：{type(e).__name__}",
        })

    if not ds_uid:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": "未在 Grafana 中找到 PostgreSQL 数据源，无法导入中文仪表盘包",
        })

    folder_uid = ensure_folder(gf_url, gf_token)
    imported_uids = []
    failed = []
    for fname, dash in dashboards:
        dash = json.loads(json.dumps(dash))
        dash["id"] = None
        tags = dash.get("tags")
        if not isinstance(tags, list):
            tags = []
        if PACK_TAG not in tags:
            tags.append(PACK_TAG)
        dash["tags"] = tags
        rewrite_datasource_uid(dash, ds_uid)
        payload = {
            "dashboard": dash,
            "overwrite": True,
            "message": f"Imported from {repo_slug} ({ver_label}) via teslamate-onekey",
        }
        if folder_uid:
            payload["folderUid"] = folder_uid
        try:
            res = gf_api(gf_url, gf_token, "POST", "/api/dashboards/db", payload)
            uid = res.get("uid") or dash.get("uid") or fname
            imported_uids.append(uid)
        except Exception as e:
            failed.append(f"{fname}({type(e).__name__})")

    if not imported_uids:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": "所有仪表盘导入均失败，已回滚原状态，请确认 GRAFANA_TOKEN 具有 Editor 权限：" + ", ".join(failed[:5]),
        })

    st = {
        "installed": True,
        "installed_version": ver_label,
        "imported_count": len(imported_uids),
        "imported_uids": imported_uids,
        "last_imported_at": now,
        "repo": repo_slug,
        "folder_title": FOLDER_TITLE,
        "offline_import": offline_mode,
        "last_backup_file": backup_path,
    }
    try:
        save_state(st)
    except Exception as e:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": f"写入状态文件失败，已尝试回滚：{type(e).__name__}",
        })

    action_label = "升级后核对重导" if is_reimport else ("中文仪表盘包离线导入" if offline_mode else "中文仪表盘包一键导入")
    msg = f"{action_label}完成！已导入 {len(imported_uids)} 个仪表盘（版本 {ver_label}，出处 wjsall / AGPL-3.0）"
    if failed:
        msg += f"；{len(failed)} 个跳过/失败"
    out({
        "ok": True,
        "offline": offline_mode,
        "backup_file": backup_path,
        "rolled_back": False,
        "state": st,
        "failed_count": len(failed),
        "message": msg,
    })

if action == "status":
    st = load_state()
    gf_url, gf_token = load_grafana_env()
    live_count = "未知"
    if gf_url and gf_token:
        try:
            found = gf_api(gf_url, gf_token, "GET", f"/api/search?type=dash-db&tag={PACK_TAG}")
            if isinstance(found, list):
                live_count = len(found)
        except Exception:
            live_count = "未知"
    out({
        "ok": True,
        "configured": bool(gf_url and gf_token),
        "state": st,
        "live_dashboard_count": live_count,
    })

elif action == "check_update":
    st = load_state()
    try:
        up = fetch_latest_upstream_info()
    except Exception as e:
        out({
            "ok": False,
            "state": st,
            "error": f"检查上游仓库 {repo_slug} 更新失败：{type(e).__name__}（请检查网络或代理设置）",
        })
    if not up:
        out({"ok": False, "state": st, "error": f"未能从 {repo_slug} 获取最新版本信息"})
    cur = st.get("installed_version") or "未导入"
    latest = up["version"]
    has_update = (cur != latest)
    # 同步最新检查元数据到 600 状态文件，供 A4 告警引擎只读感知中文包新版
    try:
        st["latest_version"] = latest
        st["has_update"] = has_update
        st["last_checked_at"] = now
        save_state(st)
    except Exception:
        pass
    msg = f"发现新版本 {latest}（当前：{cur}），可点击一键导入/更新。" if has_update else f"当前已是最新版本（{cur}）。"
    out({
        "ok": True,
        "state": st,
        "current_version": cur,
        "latest_version": latest,
        "published_at": up.get("published_at") or "未知",
        "html_url": up.get("html_url") or f"https://github.com/{repo_slug}",
        "has_update": has_update,
        "message": msg,
    })

elif action == "import":
    do_import(source_override=source_dir, tarball_override=source_tarball, is_reimport=False)

elif action == "rollback":
    target_bak = backup_file or find_latest_backup()
    if not target_bak or not os.path.isfile(target_bak):
        out({"ok": False, "error": "未找到可回滚的中文仪表盘状态备份文件"})
    ok_rb = restore_state_backup(target_bak)
    if not ok_rb:
        out({"ok": False, "error": f"回滚失败：{target_bak}"})
    out({
        "ok": True,
        "rolled_back": True,
        "backup_file": target_bak,
        "state": load_state(),
        "message": f"已从备份 {os.path.basename(target_bak)} 回滚中文仪表盘状态（权限 600）",
    })

elif action == "verify_reimport":
    st = load_state()
    if not st.get("installed"):
        out({
            "ok": True,
            "skipped": True,
            "reimported": False,
            "message": "此前尚未导入过 wjsall 中文仪表盘包，升级后核对已跳过。",
        })
    gf_url, gf_token = load_grafana_env()
    if not gf_url or not gf_token:
        out({"ok": False, "error": f"缺少 {gf_env_path}，无法在升级后核对重导中文仪表盘包"})
    expected_uids = set(st.get("imported_uids") or [])
    try:
        live = gf_api(gf_url, gf_token, "GET", f"/api/search?type=dash-db&tag={PACK_TAG}")
        live_uids = {d.get("uid") for d in live if isinstance(d, dict) and d.get("uid")}
    except Exception as e:
        out({"ok": False, "error": f"升级后核对 Grafana 仪表盘失败：{type(e).__name__}"})

    missing = sorted(expected_uids - live_uids)
    if not missing and len(live_uids) >= len(expected_uids) and len(expected_uids) > 0:
        out({
            "ok": True,
            "skipped": False,
            "reimported": False,
            "live_count": len(live_uids),
            "message": f"升级后核对通过：全部 {len(live_uids)} 个 wjsall 中文仪表盘完好无缺失，无需重导。",
        })
    # 有缺失则自动重导
    do_import(source_override=source_dir, tarball_override=source_tarball, is_reimport=True)

else:
    out({"ok": False, "error": f"不支持的操作: {action}"})
PYEOF
