#!/bin/sh
# TeslaMate 仪表盘包管理器：多包导入 / 预览 / 冲突防护 / 卸载 / 更新检查 / 升级后核对重导
#
# 上游出处与开源许可声明：
# - 默认仓库 wjsall/teslamate-chinese-dashboards：wjsall 维护的 TeslaMate 中文仪表盘包
#   （含峰谷电价等社区增强图表），许可证 AGPL-3.0-or-later，署名/标签/文件夹保持历史口径。
# - 用户改填其它 owner/repo 时，署名、标签、文件夹按该仓库 owner 动态生成，
#   许可证以原仓库为准，不冒充默认仓库的作者与许可证。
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
AUTO_ZH="1"
AUTO_ZH_SET="0"
OVERWRITE_CONFLICTS="0"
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
        --preview) ACTION="preview"; shift ;;
        --uninstall) ACTION="uninstall"; shift ;;
        --auto-zh) [ $# -ge 2 ] || emit_err "缺少 --auto-zh"; AUTO_ZH="$2"; AUTO_ZH_SET="1"; shift 2 ;;
        --overwrite-conflicts) [ $# -ge 2 ] || emit_err "缺少 --overwrite-conflicts"; OVERWRITE_CONFLICTS="$2"; shift 2 ;;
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

# 校验仓库名格式（owner/repo），防止 URL 注入；owner/repo 不得为 . 或 ..
if ! printf '%s' "$REPO_SLUG" | grep -Eq '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$'; then
    emit_err "仓库名格式不对：应为 owner/repo（例如 wjsall/teslamate-chinese-dashboards），你填的是「${REPO_SLUG}」"
fi
case "$REPO_SLUG" in
    ./*|../*|*/.|*/..)
        emit_err "仓库名格式不对：owner 和 repo 不能是 . 或 ..，你填的是「${REPO_SLUG}」"
        ;;
esac

# 布尔开关只接受明确取值（大小写不敏感），填错直接报错，不猜
case "$AUTO_ZH" in
    1|0|true|false|yes|no|on|off|True|False|TRUE|FALSE|Yes|No|YES|NO|On|Off|ON|OFF|"") ;;
    *) emit_err "--auto-zh 取值不对：应为 1/0（或 true/false），你填的是「${AUTO_ZH}」" ;;
esac
case "$OVERWRITE_CONFLICTS" in
    1|0|true|false|yes|no|on|off|True|False|TRUE|FALSE|Yes|No|YES|NO|On|Off|ON|OFF|"") ;;
    *) emit_err "--overwrite-conflicts 取值不对：应为 1/0（或 true/false），你填的是「${OVERWRITE_CONFLICTS}」" ;;
esac

PY="$(tm_find_python || true)"
[ -n "$PY" ] || emit_err "依赖缺失：宿主机未安装 python3，无法执行仪表盘包检查或导入"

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

if [ "$ACTION" = "import" ] || [ "$ACTION" = "verify_reimport" ] || [ "$ACTION" = "uninstall" ]; then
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

"$PY" - "$ACTION" "$GRAFANA_ENV" "$STATE_FILE" "$REPO_SLUG" "$SOURCE_DIR" "$SOURCE_TARBALL" "$BACKUP_FILE" "$SCRIPT_DIR" "$REGISTRY_CONFIG" "$AUTO_ZH" "$OVERWRITE_CONFLICTS" "$AUTO_ZH_SET" <<'PYEOF'
import atexit
import datetime
import hashlib
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

action, gf_env_path, state_path, repo_slug, source_dir, source_tarball, backup_file, script_dir, registry_cfg = sys.argv[1:10]
def _parse_bool(value, default):
    v = str(value).strip().lower()
    if v in ("1", "true", "yes", "on"):
        return True
    if v in ("0", "false", "no", "off"):
        return False
    return default

AUTO_ZH = _parse_bool(sys.argv[10] if len(sys.argv) > 10 else "1", True)
OVERWRITE_CONFLICTS = _parse_bool(sys.argv[11] if len(sys.argv) > 11 else "0", False)
AUTO_ZH_SET = (sys.argv[12] if len(sys.argv) > 12 else "0") == "1"
now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")

# 署名动态化：默认仓库保持历史口径逐字不变（兼容已有安装的标签/文件夹/署名）；
# 非默认仓库按 owner 生成署名、标签、文件夹，许可证以原仓库为准，不写 AGPL。
DEFAULT_REPO_SLUG = "wjsall/teslamate-chinese-dashboards"
REPO_SLUG_RE = re.compile(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$")

def valid_repo_slug(slug):
    if not isinstance(slug, str) or not REPO_SLUG_RE.match(slug):
        return False
    owner, repo = slug.split("/", 1)
    return owner not in (".", "..") and repo not in (".", "..")

def pack_identity(slug):
    owner = slug.split("/", 1)[0] if "/" in slug else slug
    is_default = slug.lower() == DEFAULT_REPO_SLUG
    if is_default:
        owner = "wjsall"
        notice = "出处：wjsall 中文仪表盘包（含峰谷电价等增强图表）｜许可证：AGPL-3.0-or-later｜本工具按需本机导入，不分发上游 JSON，不改 TeslaMate 表结构。"
        license_id = "AGPL-3.0-or-later"
    else:
        notice = f"出处：{owner} 仪表盘包（仓库 {slug}）｜许可证以原仓库为准｜本工具按需本机导入，不分发上游 JSON，不改 TeslaMate 表结构。"
        license_id = "以原仓库为准"
    # 标签里只留小写字母/数字/连字符，其余字符（._ 等）替换为连字符并去掉首尾连字符
    tag_owner = re.sub(r"[^a-z0-9-]+", "-", owner.lower()).strip("-") or "custom"
    return {
        "owner": owner,
        "is_default": is_default,
        "pack_tag": f"teslamate-onekey-{tag_owner}-zh" if is_default else f"teslamate-onekey-{tag_owner}",
        "folder_title": f"TeslaMate 中文仪表盘包 ({owner})" if is_default else f"TeslaMate 仪表盘包 ({owner})",
        "license": license_id,
        "notice": notice,
    }

PACK = pack_identity(repo_slug)
OWNER = PACK["owner"]
IS_DEFAULT_REPO = PACK["is_default"]
PACK_TAG = PACK["pack_tag"]
FOLDER_TITLE = PACK["folder_title"]
LICENSE_NOTICE = PACK["notice"]
LICENSE_ID = PACK["license"]

def set_pack_identity(slug):
    # verify/status/rollback 以状态文件记录的仓库为准时，整体切换当前署名口径
    global repo_slug, PACK, OWNER, IS_DEFAULT_REPO, PACK_TAG, FOLDER_TITLE, LICENSE_NOTICE, LICENSE_ID
    repo_slug = slug
    PACK = pack_identity(slug)
    OWNER = PACK["owner"]
    IS_DEFAULT_REPO = PACK["is_default"]
    PACK_TAG = PACK["pack_tag"]
    FOLDER_TITLE = PACK["folder_title"]
    LICENSE_NOTICE = PACK["notice"]
    LICENSE_ID = PACK["license"]

def _short(text, limit=300):
    text = " ".join(str(text).split())
    return text[:limit] + ("…" if len(text) > limit else "")

def describe_error(e):
    # 把异常翻成人话并透传具体原因，不报 Python 类型名
    if isinstance(e, urllib.error.HTTPError):
        detail = ""
        try:
            raw = e.read(4096).decode("utf-8", errors="replace").strip()
            try:
                body = json.loads(raw)
                if isinstance(body, dict):
                    detail = str(body.get("message") or body.get("error") or "")
            except Exception:
                detail = raw
        except Exception:
            detail = ""
        detail = _short(detail) or _short(e.reason or "")
        return f"HTTP {e.code}：{detail}" if detail else f"HTTP {e.code}"
    if isinstance(e, urllib.error.URLError):
        reason = e.reason
        text = _short(reason)
        if isinstance(reason, socket.gaierror) or "Name or service not known" in text or "Temporary failure in name resolution" in text:
            return f"域名解析失败（{text}），请检查网络、DNS 或代理设置"
        if isinstance(reason, ConnectionRefusedError) or "Connection refused" in text:
            return f"连接被拒绝（{text}），请检查网络/代理，或对方服务是否可达"
        if isinstance(reason, TimeoutError) or "timed out" in text.lower():
            return f"连接超时（{text}），请检查网络或代理设置后重试"
        return f"网络连接失败（{text}）" if text else "网络连接失败（无详细信息）"
    if isinstance(e, tarfile.ReadError):
        return f"压缩包损坏或不是合法的 .tar.gz（{_short(e)}）"
    if isinstance(e, json.JSONDecodeError):
        return f"对方返回的内容不是合法 JSON（{_short(e)}）"
    text = _short(e)
    return text if text else "未知错误（对方未返回详细信息）"

def describe_repo_fetch_error(e):
    if isinstance(e, urllib.error.HTTPError) and e.code == 404:
        return f"仓库 {repo_slug} 不存在或无权访问（{describe_error(e)}），请检查 owner/repo 拼写"
    return describe_error(e)

CAPTURE_OUT = False

class OutExit(Exception):
    def __init__(self, obj):
        super().__init__("out")
        self.obj = obj

def out(obj):
    obj.setdefault("checked_at", now)
    obj.setdefault("attribution", OWNER)
    obj.setdefault("license", LICENSE_ID)
    obj.setdefault("repo", repo_slug)
    obj.setdefault("notice", LICENSE_NOTICE)
    obj.setdefault("pack_tag", PACK_TAG)
    obj.setdefault("folder_title", FOLDER_TITLE)
    if CAPTURE_OUT:
        raise OutExit(obj)
    print(json.dumps(obj, ensure_ascii=False))
    sys.exit(0 if obj.get("ok") else 1)

# ---- 操作互斥锁：导入/卸载/回滚/核对/检查更新串行，防并发写坏状态、互相覆盖 ----
# mkdir 原子锁（兼容无 flock 的精简环境），持锁进程已死或锁超过 2 小时自动清理。
_LOCK_DIR_HELD = ""

def _release_state_lock():
    global _LOCK_DIR_HELD
    if _LOCK_DIR_HELD and os.path.isdir(_LOCK_DIR_HELD):
        shutil.rmtree(_LOCK_DIR_HELD, ignore_errors=True)
    _LOCK_DIR_HELD = ""

def _acquire_state_lock():
    global _LOCK_DIR_HELD
    if _LOCK_DIR_HELD:
        return True
    d = os.path.dirname(state_path) or "."
    try:
        os.makedirs(d, mode=0o700, exist_ok=True)
    except Exception:
        return False
    lock_dir = state_path + ".lock.d"
    for _attempt in range(2):
        try:
            os.mkdir(lock_dir, 0o700)
        except FileExistsError:
            stale = False
            try:
                age = time.time() - os.path.getmtime(lock_dir)
            except Exception:
                age = 0
            pid = ""
            try:
                with open(os.path.join(lock_dir, "pid"), "r", encoding="utf-8") as f:
                    pid = f.read().strip()
            except Exception:
                pid = ""
            if pid.isdigit():
                try:
                    os.kill(int(pid), 0)
                except ProcessLookupError:
                    stale = True
                except Exception:
                    stale = age > 7200
                else:
                    stale = age > 7200
            else:
                stale = age > 60
            if stale:
                shutil.rmtree(lock_dir, ignore_errors=True)
                continue
            return False
        except Exception:
            return False
        try:
            with open(os.path.join(lock_dir, "pid"), "w", encoding="utf-8") as f:
                f.write(str(os.getpid()))
        except Exception:
            pass
        _LOCK_DIR_HELD = lock_dir
        atexit.register(_release_state_lock)
        return True
    return False

def require_state_lock():
    if not _acquire_state_lock():
        out({"ok": False, "lock_busy": True,
             "error": "另一个仪表盘包操作正在进行（导入/卸载/回滚/核对/检查更新），为防状态互相覆盖已拒绝本次操作，请等它完成后再试"})

def _normalize_pack(data):
    data = dict(data)
    data.pop("schema", None)
    data.pop("packages", None)
    slug = data.get("repo")
    ident = pack_identity(slug) if valid_repo_slug(slug) else None
    uids_raw = data.get("imported_uids")
    if isinstance(uids_raw, str):
        uids_raw = [uids_raw] if uids_raw else []
    uids = []
    if isinstance(uids_raw, list):
        for u in uids_raw:
            if isinstance(u, (str, int)) and str(u) and str(u) not in uids:
                uids.append(str(u))
    data["imported_uids"] = uids
    data["installed"] = data.get("installed") is True
    data["imported_count"] = len(uids)
    if not isinstance(data.get("installed_version"), str) or not data["installed_version"]:
        data["installed_version"] = "未导入"
    if not isinstance(data.get("last_imported_at"), str):
        data["last_imported_at"] = ""
    if ident:
        data["attribution"] = ident["owner"]
        for key in ("pack_tag", "folder_title", "license"):
            if not isinstance(data.get(key), str) or not data[key]:
                data[key] = ident[key]
    return data

def _parse_store_doc(data):
    """把状态文档解析成 {schema:2, packages:{...}}；结构不对抛 ValueError，不静默当空。"""
    if not isinstance(data, dict):
        raise ValueError("状态文件顶层不是 JSON 对象")
    schema = data.get("schema")
    if schema is not None:
        try:
            schema_int = int(schema)
        except Exception:
            raise ValueError(f"状态文件 schema 不是数字（{schema!r}）")
        if schema_int > 2:
            raise ValueError(f"状态文件 schema={schema_int} 比本工具支持的 2 更新，请先升级工具，不要用旧版覆盖它")
    pkgs_raw = data.get("packages")
    if pkgs_raw is not None:
        if not isinstance(pkgs_raw, dict):
            raise ValueError("状态文件 packages 不是对象")
        clean = {}
        for v in pkgs_raw.values():
            if isinstance(v, dict) and valid_repo_slug(v.get("repo")):
                pack = _normalize_pack(v)
                key = pack["repo"].lower()
                old = clean.get(key)
                # 同一仓库大小写重复记录：保留导入时间新、UID 多的一份，结果确定
                if old is None or (str(pack.get("last_imported_at") or ""), len(pack["imported_uids"])) >= \
                        (str(old.get("last_imported_at") or ""), len(old["imported_uids"])):
                    clean[key] = pack
        if not clean and valid_repo_slug(data.get("repo")) and (data.get("installed") is True or data.get("imported_uids")):
            # packages 为空但顶层镜像还有包（半截写入/手工编辑）：按镜像迁移，不丢
            pack = _normalize_pack(data)
            clean[pack["repo"].lower()] = pack
        return {"schema": 2, "packages": clean}
    if valid_repo_slug(data.get("repo")) and (data.get("installed") is True or data.get("imported_uids")):
        pack = _normalize_pack(data)  # 旧单包格式迁移
        return {"schema": 2, "packages": {pack["repo"].lower(): pack}}
    if not data or valid_repo_slug(data.get("repo")):
        return {"schema": 2, "packages": {}}
    raise ValueError("状态文件结构无法识别（既没有 packages，也不是旧单包记录）")

_STORE_CACHE = None
STATE_LOAD_ERROR = ""
STATE_UNSUPPORTED = False
STATE_RECOVERED = ""
STATE_QUARANTINE = ""

def _atomic_write_json(path, doc, indent=2):
    d = os.path.dirname(path) or "."
    os.makedirs(d, mode=0o700, exist_ok=True)
    tmp = f"{path}.tmp-{os.getpid()}-{time.time_ns()}"
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(doc, f, ensure_ascii=False, indent=indent)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    finally:
        try:
            if os.path.exists(tmp):
                os.remove(tmp)
        except Exception:
            pass
    try:
        dir_fd = os.open(d, os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except Exception:
        pass

def _quarantine_state(raw):
    """损坏状态隔离副本（按内容哈希命名，重复调用不堆文件），返回路径。"""
    global STATE_QUARANTINE
    d = os.path.dirname(state_path) or "."
    try:
        os.makedirs(d, mode=0o700, exist_ok=True)
        digest = hashlib.sha256(raw).hexdigest()[:12]
        path = os.path.join(d, f"cn-dashboards-state-corrupt-{digest}.json")
        if not os.path.exists(path):
            with open(path, "wb") as f:
                f.write(raw)
            os.chmod(path, 0o600)
        STATE_QUARANTINE = path
        return path
    except Exception:
        return ""

def load_store():
    """多包状态 {schema:2, packages:{repo小写:包状态}}，顶层镜像最近包兼容旧读者；旧单包自动迁移。
    损坏时：隔离副本 + 优先从最近可用状态备份自动恢复；无备份则记 STATE_LOAD_ERROR，
    由调用方明说/拒绝，绝不静默当作未导入再覆盖。结果进程内缓存，save 后更新。"""
    global _STORE_CACHE, STATE_LOAD_ERROR, STATE_UNSUPPORTED, STATE_RECOVERED
    if _STORE_CACHE is not None:
        return _STORE_CACHE
    if not os.path.isfile(state_path):
        if os.path.exists(state_path):
            STATE_LOAD_ERROR = f"状态路径 {state_path} 不是普通文件，无法读写仪表盘包记录，请检查该路径"
        _STORE_CACHE = {"schema": 2, "packages": {}}
        return _STORE_CACHE
    try:
        with open(state_path, "rb") as f:
            raw = f.read()
        store = _parse_store_doc(json.loads(raw.decode("utf-8")))
        _STORE_CACHE = store
        return store
    except Exception as e:
        reason = describe_error(e) if not isinstance(e, ValueError) else str(e)
        quarantine = _quarantine_state(raw if "raw" in locals() else b"")
        if "比本工具支持的" in reason:
            STATE_UNSUPPORTED = True
            STATE_LOAD_ERROR = reason + (f"；原文件已隔离副本到 {os.path.basename(quarantine)}" if quarantine else "")
            _STORE_CACHE = {"schema": 2, "packages": {}}
            return _STORE_CACHE
        # 从最近的状态备份自动恢复（备份本身逐个验结构，坏的跳过）
        for bak in _state_backup_files():
            try:
                with open(bak, "r", encoding="utf-8") as f:
                    recovered = _parse_store_doc(json.load(f))
            except Exception:
                continue
            try:
                save_store(recovered)
            except Exception:
                break
            STATE_RECOVERED = (
                f"状态文件损坏（{reason}），已隔离副本到 {os.path.basename(quarantine) if quarantine else '（隔离失败）'}，"
                f"并从备份 {os.path.basename(bak)} 自动恢复了 {len(recovered.get('packages') or {})} 个包的记录")
            return _STORE_CACHE
        STATE_LOAD_ERROR = (
            f"状态文件损坏（{reason}）"
            + (f"，原文件已隔离副本到 {os.path.basename(quarantine)}" if quarantine else "")
            + "，且没有可用的状态备份可恢复")
        _STORE_CACHE = {"schema": 2, "packages": {}}
        return _STORE_CACHE

def require_state_ok(allow_import_rebuild=False):
    load_store()
    if STATE_LOAD_ERROR and not (allow_import_rebuild and not STATE_UNSUPPORTED):
        out({"ok": False, "state_error": STATE_LOAD_ERROR, "state_quarantine": STATE_QUARANTINE,
             "error": STATE_LOAD_ERROR + "。为防覆盖其它包的记录，本次操作已中止；"
                      "可先用回滚恢复状态备份，或重新导入一个包重建记录（隔离副本保留，可手动找回旧记录）"})

def save_store(store, mirror_repo=""):
    global _STORE_CACHE, STATE_LOAD_ERROR
    pkgs = store.get("packages") or {}
    mirror = pkgs.get((mirror_repo or "").lower())
    if mirror is None and pkgs:
        mirror = sorted(pkgs.values(), key=lambda v: str(v.get("last_imported_at") or ""))[-1]
    out_doc = {"schema": 2, "packages": pkgs}
    if isinstance(mirror, dict):
        for k, v in mirror.items():
            out_doc.setdefault(k, v)
    # 顶层告警聚合：任一包有新版，顶层 has_update 就为真（旧告警引擎只读顶层也不会漏报）
    updating = sorted(
        (pk for pk in pkgs.values()
         if pk.get("installed") is True and pk.get("has_update") and pk.get("latest_version")),
        key=lambda v: str(v.get("repo") or "").lower())
    out_doc["has_update"] = bool(updating)
    out_doc["update_packages"] = [
        {"repo": pk.get("repo"), "installed_version": pk.get("installed_version"),
         "latest_version": pk.get("latest_version")} for pk in updating]
    if updating and not (isinstance(mirror, dict) and mirror.get("has_update")):
        out_doc["latest_version"] = updating[0].get("latest_version")
    _atomic_write_json(state_path, out_doc)
    _STORE_CACHE = {"schema": 2, "packages": pkgs}
    STATE_LOAD_ERROR = ""

def empty_pack(slug):
    ident = pack_identity(slug)
    return {"installed": False, "installed_version": "未导入", "imported_count": 0,
            "imported_uids": [], "last_imported_at": "", "repo": slug,
            "attribution": ident["owner"], "pack_tag": ident["pack_tag"],
            "folder_title": ident["folder_title"], "license": ident["license"]}

def load_state(slug=None):
    pkgs = load_store().get("packages") or {}
    slug = slug or repo_slug
    pack = pkgs.get(slug.lower())
    return pack if isinstance(pack, dict) else empty_pack(slug)

def save_state(st):
    store = load_store()
    if valid_repo_slug(st.get("repo")):
        store.setdefault("packages", {})[st["repo"].lower()] = _normalize_pack(st)
    save_store(store, mirror_repo=st.get("repo") or "")

def packages_list():
    return sorted((load_store().get("packages") or {}).values(),
                  key=lambda v: str(v.get("repo") or "").lower())

def _state_backup_files():
    d = os.path.dirname(state_path) or "."
    if not os.path.isdir(d):
        return []
    files = [os.path.join(d, fn) for fn in os.listdir(d)
             if fn.startswith("cn-dashboards-backup-") and fn.endswith(".json")]
    return sorted(files, key=lambda f: (os.path.getmtime(f) if os.path.exists(f) else 0, f), reverse=True)

def create_state_backup():
    if not os.path.isfile(state_path):
        return ""
    # 状态本身已损坏时不把坏文件当备份（隔离副本已保留），免得回滚又恢复坏状态
    try:
        with open(state_path, "r", encoding="utf-8") as f:
            _parse_store_doc(json.load(f))
    except Exception:
        return ""
    d = os.path.dirname(state_path) or "."
    os.makedirs(d, mode=0o700, exist_ok=True)
    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    bak_path = os.path.join(d, f"cn-dashboards-backup-{ts}.json")
    n = 1
    while os.path.exists(bak_path):  # 同秒多次导入不互相覆盖备份
        bak_path = os.path.join(d, f"cn-dashboards-backup-{ts}-{n}.json")
        n += 1
    shutil.copy2(state_path, bak_path)
    try:
        os.chmod(bak_path, 0o600)
    except Exception:
        pass
    return bak_path

def restore_state_backup(bak_path):
    """验结构后原子恢复（旧单包备份顺带迁移 schema2）；坏备份不覆盖现状态。"""
    if not bak_path or not os.path.isfile(bak_path):
        return False
    try:
        with open(bak_path, "r", encoding="utf-8") as f:
            store = _parse_store_doc(json.load(f))
        save_store(store)
        return True
    except Exception:
        return False

def find_latest_backup():
    files = _state_backup_files()
    return files[0] if files else ""

CONTENT_BACKUP_PREFIX = "cn-dashboards-content-backup-"
CONTENT_BACKUP_KEEP = 5

def _content_backup_files():
    d = os.path.dirname(state_path) or "."
    if not os.path.isdir(d):
        return []
    files = [os.path.join(d, fn) for fn in os.listdir(d)
             if fn.startswith(CONTENT_BACKUP_PREFIX) and fn.endswith(".json")]
    return sorted(files, key=lambda f: (os.path.getmtime(f) if os.path.exists(f) else 0, f), reverse=True)

def prune_content_backups():
    for old in _content_backup_files()[CONTENT_BACKUP_KEEP:]:
        try:
            os.remove(old)
        except Exception:
            pass

def backup_existing_dashboards(gf_url, gf_token, dashboards, state_backup_path=""):
    """导入前完整存档将被同 UID 覆盖的现有仪表盘 JSON，返回 (备份路径, 存档数)。
    读取失败（非 404）直接抛错，由调用方中止导入，绝不在无备份时覆盖。"""
    entries = []
    seen = set()
    for _fname, dash in dashboards:
        uid = dash.get("uid") if isinstance(dash, dict) else None
        if not uid or uid in seen:
            continue
        seen.add(uid)
        try:
            detail = gf_api(gf_url, gf_token, "GET", f"/api/dashboards/uid/{urllib.parse.quote(str(uid), safe='')}")
        except urllib.error.HTTPError as e:
            if e.code == 404:
                continue  # 新仪表盘，无现有内容可备份
            raise
        if not (isinstance(detail, dict) and isinstance(detail.get("dashboard"), dict)):
            raise ValueError(f"读取现有仪表盘 {uid} 的响应格式不对，无法确认备份完整")
        entries.append({
            "uid": uid,
            "dashboard": detail["dashboard"],
            "meta": detail.get("meta") or {},
        })
    if not entries and not dashboards:
        return "", 0
    # 即使没有将被覆盖的现有仪表盘也建一份空内容备份：记下配对与新建 UID，
    # 回滚时才能删掉本次新建的，而不是只恢复状态记录留下一堆新仪表盘。
    d = os.path.dirname(state_path) or "."
    os.makedirs(d, mode=0o700, exist_ok=True)
    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    path = os.path.join(d, f"{CONTENT_BACKUP_PREFIX}{ts}.json")
    # 同秒重复导入避免覆盖上一份备份
    n = 1
    while os.path.exists(path):
        path = os.path.join(d, f"{CONTENT_BACKUP_PREFIX}{ts}-{n}.json")
        n += 1
    doc = {
        "type": "cn-dashboards-content-backup",
        "created_at": now,
        "repo": repo_slug,
        # 与同一次导入的状态备份配对，回滚时只恢复配对的那份，不拿别的导入的备份凑数
        "state_backup_file": state_backup_path,
        "preexisting_uids": [e["uid"] for e in entries],
        "dashboards": entries,
    }
    _atomic_write_json(path, doc, indent=None)
    prune_content_backups()
    return path, len(entries)

def finalize_content_backup(path, imported_uids):
    """导入成功后把本次新建的 UID 记进内容备份，回滚时能删掉新建、只恢复原有。"""
    if not path or not os.path.isfile(path):
        return False
    try:
        with open(path, "r", encoding="utf-8") as f:
            doc = json.load(f)
        preexisting = set(doc.get("preexisting_uids") or
                          [e.get("uid") for e in doc.get("dashboards") or [] if isinstance(e, dict)])
        doc["imported_uids"] = list(imported_uids)
        doc["created_uids"] = [u for u in imported_uids if u not in preexisting]
        _atomic_write_json(path, doc, indent=None)
        return True
    except Exception:
        return False

def _content_backup_doc(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            doc = json.load(f)
        return doc if isinstance(doc, dict) and doc.get("type") == "cn-dashboards-content-backup" else None
    except Exception:
        return None

def _backup_file_ts(path):
    m = re.search(r"(\d{8}_\d{6})", os.path.basename(path or ""))
    if not m:
        return None
    try:
        return datetime.datetime.strptime(m.group(1), "%Y%m%d_%H%M%S").timestamp()
    except Exception:
        return None

def find_paired_content_backup(state_bak):
    """找与状态备份同一次导入的内容备份：优先配对字段，旧备份按文件名时间接近（<=5 分钟）配。"""
    if not state_bak:
        return ""
    legacy = []
    state_ts = _backup_file_ts(state_bak)
    for path in _content_backup_files():
        doc = _content_backup_doc(path)
        if not doc:
            continue
        paired = doc.get("state_backup_file") or ""
        if paired and os.path.basename(paired) == os.path.basename(state_bak):
            return path
        if not paired and state_ts is not None:
            ts = _backup_file_ts(path)
            if ts is not None and abs(ts - state_ts) <= 300:
                legacy.append((abs(ts - state_ts), path))
    if legacy:
        return sorted(legacy)[0][1]
    return ""

def restore_content_backup(gf_url, gf_token, path):
    """把内容备份逐个写回 Grafana，返回 (恢复数, 失败列表)。"""
    with open(path, "r", encoding="utf-8") as f:
        doc = json.load(f)
    entries = doc.get("dashboards") if isinstance(doc, dict) else None
    if not isinstance(entries, list):
        raise ValueError("内容备份格式不对：缺少 dashboards 列表")
    restored, failed = 0, []
    for entry in entries:
        dash = entry.get("dashboard") if isinstance(entry, dict) else None
        if not isinstance(dash, dict):
            failed.append(f"{entry.get('uid') if isinstance(entry, dict) else '?'}：备份内容损坏")
            continue
        dash = json.loads(json.dumps(dash))
        dash["id"] = None
        payload = {"dashboard": dash, "overwrite": True,
                   "message": "teslamate-onekey restore pre-import backup"}
        meta = entry.get("meta") or {}
        if meta.get("folderUid"):
            payload["folderUid"] = meta["folderUid"]
        elif meta.get("folderId") is not None:
            payload["folderId"] = meta["folderId"]
        try:
            gf_api(gf_url, gf_token, "POST", "/api/dashboards/db", payload)
            restored += 1
        except Exception as e:
            failed.append(f"{entry.get('uid') or dash.get('uid')}：{describe_error(e)}")
    return restored, failed

def is_content_backup(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            doc = json.load(f)
        return isinstance(doc, dict) and doc.get("type") == "cn-dashboards-content-backup"
    except Exception:
        return False

def run_zh_reapply():
    """导入成功后自动重刷标题汉化，返回结果 dict；失败也返回 dict 不抛错。"""
    script = os.path.join(script_dir, "zh-pack", "apply-zh.sh")
    if not os.path.isfile(script):
        return {"ok": False, "error": "未找到汉化脚本 zh-pack/apply-zh.sh"}
    try:
        proc = subprocess.run(
            ["sh", script, "--config", gf_env_path, "--json"],
            capture_output=True, text=True, timeout=600,
        )
    except Exception as e:
        return {"ok": False, "error": describe_error(e)}
    for line in reversed((proc.stdout or "").strip().splitlines()):
        try:
            res = json.loads(line)
        except Exception:
            continue
        if isinstance(res, dict) and "already_zh" in res:
            return res
        if isinstance(res, dict) and res.get("error"):
            return {"ok": False, "error": str(res["error"])}
    detail = _short(proc.stderr or proc.stdout or "")
    return {"ok": False, "error": detail or f"汉化脚本退出码 {proc.returncode}，无结果输出"}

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

# 官方原版仓库（teslamate-org/teslamate）是完整源码仓，成员数远超仪表盘包；
# 上限放到 5000 防误拦，真正的导入面由 MAX_JSON_FILES + 单文件/总大小上限守住。
MAX_TAR_MEMBERS = 5000
MAX_JSON_FILES = 500
MAX_MEMBER_BYTES = 10 * 1024 * 1024
MAX_TOTAL_BYTES = 64 * 1024 * 1024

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
    stats = {"json_files": 0, "invalid_json": 0}
    members = tf.getmembers()
    if len(members) > MAX_TAR_MEMBERS:
        raise ValueError(f"压缩包文件数量超限（{len(members)} > {MAX_TAR_MEMBERS}），疑似异常包")
    total_size = 0
    for member in members:
        ok_name, err_msg = validate_safe_tar_name(member.name)
        if not ok_name:
            raise ValueError(err_msg)
        is_json = member.name.lower().endswith(".json")
        if member.isdev() or member.isfifo():
            raise ValueError(f"安全拦截：压缩包包含非法特殊文件 ({member.name})")
        if member.issym() or member.islnk():
            # 脚本从不落盘解压、只内存读 .json：非 JSON 链接（如源码仓的文档链接）跳过不误拦；
            # 仪表盘 JSON 本身是链接则拒绝，防链接指向包外内容被当仪表盘导入。
            if is_json:
                raise ValueError(f"安全拦截：压缩包内仪表盘 JSON 禁止为符号链接或硬链接 ({member.name})")
            continue
        if not member.isfile() and not member.isdir():
            raise ValueError(f"安全拦截：压缩包包含非法特殊文件 ({member.name})")
        if not member.isfile():
            continue
        # 只导入 .json 仪表盘：图片/媒体等非导入文件（如 screenshots/*.gif 动辄几十 MB）
        # 跳过且不计入大小上限，否则正常仓库会被误拦；路径安全校验上面已对全部条目做过。
        if not is_json:
            continue
        if stats["json_files"] >= MAX_JSON_FILES:
            raise ValueError(f"压缩包内 JSON 文件数量超限（> {MAX_JSON_FILES}），疑似异常包，已中止")
        if member.size < 0 or member.size > MAX_MEMBER_BYTES:
            raise ValueError(f"压缩包内仪表盘 JSON 单文件大小超限 ({member.name}: {member.size} bytes)")
        total_size += member.size
        if total_size > MAX_TOTAL_BYTES:
            raise ValueError(f"压缩包内仪表盘 JSON 总大小超限（> {MAX_TOTAL_BYTES} bytes）")
        stats["json_files"] += 1
        f = tf.extractfile(member)
        if not f:
            stats["invalid_json"] += 1
            continue
        try:
            obj = json.loads(f.read().decode("utf-8", errors="replace"))
            if isinstance(obj, dict) and ("panels" in obj or "rows" in obj) and "title" in obj:
                dashboards.append((os.path.basename(member.name.replace("\\", "/")), obj))
            else:
                stats["invalid_json"] += 1
        except Exception:
            stats["invalid_json"] += 1
            continue
    return dashboards, stats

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
    stats = {"json_files": 0, "invalid_json": 0}
    real_base = os.path.realpath(dpath)
    for root, dirs, files in os.walk(dpath, followlinks=False):
        # 拒绝跟随符号链接目录，防路径穿越
        dirs[:] = [dn for dn in sorted(dirs) if not os.path.islink(os.path.join(root, dn))]
        for fn in sorted(files):
            if not fn.lower().endswith(".json"):
                continue
            full = os.path.join(root, fn)
            if os.path.islink(full):
                raise ValueError(f"安全拦截：导入目录包含符号链接 ({fn})")
            real_full = os.path.realpath(full)
            if not (real_full == real_base or real_full.startswith(real_base + os.sep)):
                raise ValueError(f"安全拦截：文件路径越界 ({fn})")
            if stats["json_files"] >= MAX_JSON_FILES:
                raise ValueError(f"导入目录内 JSON 文件数量超限（> {MAX_JSON_FILES}），疑似异常目录，已中止")
            stats["json_files"] += 1
            try:
                with open(full, "r", encoding="utf-8") as f:
                    obj = json.load(f)
                if isinstance(obj, dict) and ("panels" in obj or "rows" in obj) and "title" in obj:
                    dashboards.append((fn, obj))
                else:
                    stats["invalid_json"] += 1
            except Exception:
                stats["invalid_json"] += 1
                continue
    return dashboards, stats

def no_dashboards_error(source_label, stats):
    if not stats or not stats.get("json_files"):
        return f"{source_label}里一个 .json 文件都没有，没找到可导入的 Grafana 仪表盘，请确认选对了仓库、压缩包或目录"
    return (
        f"{source_label}里有 {stats['json_files']} 个 .json，但都不是合法的 Grafana 仪表盘"
        "（需要同时含 title 和 panels/rows），请确认包结构没变"
    )

def collect_dashboards_from_tarball(tarball_url):
    req = urllib.request.Request(tarball_url, headers={"User-Agent": "teslamate-onekey-cn-dashboards"})
    # 压缩包本体上限 256MB（仓库可含大截图等非导入文件）；分块流式落临时文件再读，
    # 不在内存里攒 chunks + join 双倍缓冲（低内存软路由防 OOM；/tmp 为 tmpfs 时峰值也减半）。
    # 临时文件随上下文关闭自动删除，超限/异常同样清理。
    downloaded = 0
    with tempfile.NamedTemporaryFile(prefix="tm-dash-", suffix=".tar.gz", delete=True) as tmpf:
        with urllib.request.urlopen(req, timeout=60) as resp:
            while True:
                chunk = resp.read(1024 * 1024)
                if not chunk:
                    break
                downloaded += len(chunk)
                if downloaded > 256 * 1024 * 1024:
                    raise ValueError("仓库压缩包超过 256MB，已中止下载（可改用本地目录离线导入）")
                tmpf.write(chunk)
        tmpf.flush()
        tmpf.seek(0)
        with tarfile.open(fileobj=tmpf, mode="r:gz") as tf:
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
    # 返回 (folder_uid, 错误说明)；失败不阻断导入，但要把原因告诉用户，不能静默落到默认位置
    try:
        page = 1
        while page <= 20:
            folders = gf_api(gf_url, gf_token, "GET", f"/api/folders?limit=1000&page={page}")
            if not isinstance(folders, list):
                break
            for f in folders:
                if isinstance(f, dict) and f.get("title") == FOLDER_TITLE:
                    return f.get("uid") or "", ""
            if len(folders) < 1000:
                break
            page += 1
        created = gf_api(gf_url, gf_token, "POST", "/api/folders", {"title": FOLDER_TITLE})
        return created.get("uid") or "", ""
    except Exception as e:
        return "", describe_error(e)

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

def collect_pack(source_override="", tarball_override=""):
    """只收集包内仪表盘（在线/离线），不写 Grafana；预览与导入共用。"""

    ver_label = "local"
    dashboards = []
    stats = {"json_files": 0, "invalid_json": 0}
    offline_mode = bool(source_override or tarball_override)
    if tarball_override:
        source_label = f"离线包 {os.path.basename(tarball_override)}（按仓库 {repo_slug} 署名）"
        try:
            dashboards, stats = collect_dashboards_from_local_tarball(tarball_override)
        except FileNotFoundError:
            out({"ok": False, "offline": True, "error": f"指定的离线包不存在：{tarball_override}，请确认路径没填错"})
        except ValueError as e:
            out({"ok": False, "offline": True, "error": f"{source_label}不合法，已拒绝导入：{describe_error(e)}"})
        except Exception as e:
            out({"ok": False, "offline": True, "error": f"{source_label}读取失败：{describe_error(e)}"})
        ver_label = "offline:" + os.path.basename(tarball_override)
    elif source_override:
        source_label = f"本地目录 {source_override}（按仓库 {repo_slug} 署名）"
        if not os.path.isdir(source_override):
            out({"ok": False, "offline": True, "error": f"指定的本地仪表盘目录不存在：{source_override}，请确认路径没填错"})
        try:
            dashboards, stats = collect_dashboards_from_dir(source_override)
        except ValueError as e:
            out({"ok": False, "offline": True, "error": f"{source_label}不合法，已拒绝导入：{describe_error(e)}"})
        except Exception as e:
            out({"ok": False, "offline": True, "error": f"{source_label}读取失败：{describe_error(e)}"})
        ver_label = "local:" + os.path.basename(source_override.rstrip("/\\"))
    else:
        source_label = f"仓库 {repo_slug} 的仪表盘包"
        try:
            up = fetch_latest_upstream_info()
        except Exception as e:
            hint = probe_registry_hint()
            err_obj = {
                "ok": False,
                "error": f"拉取仓库 {repo_slug} 失败：{describe_repo_fetch_error(e)}（如网络受限，可先手动下载后通过 --source-tarball 或 --source-dir 离线导入）",
            }
            if hint is not None:
                err_obj["registry_check"] = hint
            out(err_obj)
        if not up:
            out({"ok": False, "error": f"仓库 {repo_slug} 里既没有 Release 也没有提交记录，拿不到可导入的版本，请确认仓库填对了"})
        ver_label = up["version"]
        try:
            dashboards, stats = collect_dashboards_from_tarball(up["tarball_url"])
        except ValueError as e:
            out({"ok": False, "error": f"{source_label}（版本 {ver_label}）不合法，已拒绝导入：{describe_error(e)}"})
        except Exception as e:
            hint = probe_registry_hint()
            err_obj = {
                "ok": False,
                "error": f"下载仓库 {repo_slug} 的仪表盘包（版本 {ver_label}）失败：{describe_repo_fetch_error(e)}（如网络受限，可先手动下载后离线导入）",
            }
            if hint is not None:
                err_obj["registry_check"] = hint
            out(err_obj)

    if not dashboards:
        out({"ok": False, "offline": offline_mode, "error": no_dashboards_error(source_label, stats)})
    # 包内同 UID 只保留第一份（后份会静默覆盖前份）；无 UID 的按仓库+文件名+标题
    # 生成确定性 UID，重导是更新同一张而不是每次新建一张堆积。
    seen_uids, deduped, duplicate_uids, generated_uids = set(), [], [], []
    for fname, dash in dashboards:
        dash = dict(dash)
        uid = dash.get("uid")
        if isinstance(uid, int):
            uid = str(uid)
        if not isinstance(uid, str) or not uid:
            seed = f"{repo_slug.lower()}\n{fname}\n{dash.get('title') or ''}"
            uid = "tm-" + hashlib.sha256(seed.encode("utf-8")).hexdigest()[:32]
            generated_uids.append(uid)
        dash["uid"] = uid
        if uid in seen_uids:
            duplicate_uids.append(uid)
            continue
        seen_uids.add(uid)
        deduped.append((fname, dash))
    stats["duplicate_uids"] = duplicate_uids
    stats["generated_uids"] = generated_uids
    return deduped, stats, ver_label, offline_mode, source_label

def live_dashboard_index(gf_url, gf_token):
    """全量现有仪表盘索引（分页拉完，不止前 500 张，免得后面的冲突漏检）。"""
    index = {}
    page = 1
    while page <= 100:
        live = gf_api(gf_url, gf_token, "GET", f"/api/search?type=dash-db&limit=500&page={page}")
        if not isinstance(live, list):
            raise ValueError("Grafana 搜索接口返回格式不对（不是列表）")
        for d in live:
            if isinstance(d, dict) and d.get("uid"):
                index[d["uid"]] = d
        if len(live) < 500:
            return index
        page += 1
    raise ValueError("Grafana 现有仪表盘超过 50000 张，冲突核对超出上限，已中止以免漏检覆盖")

def conflict_info(dashboards):
    """返回 (冲突清单, 核对错误)；本包旧 UID 属更新不算冲突。
    核对不了时错误非空，调用方必须明说/中止，绝不能当作无冲突。"""
    gf_url, gf_token = load_grafana_env()
    if not gf_url or not gf_token:
        return [], f"{gf_env_path} 缺少 GRAFANA_URL 或 GRAFANA_TOKEN"
    try:
        index = live_dashboard_index(gf_url, gf_token)
    except Exception as e:
        return [], describe_error(e)
    own = set(load_state(repo_slug).get("imported_uids") or [])
    other_owner = {}
    for pack in packages_list():
        if str(pack.get("repo") or "").lower() == repo_slug.lower():
            continue
        for uid in pack.get("imported_uids") or []:
            other_owner[uid] = pack.get("repo")
    conflicts, seen = [], set()
    for fname, dash in dashboards:
        uid = dash.get("uid") if isinstance(dash, dict) else None
        if not uid or uid in seen or uid in own or uid not in index:
            continue
        seen.add(uid)
        conflicts.append({"uid": uid, "title": dash.get("title") or fname,
                          "existing_title": index[uid].get("title") or "",
                          "owner_repo": other_owner.get(uid) or "官方/其它现有仪表盘"})
    return conflicts, ""

def do_import(source_override="", tarball_override="", is_reimport=False, missing_count=None):
    gf_url, gf_token = load_grafana_env()
    if not gf_url or not gf_token:
        out({"ok": False, "error": f"{gf_env_path} 缺少 GRAFANA_URL 或 GRAFANA_TOKEN，无法导入仓库 {repo_slug} 的仪表盘包"})
    dashboards, stats, ver_label, offline_mode, source_label = collect_pack(source_override, tarball_override)
    load_store()
    state_error_before = STATE_LOAD_ERROR  # save 后会清标记，文案先留底
    existing_pack = load_state(repo_slug)
    if existing_pack.get("installed"):
        globals()["PACK_TAG"] = existing_pack.get("pack_tag") or PACK_TAG
        globals()["FOLDER_TITLE"] = existing_pack.get("folder_title") or FOLDER_TITLE
    conflicts, conflict_error = conflict_info(dashboards)
    if conflict_error and not OVERWRITE_CONFLICTS:
        # 核对不了冲突就中止：默认策略是跳过冲突，盲目导入等于直接覆盖官方/其它包
        out({"ok": False, "offline": offline_mode, "conflict_unknown": True,
             "error": (f"无法核对仓库 {repo_slug} 的仪表盘与现有仪表盘的 UID 冲突（{conflict_error}），"
                       "已中止导入、未改动任何仪表盘。请确认 Grafana 可达且 Token 有效后重试；"
                       "如确要不核对直接覆盖，请开启高级选项「覆盖冲突项」")})
    skipped_conflicts = []
    if conflicts and not OVERWRITE_CONFLICTS:
        conflict_uids = {c["uid"] for c in conflicts}
        kept = []
        for fname, dash in dashboards:
            if isinstance(dash, dict) and dash.get("uid") in conflict_uids:
                skipped_conflicts.append(fname)
            else:
                kept.append((fname, dash))
        dashboards = kept
        if not dashboards:
            out({"ok": False, "offline": offline_mode, "skipped_conflicts": conflicts,
                 "error": (f"仓库 {repo_slug} 的 {len(conflicts)} 个仪表盘与现有仪表盘同 UID，"
                           "已按默认策略全部跳过、未改动任何现有仪表盘。如确要覆盖，请开启高级选项「覆盖冲突项」后重试")})

    # 导入前先备份现有状态文件（权限 600），便于失败自动回滚或 --rollback
    backup_path = ""
    try:
        backup_path = create_state_backup()
    except Exception as e:
        out({"ok": False, "offline": offline_mode, "error": f"导入仓库 {repo_slug} 前创建状态备份失败，已中止导入（未改动任何仪表盘）：{describe_error(e)}"})

    try:
        ds_uid = find_pg_datasource_uid(gf_url, gf_token)
    except urllib.error.HTTPError as e:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": f"导入仓库 {repo_slug} 前读取 Grafana 数据源失败（{describe_error(e)}），请检查 GRAFANA_TOKEN 权限与 Grafana 状态",
        })
    except Exception as e:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": f"无法连接 Grafana（{gf_url}），仓库 {repo_slug} 的仪表盘包未导入：{describe_error(e)}",
        })

    if not ds_uid:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": f"未在 Grafana 中找到 PostgreSQL 数据源，仓库 {repo_slug} 的仪表盘包无法导入，请先确认 TeslaMate 数据源已配置",
        })

    # 导入前备份将被覆盖的同 UID 仪表盘完整内容；备份失败中止，绝不无备份覆盖
    content_backup_path, content_backup_count = "", 0
    try:
        content_backup_path, content_backup_count = backup_existing_dashboards(
            gf_url, gf_token, dashboards, state_backup_path=backup_path)
    except Exception as e:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "error": f"导入仓库 {repo_slug} 前备份现有仪表盘内容失败，已中止导入（未覆盖任何仪表盘）：{describe_error(e)}",
        })

    folder_uid, folder_error = ensure_folder(gf_url, gf_token)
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
            failed.append(f"{fname}：{describe_error(e)}")

    if not imported_uids:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        content_restored, content_restore_failed = 0, []
        if content_backup_path:
            try:
                content_restored, content_restore_failed = restore_content_backup(gf_url, gf_token, content_backup_path)
            except Exception as e:
                content_restore_failed = [describe_error(e)]
        if backup_path and rolled_back:
            rollback_note = "已回滚到导入前的状态记录"
        elif backup_path:
            rollback_note = f"状态记录回滚未成功，可用备份 {os.path.basename(backup_path)} 手动回滚"
        else:
            rollback_note = "此前没有导入记录，未写入新状态"
        if content_backup_path:
            rollback_note += f"，导入前仪表盘内容已恢复 {content_restored} 个"
            if content_restore_failed:
                rollback_note += f"（{len(content_restore_failed)} 个恢复失败，可用内容备份 {os.path.basename(content_backup_path)} 手动回滚）"
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "content_backup_file": content_backup_path,
            "content_restored": content_restored,
            "rolled_back": rolled_back,
            "failed_count": len(failed),
            "failed": failed,
            "error": (
                f"仓库 {repo_slug} 的 {len(failed)} 个仪表盘全部导入失败，{rollback_note}。"
                "请确认 GRAFANA_TOKEN 具有 Editor 权限。失败原因：" + "；".join(failed[:5])
                + ("；等" if len(failed) > 5 else "")
            ),
        })

    # 同包再次导入合并 UID 记录，不丢上次导入的仪表盘追踪（卸载/核对靠它）
    merged_uids = list(dict.fromkeys(
        list(existing_pack.get("imported_uids") or []) + imported_uids))
    st = {
        "installed": True,
        "installed_version": ver_label,
        "imported_count": len(merged_uids),
        "imported_uids": merged_uids,
        "last_imported_at": now,
        "repo": repo_slug,
        "attribution": OWNER,
        "pack_tag": PACK_TAG,
        "folder_title": FOLDER_TITLE,
        "license": LICENSE_ID,
        "offline_import": offline_mode,
        "auto_zh": AUTO_ZH,
        "last_backup_file": backup_path,
        "last_content_backup_file": content_backup_path,
        "last_content_backup_count": content_backup_count,
    }
    # 保留此前检查到的最新版信息并按本次版本重算，导入旧版/离线版不把更新提示弄丢
    if existing_pack.get("latest_version"):
        st["latest_version"] = existing_pack["latest_version"]
        st["has_update"] = bool(
            not ver_label.startswith(("local:", "offline:"))
            and ver_label != existing_pack["latest_version"])
    try:
        save_state(st)
    except Exception as e:
        rolled_back = restore_state_backup(backup_path) if backup_path else False
        out({
            "ok": False,
            "offline": offline_mode,
            "backup_file": backup_path,
            "rolled_back": rolled_back,
            "imported_count": len(imported_uids),
            "error": (
                f"仓库 {repo_slug} 的 {len(imported_uids)} 个仪表盘已导入 Grafana，但状态记录写入失败"
                f"（{'已回滚旧状态记录' if rolled_back else '旧状态记录未能回滚'}）：{describe_error(e)}。"
                "仪表盘本身可用，下次核对可能不准，建议修复状态文件权限后重新导入一次"
            ),
        })

    finalize_content_backup(content_backup_path, imported_uids)
    action_label = "升级后核对重导" if is_reimport else ("仪表盘包离线导入" if offline_mode else "仪表盘包一键导入")
    if IS_DEFAULT_REPO:
        msg = f"{action_label}完成！已导入 {len(imported_uids)} 个仪表盘（版本 {ver_label}，出处 wjsall / AGPL-3.0）"
    else:
        msg = f"{action_label}完成！已导入 {len(imported_uids)} 个仪表盘（版本 {ver_label}，出处 {OWNER}，仓库 {repo_slug}，许可证以原仓库为准）"
    if is_reimport and missing_count:
        msg += f"；此前缺失 {missing_count} 个，已重导补齐"
    if skipped_conflicts:
        msg += (f"；{len(skipped_conflicts)} 个与现有仪表盘同 UID 已默认跳过（未覆盖官方/其它包），"
                "如需覆盖请开启高级选项后重试")
    if failed:
        msg += f"；{len(failed)} 个跳过/失败：" + "；".join(failed[:3]) + ("；等" if len(failed) > 3 else "")
    # 导入成功后自动重刷标题汉化：重导会把标题覆盖回上游原版，不刷则汉化看着像丢了。
    # 汉化失败不掩盖导入成功，明说并提示手动重刷。
    zh_res = run_zh_reapply() if AUTO_ZH else {"ok": True, "skipped": True}
    if zh_res.get("skipped"):
        msg += "；已按设置跳过自动汉化，标题保持上游原样"
    elif zh_res.get("ok"):
        msg += (
            f"；已自动重刷标题汉化（已汉化 {zh_res.get('already_zh')}/{zh_res.get('total_titles')}，"
            f"更新 {zh_res.get('dashboards_updated')} 个仪表盘）"
        )
    else:
        msg += f"；注意：导入成功，但自动重刷标题汉化失败（{zh_res.get('error') or '未知原因'}），请到「重刷仪表盘汉化」手动刷一次"
    if content_backup_path and content_backup_count:
        msg += f"；导入前 {content_backup_count} 个仪表盘内容已备份（{os.path.basename(content_backup_path)}，保留最近 {CONTENT_BACKUP_KEEP} 份）"
    elif content_backup_path:
        msg += f"；本次新建仪表盘清单已记录（{os.path.basename(content_backup_path)}），回滚可删除新建"
    if conflict_error:
        msg += f"；注意：本次未核对 UID 冲突就按高级选项覆盖导入（核对失败原因：{conflict_error}）"
    if stats.get("duplicate_uids"):
        msg += f"；包内 {len(stats['duplicate_uids'])} 个同 UID 重复仪表盘已只保留第一份"
    if stats.get("generated_uids"):
        msg += f"；{len(stats['generated_uids'])} 个无 UID 仪表盘已生成确定性 UID，重导会更新同一张"
    if STATE_RECOVERED:
        msg += f"；{STATE_RECOVERED}"
    elif state_error_before:
        msg += f"；注意：原状态文件损坏已隔离（{os.path.basename(STATE_QUARANTINE) if STATE_QUARANTINE else '隔离失败'}），本次导入已重建记录，其它包记录需从隔离副本手动找回"
    result = {
        "ok": True,
        "offline": offline_mode,
        "backup_file": backup_path,
        "content_backup_file": content_backup_path,
        "content_backup_count": content_backup_count,
        "zh_reapply": zh_res,
        "rolled_back": False,
        "state": st,
        "failed_count": len(failed),
        "failed": failed,
        "skipped_conflicts": conflicts if skipped_conflicts else [],
        "skipped_conflict_count": len(skipped_conflicts),
        "partial": bool(failed or skipped_conflicts),
        "duplicate_uids": stats.get("duplicate_uids") or [],
        "generated_uid_count": len(stats.get("generated_uids") or []),
        "conflict_check_error": conflict_error,
        "state_recovered": STATE_RECOVERED,
        "state_quarantine": STATE_QUARANTINE,
        "message": msg,
    }
    if missing_count is not None:
        result["missing_count"] = missing_count
    if folder_error:
        result["folder_error"] = folder_error
        result["message"] = msg + f"；注意：文件夹「{FOLDER_TITLE}」查找/创建失败（{folder_error}），仪表盘已导入到 Grafana 默认位置"
    out(result)

if action == "status":
    load_store()
    if STATE_LOAD_ERROR:
        out({"ok": False, "configured": bool(load_grafana_env()[0] and load_grafana_env()[1]),
             "state": empty_pack(repo_slug), "packages": [], "package_count": 0,
             "live_dashboard_count": "未知", "state_error": STATE_LOAD_ERROR,
             "state_quarantine": STATE_QUARANTINE,
             "error": STATE_LOAD_ERROR + "。已装包记录暂时读不到，不要当作未导入；可回滚恢复状态备份，或重新导入重建记录"})
    packs = packages_list()
    st = load_state(repo_slug)
    if not st.get("installed") and packs:
        # 请求的仓库未装时 state 给已装的第一个包（兼容旧前端），packages 给全量
        st = packs[0]
    if st.get("installed") and valid_repo_slug(st.get("repo")):
        set_pack_identity(st["repo"])
        if st.get("pack_tag"):
            globals()["PACK_TAG"] = st["pack_tag"]
        if st.get("folder_title"):
            globals()["FOLDER_TITLE"] = st["folder_title"]
    gf_url, gf_token = load_grafana_env()
    live_index = None  # None=核对不了（未知），{}=Grafana 里确实一张都没有（已知 0）
    if gf_url and gf_token:
        try:
            live_index = live_dashboard_index(gf_url, gf_token)
        except Exception:
            live_index = None
    pack_rows = []
    for pack in packs:
        uids = pack.get("imported_uids") or []
        row = dict(pack)
        row["live_count"] = (sum(1 for u in uids if u in live_index)
                             if live_index is not None else "未知")
        pack_rows.append(row)
    live_count = "未知"
    if live_index is not None:
        live_count = sum(1 for u in (st.get("imported_uids") or []) if u in live_index)
    status_obj = {
        "ok": True,
        "configured": bool(gf_url and gf_token),
        "state": st,
        "packages": pack_rows,
        "package_count": len(pack_rows),
        "live_dashboard_count": live_count,
    }
    if STATE_RECOVERED:
        status_obj["state_recovered"] = STATE_RECOVERED
        status_obj["message"] = STATE_RECOVERED
    out(status_obj)

elif action == "check_update":
    require_state_lock()
    require_state_ok()
    st = load_state()
    try:
        up = fetch_latest_upstream_info()
    except Exception as e:
        out({
            "ok": False,
            "state": st,
            "error": f"检查仓库 {repo_slug} 更新失败：{describe_repo_fetch_error(e)}",
        })
    if not up:
        out({"ok": False, "state": st, "error": f"仓库 {repo_slug} 里既没有 Release 也没有提交记录，拿不到最新版本信息，请确认仓库填对了"})
    cur = st.get("installed_version") or "未导入"
    latest = up["version"]
    # 离线/本地导入的版本标签与上游版本号不可直接比较，不误报有更新（也不点亮告警）
    comparable = bool(st.get("installed")) and not str(cur).startswith(("local:", "offline:", "未导入"))
    has_update = comparable and (cur != latest)
    same_repo = bool(st.get("installed"))
    # 同步最新检查元数据到该包记录，供告警引擎只读感知新版；未装的包不写
    if same_repo:
        try:
            st["latest_version"] = latest
            st["has_update"] = has_update
            st["last_checked_at"] = now
            save_state(st)
        except Exception:
            pass
    if not same_repo:
        others = [pk.get("repo") for pk in packages_list()]
        msg = f"仓库 {repo_slug} 最新版本 {latest}，尚未导入。"
        if others:
            msg += f"已装的包（{'、'.join(others)}）不会受影响，新包将与它们共存。"
    elif not comparable:
        msg = (f"仓库 {repo_slug} 最新版本 {latest}，当前为离线/本地导入（{cur}），"
               "版本不可直接比较，未标记为有更新；如需更新到上游最新版请重新导入。")
    elif IS_DEFAULT_REPO:
        msg = f"发现新版本 {latest}（当前：{cur}），可点击一键导入/更新。" if has_update else f"当前已是最新版本（{cur}）。"
    else:
        msg = (
            f"仓库 {repo_slug} 发现新版本 {latest}（当前：{cur}），可点击一键导入/更新。"
            if has_update else f"仓库 {repo_slug} 当前已是最新版本（{cur}）。"
        )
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

elif action == "preview":
    dashboards, stats, ver_label, offline_mode, source_label = collect_pack(source_dir, source_tarball)
    load_store()
    conflicts, conflict_error = conflict_info(dashboards)
    conflict_uids = {c["uid"] for c in conflicts}
    own = set(load_state(repo_slug).get("imported_uids") or [])
    items = []
    for fname, dash in dashboards:
        uid = dash.get("uid") if isinstance(dash, dict) else None
        items.append({
            "file": fname,
            "uid": uid or "",
            "title": (dash.get("title") if isinstance(dash, dict) else "") or fname,
            "conflict": bool(uid and uid in conflict_uids),
            "is_update": bool(uid and uid in own),
            "uid_generated": uid in (stats.get("generated_uids") or []),
        })
    if conflict_error:
        preview_msg = (f"{source_label}共 {len(items)} 个仪表盘（版本 {ver_label}），"
                       f"但未能核对 UID 冲突（{conflict_error}），不能确认无冲突；"
                       "默认导入会在无法核对时中止，不会盲目覆盖现有仪表盘。")
    else:
        preview_msg = (f"{source_label}共 {len(items)} 个仪表盘（版本 {ver_label}），"
                       + (f"其中 {len(conflicts)} 个与现有仪表盘同 UID，默认导入会跳过它们。"
                          if conflicts else "与现有仪表盘无 UID 冲突。"))
    if stats.get("duplicate_uids"):
        preview_msg += f"包内 {len(stats['duplicate_uids'])} 个同 UID 重复仪表盘导入时只保留第一份。"
    if STATE_LOAD_ERROR:
        preview_msg += f"注意：{STATE_LOAD_ERROR}，本包/其它包的已装记录暂时读不到，冲突标记可能不全。"
    out({
        "ok": True,
        "offline": offline_mode,
        "version": ver_label,
        "dashboard_count": len(items),
        "conflict_count": len(conflicts),
        "conflict_unknown": bool(conflict_error),
        "conflict_error": conflict_error,
        "conflicts": conflicts,
        "dashboards": items,
        "duplicate_uids": stats.get("duplicate_uids") or [],
        "state_error": STATE_LOAD_ERROR,
        "state_recovered": STATE_RECOVERED,
        "message": preview_msg,
    })

elif action == "uninstall":
    require_state_lock()
    require_state_ok()
    pack = load_state(repo_slug)
    if not pack.get("installed"):
        out({"ok": False, "error": f"仓库 {repo_slug} 的仪表盘包尚未导入，没有可卸载的内容"})
    gf_url, gf_token = load_grafana_env()
    if not gf_url or not gf_token:
        out({"ok": False, "error": f"缺少 {gf_env_path} 里的 GRAFANA_URL/GRAFANA_TOKEN，无法卸载仓库 {repo_slug} 的仪表盘包"})
    folder_title = pack.get("folder_title") or FOLDER_TITLE
    pack_tag = pack.get("pack_tag") or PACK_TAG
    # 其它包也登记了的同 UID（高级覆盖后两包共用一张）：只摘本包登记，绝不删仪表盘本身
    other_uids = set()
    other_folder_users = []
    for other in packages_list():
        if str(other.get("repo") or "").lower() == repo_slug.lower():
            continue
        other_uids.update(other.get("imported_uids") or [])
        if other.get("installed") and (other.get("folder_title") or "") == folder_title:
            other_folder_users.append(other.get("repo"))
    deleted, kept, shared, failed = 0, [], [], []
    remaining_uids = []
    for uid in pack.get("imported_uids") or []:
        if uid in other_uids:
            shared.append(uid)
            continue
        try:
            detail = gf_api(gf_url, gf_token, "GET", f"/api/dashboards/uid/{urllib.parse.quote(str(uid), safe='')}")
        except urllib.error.HTTPError as e:
            if e.code == 404:
                continue
            failed.append(f"{uid}：{describe_error(e)}")
            remaining_uids.append(uid)
            continue
        except Exception as e:
            failed.append(f"{uid}：{describe_error(e)}")
            remaining_uids.append(uid)
            continue
        meta = (detail or {}).get("meta") or {}
        dash = (detail or {}).get("dashboard") or {}
        # 只删本包文件夹内或带本包标签的，防误删官方/其它包同 UID 仪表盘
        if meta.get("folderTitle") != folder_title and pack_tag not in (dash.get("tags") or []):
            kept.append(uid)
            remaining_uids.append(uid)
            continue
        try:
            gf_api(gf_url, gf_token, "DELETE", f"/api/dashboards/uid/{urllib.parse.quote(str(uid), safe='')}")
            deleted += 1
        except Exception as e:
            failed.append(f"{uid}：{describe_error(e)}")
            remaining_uids.append(uid)
    # 文件夹只在确认已空、且没有其它包共用时才删一个：Grafana 删文件夹会级联删
    # 文件夹内仪表盘，里面有用户自己的或其它包的都不能碰；核对不了就不删。
    folder_deleted = False
    if not failed and not kept and not other_folder_users:
        try:
            live_index = live_dashboard_index(gf_url, gf_token)
            in_folder = [u for u, d in live_index.items() if d.get("folderTitle") == folder_title]
            if not in_folder:
                all_folders, page = [], 1
                while page <= 20:
                    folders = gf_api(gf_url, gf_token, "GET", f"/api/folders?limit=1000&page={page}")
                    if not isinstance(folders, list):
                        break
                    all_folders.extend(f for f in folders if isinstance(f, dict))
                    if len(folders) < 1000:
                        break
                    page += 1
                target = next((f for f in all_folders
                               if f.get("title") == folder_title and f.get("uid")), None)
                # 有子文件夹时删父文件夹会级联删子文件夹内容，同样不能删
                has_subfolder = bool(target) and any(
                    f.get("parentUid") == target["uid"] for f in all_folders)
                if target and not has_subfolder:
                    gf_api(gf_url, gf_token, "DELETE", f"/api/folders/{target['uid']}")
                    folder_deleted = True
        except Exception:
            folder_deleted = False
    store = load_store()
    if remaining_uids:
        # 有没删掉的就保留包记录（只留剩余 UID），下次还能重试卸载，不留无主仪表盘
        pack = dict(pack)
        pack["imported_uids"] = remaining_uids
        pack["imported_count"] = len(remaining_uids)
        store.setdefault("packages", {})[repo_slug.lower()] = pack
        save_store(store, mirror_repo=repo_slug)
    else:
        store.get("packages", {}).pop(repo_slug.lower(), None)
        save_store(store)
    msg = f"已卸载仓库 {repo_slug} 的仪表盘包：删除 {deleted} 个仪表盘，其它包与官方仪表盘未动"
    if shared:
        msg += f"；{len(shared)} 个与其它包共用同一张仪表盘，已只摘除本包登记、仪表盘保留给其它包"
    if kept:
        msg += f"；{len(kept)} 个不在本包文件夹内已保留（防误删），包记录已保留，可处理后重试卸载"
    if failed:
        msg += f"；{len(failed)} 个删除失败，包记录已保留可重试：" + "；".join(failed[:3])
    if folder_deleted:
        msg += "；空文件夹已删除"
    out({"ok": not failed and not kept, "deleted_count": deleted, "kept_count": len(kept),
         "shared_count": len(shared), "folder_deleted": folder_deleted,
         "failed": failed, "packages": packages_list(), "message": msg})

elif action == "import":
    require_state_lock()
    require_state_ok(allow_import_rebuild=True)
    do_import(source_override=source_dir, tarball_override=source_tarball, is_reimport=False)

elif action == "rollback":
    require_state_lock()
    load_store()  # 状态损坏时回滚正是恢复手段，不拦截；恢复成功会清掉错误标记
    # --backup-file 可指定状态备份或内容备份；内容只恢复与状态备份同一次导入配对的那份，
    # 不拿最新内容备份和任意状态备份凑数。回滚还会删掉那次导入新建的仪表盘。
    content_bak, target_bak = "", ""
    if backup_file:
        if not os.path.isfile(backup_file):
            out({"ok": False, "error": f"指定的回滚备份文件不存在：{backup_file}，当前未做任何改动"})
        if is_content_backup(backup_file):
            content_bak = backup_file
            doc = _content_backup_doc(backup_file) or {}
            paired = doc.get("state_backup_file") or ""
            if paired and os.path.isfile(paired):
                target_bak = paired
            elif paired:
                sibling = os.path.join(os.path.dirname(backup_file), os.path.basename(paired))
                target_bak = sibling if os.path.isfile(sibling) else ""
        else:
            target_bak = backup_file
            content_bak = find_paired_content_backup(target_bak)
    else:
        target_bak = find_latest_backup()
        content_bak = find_paired_content_backup(target_bak) if target_bak else ""
        if not target_bak:
            files = _content_backup_files()
            content_bak = files[0] if files else ""
    if (not target_bak or not os.path.isfile(target_bak)) and not content_bak:
        out({"ok": False, "error": f"未找到可回滚的仪表盘包备份文件（仓库 {repo_slug} 的导入记录未做任何改动）"})
    content_restored, content_failed = 0, []
    created_deleted, created_kept, created_failed = 0, [], []
    if content_bak:
        gf_url, gf_token = load_grafana_env()
        if not gf_url or not gf_token:
            out({"ok": False, "error": f"缺少 {gf_env_path} 里的 GRAFANA_URL/GRAFANA_TOKEN，无法恢复仪表盘内容备份 {os.path.basename(content_bak)}，当前未做改动"})
        doc = _content_backup_doc(content_bak) or {}
        # 先删那次导入新建的（只删仍在本包文件夹/带本包标签的，防误删后来被挪走改名的）
        doc_repo = doc.get("repo") if valid_repo_slug(doc.get("repo")) else repo_slug
        doc_pack = load_state(doc_repo)
        doc_ident = pack_identity(doc_repo)
        doc_folder = doc_pack.get("folder_title") or doc_ident["folder_title"]
        doc_tag = doc_pack.get("pack_tag") or doc_ident["pack_tag"]
        for uid in doc.get("created_uids") or []:
            try:
                detail = gf_api(gf_url, gf_token, "GET", f"/api/dashboards/uid/{urllib.parse.quote(str(uid), safe='')}")
            except urllib.error.HTTPError as e:
                if e.code == 404:
                    continue
                created_failed.append(f"{uid}：{describe_error(e)}")
                continue
            except Exception as e:
                created_failed.append(f"{uid}：{describe_error(e)}")
                continue
            meta = (detail or {}).get("meta") or {}
            dash = (detail or {}).get("dashboard") or {}
            if meta.get("folderTitle") != doc_folder and doc_tag not in (dash.get("tags") or []):
                created_kept.append(uid)
                continue
            try:
                gf_api(gf_url, gf_token, "DELETE", f"/api/dashboards/uid/{urllib.parse.quote(str(uid), safe='')}")
                created_deleted += 1
            except Exception as e:
                created_failed.append(f"{uid}：{describe_error(e)}")
        try:
            content_restored, content_failed = restore_content_backup(gf_url, gf_token, content_bak)
        except Exception as e:
            out({"ok": False, "error": f"恢复仪表盘内容备份 {os.path.basename(content_bak)} 失败，状态记录未改动：{describe_error(e)}"})
    ok_rb = restore_state_backup(target_bak) if target_bak and os.path.isfile(target_bak) else False
    st = load_state()
    if valid_repo_slug(st.get("repo")):
        set_pack_identity(st["repo"])
    parts = []
    if content_bak:
        parts.append(f"已从内容备份 {os.path.basename(content_bak)} 恢复 {content_restored} 个仪表盘")
        if created_deleted:
            parts.append(f"已删除那次导入新建的 {created_deleted} 个仪表盘")
        if created_kept:
            parts.append(f"{len(created_kept)} 个新建仪表盘已不在本包文件夹内，保留未删（防误删）")
        if created_failed:
            parts.append(f"{len(created_failed)} 个新建仪表盘删除失败：" + "；".join(created_failed[:3]))
        if content_failed:
            parts.append(f"{len(content_failed)} 个恢复失败：" + "；".join(content_failed[:3]))
    if ok_rb:
        parts.append(f"已从备份 {os.path.basename(target_bak)} 回滚仪表盘包状态（权限 600）")
        if not content_bak:
            parts.append("未找到与该状态备份配对的内容备份，仅回滚状态记录，仪表盘内容未改动")
    elif content_bak and not target_bak:
        parts.append("配对的状态备份不存在或未指定，仅恢复仪表盘内容，状态记录未改动")
    elif target_bak:
        out({"ok": False, "error": f"回滚失败：状态备份 {os.path.basename(target_bak)} 结构损坏或读不到，当前状态记录未改动"
                                    + (f"（仪表盘内容已恢复 {content_restored} 个）" if content_bak else "")})
    elif not content_bak:
        out({"ok": False, "error": "回滚失败：没有可用的备份文件，当前状态未改动"})
    out({
        "ok": not content_failed and not created_failed,
        "rolled_back": True,
        "backup_file": target_bak,
        "content_backup_file": content_bak,
        "content_restored": content_restored,
        "content_restore_failed": content_failed,
        "created_deleted": created_deleted,
        "created_kept": created_kept,
        "created_delete_failed": created_failed,
        "state": st,
        "message": "；".join(parts),
    })

elif action == "verify_reimport":
    require_state_lock()
    require_state_ok()
    packs = [pk for pk in packages_list() if pk.get("installed")]
    if not packs:
        out({"ok": True, "skipped": True, "reimported": False,
             "message": "此前尚未导入过任何仪表盘包，升级后核对已跳过。"})
    gf_url, gf_token = load_grafana_env()
    if not gf_url or not gf_token:
        out({"ok": False, "error": f"缺少 {gf_env_path} 里的 GRAFANA_URL/GRAFANA_TOKEN，无法核对已装仪表盘包"})
    try:
        live_index = live_dashboard_index(gf_url, gf_token)
    except Exception as e:
        out({"ok": False, "error": f"升级后核对 Grafana 仪表盘失败：{describe_error(e)}"})
    missing_packs = []
    total_live = 0
    for pack in packs:
        expected = set(pack.get("imported_uids") or [])
        live_uids = expected & set(live_index.keys())
        total_live += len(live_uids)
        missing = sorted(expected - live_uids)
        if missing:
            missing_packs.append((pack, missing))
    if not missing_packs:
        names = "、".join(str(pk.get("repo")) for pk in packs)
        out({"ok": True, "skipped": False, "reimported": False, "live_count": total_live,
             "package_count": len(packs),
             "message": f"升级后核对通过：{len(packs)} 个仪表盘包（{names}）共 {total_live} 个仪表盘完好无缺失，无需重导。"})
    # 有缺失逐包重导（全部缺失包都处理，不只第一个）；指定了本地源时只用于第一个缺失包，
    # 其余包明说仍缺失。重导后复核 live，冲突跳过等原因仍缺的如实报告。
    requested_slug = repo_slug
    results, still_missing = [], []
    for idx, (pack, missing) in enumerate(missing_packs):
        pack_repo = pack.get("repo")
        if (source_dir or source_tarball) and idx > 0:
            still_missing.append({"repo": pack_repo, "missing_uids": missing,
                                  "reason": "本次指定了本地源，只用于第一个缺失包"})
            continue
        if valid_repo_slug(pack_repo):
            set_pack_identity(pack_repo)
        saved_auto_zh = AUTO_ZH
        if not AUTO_ZH_SET:
            AUTO_ZH = pack.get("auto_zh") is not False  # 沿用该包导入时的汉化开关
        try:
            CAPTURE_OUT = True
            do_import(source_override=source_dir, tarball_override=source_tarball,
                      is_reimport=True, missing_count=len(missing))
            res = {"ok": True, "message": "重导完成"}
        except OutExit as e:
            res = e.obj
        finally:
            CAPTURE_OUT = False
            AUTO_ZH = saved_auto_zh
        results.append({"repo": pack_repo, "ok": bool(res.get("ok")),
                        "missing_count": len(missing),
                        "message": res.get("message") or res.get("error") or ""})
        if res.get("ok"):
            try:
                live_after = live_dashboard_index(gf_url, gf_token)
                expected = set(load_state(pack_repo).get("imported_uids") or [])
                missing_after = sorted(expected - set(live_after.keys()))
            except Exception:
                missing_after = []
            if missing_after:
                still_missing.append({"repo": pack_repo, "missing_uids": missing_after,
                                      "reason": "重导后复核仍缺失（可能因冲突跳过或上游已删除）"})
        else:
            still_missing.append({"repo": pack_repo, "missing_uids": missing,
                                  "reason": res.get("error") or "重导失败"})
    if valid_repo_slug(requested_slug):
        set_pack_identity(requested_slug)
    ok_all = bool(results) and all(r["ok"] for r in results) and not still_missing
    parts = [f"{r['repo']}：{r['message']}" for r in results]
    for sm in still_missing:
        if not any(r["repo"] == sm["repo"] and not r["ok"] for r in results):
            parts.append(f"{sm['repo']} 仍缺失 {len(sm['missing_uids'])} 个（{sm['reason']}）")
    out({"ok": ok_all, "skipped": False, "reimported": bool(results),
         "package_count": len(packs), "missing_package_count": len(missing_packs),
         "results": results, "still_missing": still_missing,
         "message": "升级后核对重导" + ("完成：" if ok_all else "未全部完成：") + "；".join(parts)})

else:
    out({"ok": False, "error": f"不支持的操作: {action}"})
PYEOF
