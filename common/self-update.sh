#!/bin/sh
# TeslaMate Manager 工具自更新（核心共用逻辑：LuCI / NAS / SSH 三套外壳共用）
# 安全原则：
#   1. 只查官方仓库 louissslx/teslamate-manager 的正式 Release（GitHub API /releases/latest）
#   2. 绝不静默自动更新：--check 只查不装；--apply 无 --confirm YES 在联网前就拦截
#   3. 下载只走 https，包名须含 teslamate 与目标版本；SHA256SUMS 校验不过绝不安装
#   4. 安装前备份配置与旧程序文件（备份失败中止不装）；CLI 包先暂存验顶层目录与
#      包内版本再覆盖，覆盖/核版失败回滚旧 common，绝不报假成功
#   5. 装后核对 common/tm-cli.sh 内版本号 == 目标版，不符报错不报成功
#   6. 经代理访问 GitHub 可能很慢：超时放宽+重试，404/403限流/超时分开说人话

set -eu

# JSON 字符串转义：引号/反斜杠/Tab/CR/LF/退格/换页/其余控制字符全部转义，
# 保证含 Tab、CR、控制字符的报错与更新说明拼出的仍是合法 JSON。
json_escape() {
    _je_s="$1"
    _je_out=""
    _je_tab="$(printf '\t')"
    _je_cr="$(printf '\r')"
    _je_nl='
'
    _je_bs="$(printf '\010')"
    _je_ff="$(printf '\014')"
    while [ -n "$_je_s" ]; do
        _je_rest="${_je_s#?}"
        if [ -n "$_je_rest" ]; then
            _je_ch="${_je_s%"$_je_rest"}"
        else
            _je_ch="$_je_s"
        fi
        # shellcheck disable=SC1003
        case "$_je_ch" in
            '"') _je_out="${_je_out}\\\"" ;;
            '\') _je_out="${_je_out}\\\\" ;;
            "$_je_tab") _je_out="${_je_out}\\t" ;;
            "$_je_cr") _je_out="${_je_out}\\r" ;;
            "$_je_nl") _je_out="${_je_out}\\n" ;;
            "$_je_bs") _je_out="${_je_out}\\b" ;;
            "$_je_ff") _je_out="${_je_out}\\f" ;;
            [[:cntrl:]])
                _je_code="$(printf '%d' "'${_je_ch}" 2>/dev/null || printf '0')"
                _je_out="${_je_out}$(printf '\\u%04x' "$_je_code")"
                ;;
            *) _je_out="${_je_out}${_je_ch}" ;;
        esac
        _je_s="$_je_rest"
    done
    printf '%s' "$_je_out"
}

JSON_OUTPUT=0
TMP_DIR=""
emit_err() {
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"error":"%s"}\n' "$(json_escape "$1")"
    else
        printf '[ERROR] %s\n' "$1" >&2
    fi
    exit 1
}

log_step() {
    printf '[STEP] %s %s\n' "$(date '+%H:%M:%S')" "$1" >&2
}

# 清理临时目录与重执行副本（见下方 re-exec 说明）
cleanup_tmp() {
    if [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
        rm -rf "$TMP_DIR"
    fi
    if [ -n "${TM_SELF_UPDATE_TMP_SCRIPT:-}" ] && [ "$TM_SELF_UPDATE_TMP_SCRIPT" = "$0" ]; then
        rm -f "$TM_SELF_UPDATE_TMP_SCRIPT"
    fi
}
trap cleanup_tmp EXIT

if [ -n "${TM_SELF_UPDATE_ORIG_SCRIPT_DIR:-}" ]; then
    SCRIPT_DIR="$TM_SELF_UPDATE_ORIG_SCRIPT_DIR"
else
    SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
fi

# CLI 自更新会覆盖正在运行的 self-update.sh 本身，shell 边读边执行可能读到新旧
# 拼接内容。故 --apply --confirm YES 时先把自己复制到临时文件再 exec 副本干活；
# 无确认的 --apply 不重执行，解析参数后在联网前直接拦截（见下）。
if [ "${TM_SELF_UPDATE_REEXEC:-}" != "1" ] && [ -f "$0" ]; then
    _su_has_apply=0
    _su_has_confirm=0
    _su_prev=""
    for _su_arg in "$@"; do
        if [ "$_su_prev" = "--confirm" ] && [ "$_su_arg" = "YES" ]; then
            _su_has_confirm=1
        fi
        if [ "$_su_arg" = "--apply" ]; then
            _su_has_apply=1
        fi
        _su_prev="$_su_arg"
    done
    if [ "$_su_has_apply" -eq 1 ] && [ "$_su_has_confirm" -eq 1 ]; then
        _su_tmp_script="$(mktemp "${TMPDIR:-/tmp}/tm_selfupd_script.XXXXXX" 2>/dev/null || true)"
        if [ -z "$_su_tmp_script" ] || ! cp "$0" "$_su_tmp_script" 2>/dev/null; then
            [ -n "$_su_tmp_script" ] && rm -f "$_su_tmp_script"
            printf '[ERROR] %s\n' "无法准备自更新临时副本，已中止，工具未改动" >&2
            exit 1
        fi
        chmod 700 "$_su_tmp_script" 2>/dev/null || true
        TM_SELF_UPDATE_REEXEC=1 \
        TM_SELF_UPDATE_ORIG_SCRIPT_DIR="$SCRIPT_DIR" \
        TM_SELF_UPDATE_TMP_SCRIPT="$_su_tmp_script" \
            exec sh "$_su_tmp_script" "$@"
    fi
fi

# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh" 2>/dev/null || true

TOOL_VERSION="${TM_TOOL_VERSION:-}" # 单一来源 lib.sh；取不到时下方检查会明说版本未知，不写死假版本
REPO="louissslx/teslamate-manager"
API_URL="${TM_SELF_UPDATE_API_URL:-https://api.github.com/repos/${REPO}/releases/latest}"
MODE="check"
CONFIRM=""
PLATFORM="auto"
CURRENT_VERSION=""
BACKUP_ROOT="${TM_SELF_UPDATE_BACKUP_DIR:-/var/backups/teslamate-onekey/self-update}"
INSTALL_DIR="${TM_INSTALL_DIR:-/usr/share/teslamate-onekey}"
CONFIG_PATHS="${TM_SELF_UPDATE_CONFIG_PATHS:-/etc/config/teslamate /etc/teslamate-onekey}"
RETRY_SLEEP="${TM_SELF_UPDATE_RETRY_SLEEP:-5}"
case "$RETRY_SLEEP" in ''|*[!0-9]*) RETRY_SLEEP=5 ;; esac

usage() {
    cat <<'EOF'
用法: self-update.sh [--check | --apply --confirm YES] [选项]

说明:
  检查/更新 TeslaMate Manager 工具本身（不是 TeslaMate 本体）。
  --check 只查不装；--apply 必须加 --confirm YES 才会下载安装。

选项:
  --check                 只检查工具新版（默认）
  --apply                 下载并安装工具新版（需 --confirm YES）
  --confirm YES           手动确认安装
  --platform <类型>       luci（软路由 ipk/apk）| cli（NAS/SSH tar.gz）| auto（默认自动判断）
  --current-version <版>  指定当前工具版本（默认读内置版本号）
  --json                  JSON 输出
  -h, --help              显示帮助
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --check) MODE="check"; shift ;;
        --apply) MODE="apply"; shift ;;
        --confirm) [ $# -ge 2 ] || emit_err "缺少 --confirm 参数值"; CONFIRM="$2"; shift 2 ;;
        --platform) [ $# -ge 2 ] || emit_err "缺少 --platform 参数值"; PLATFORM="$2"; shift 2 ;;
        --current-version) [ $# -ge 2 ] || emit_err "缺少 --current-version 参数值"; CURRENT_VERSION="$2"; shift 2 ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

# 确认拦截顺序：--apply 无确认先拦截，绝不先联网查一圈再说
if [ "$MODE" = "apply" ] && [ "$CONFIRM" != "YES" ]; then
    emit_err "安全拦截：更新工具必须手动确认（--confirm YES），绝不静默自动更新。未联网、工具未改动"
fi

[ -n "$CURRENT_VERSION" ] || CURRENT_VERSION="$TOOL_VERSION"
CURRENT_VERSION="${CURRENT_VERSION#v}"

# 版本号格式：数字点分核心，可带 -后缀（如 0.1.3、0.1.3-beta1）
valid_version() {
    _vv_core="${1%%-*}"
    case "$_vv_core" in
        ''|.*|*.|*..*|*[!0-9.]*) return 1 ;;
    esac
    case "$1" in
        *[!A-Za-z0-9.-]*) return 1 ;;
    esac
    return 0
}
if [ -z "$CURRENT_VERSION" ]; then
    emit_err "当前工具版本未知（lib.sh 未提供 TM_TOOL_VERSION），无法检查更新，未联网、工具未改动"
fi
valid_version "$CURRENT_VERSION" || emit_err "当前版本号格式异常: ${CURRENT_VERSION}"

# 平台判断：有 opkg/apk 视为软路由 LuCI 包，否则 CLI 包
detect_platform() {
    if [ "$PLATFORM" != "auto" ]; then
        printf '%s' "$PLATFORM"; return 0
    fi
    if command -v opkg >/dev/null 2>&1 || command -v apk >/dev/null 2>&1; then
        printf 'luci'
    else
        printf 'cli'
    fi
}
PLATFORM="$(detect_platform)"
case "$PLATFORM" in luci|cli) : ;; *) emit_err "平台参数非法: $PLATFORM（应为 luci 或 cli）" ;; esac

# 版本比较：$1 > $2 返回 0（按点分数字段比较，忽略 v 前缀与 -后缀）
version_gt() {
    a="$(printf '%s' "$1" | sed 's/^v//; s/-.*//')"
    b="$(printf '%s' "$2" | sed 's/^v//; s/-.*//')"
    [ "$a" = "$b" ] && return 1
    awk -v a="$a" -v b="$b" 'BEGIN {
        na = split(a, A, "."); nb = split(b, B, ".");
        n = (na > nb ? na : nb);
        for (i = 1; i <= n; i++) {
            x = (i <= na ? A[i] + 0 : 0); y = (i <= nb ? B[i] + 0 : 0);
            if (x > y) exit 0; if (x < y) exit 1;
        }
        exit 1;
    }'
}

# 去掉控制字符再展示不可信字符串（包名/tag），防终端转义注入
safe_display() {
    printf '%s' "$1" | tr -d '\000-\037\177'
}

to_lower() {
    printf '%s' "$1" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz'
}

# URL 只许 https：拒绝 http/file/ftp 与含空格/控制字符/竖线的地址
validate_https_url() {
    case "$1" in
        https://*) : ;;
        *) return 1 ;;
    esac
    _vu_rest="${1#https://}"
    _vu_host="${_vu_rest%%/*}"
    [ -n "$_vu_host" ] || return 1
    # shellcheck disable=SC1003
    case "$1" in
        *' '*|*'|'*|*'\'*|*'"'*|*\'*|*'<'*|*'>'*|*'^'*|*'`'*|*'{'*|*'}'*|*[[:cntrl:]]*) return 1 ;;
    esac
    return 0
}

# 包名校验：纯文件名（防 ../ 与路径穿越）、含 teslamate、含目标版本（分隔符界定，
# 防 0.1.20 冒充 0.1.2）、扩展名与平台相符
validate_asset_name() {
    _va_name="$1"
    _va_ver="$2"
    [ -n "$_va_name" ] || return 1
    case "$_va_name" in
        */*|*\\*|*..*|.*|*[!A-Za-z0-9._+-]*) return 1 ;;
    esac
    _va_lower="$(to_lower "$_va_name")"
    case "$_va_lower" in
        *teslamate*) : ;;
        *) return 1 ;;
    esac
    case "$_va_name" in
        *[-_]"$_va_ver"[-_.]*) : ;;
        *) return 1 ;;
    esac
    if [ "$PLATFORM" = "cli" ]; then
        case "$_va_lower" in
            *cli*.tar.gz) : ;;
            *) return 1 ;;
        esac
    else
        case "$_va_lower" in
            *.ipk|*.apk) : ;;
            *) return 1 ;;
        esac
    fi
    return 0
}

validate_sums_name() {
    [ -n "$1" ] || return 1
    case "$1" in
        */*|*\\*|*..*|.*|*[!A-Za-z0-9._+-]*) return 1 ;;
    esac
    case "$(to_lower "$1")" in
        sha256sums*) return 0 ;;
        *) return 1 ;;
    esac
}

# ---- HTTP 拉取：保留状态码分类（404 / 403·429限流 / 超时 / 网络 / 其它）----
HTTP_CODE="000"
HTTP_KIND="network"

# http_fetch <url> <dest> <connect_timeout> <max_time> <api_headers:0|1>
http_fetch() {
    _hf_url="$1"
    _hf_dest="$2"
    _hf_connect="$3"
    _hf_max="$4"
    _hf_api="$5"
    HTTP_CODE="000"
    HTTP_KIND="network"
    if ! validate_https_url "$_hf_url"; then
        HTTP_KIND="badurl"
        return 1
    fi
    if command -v curl >/dev/null 2>&1; then
        if [ "$_hf_api" = "1" ]; then
            if _hf_code="$(curl -sSL --proto '=https' --proto-redir '=https' \
                --connect-timeout "$_hf_connect" --max-time "$_hf_max" \
                -H "Accept: application/vnd.github+json" \
                -H "User-Agent: teslamate-manager-self-update" \
                -o "$_hf_dest" -w '%{http_code}' "$_hf_url" 2>/dev/null)"; then
                _hf_rc=0
            else
                _hf_rc=$?
            fi
        else
            if _hf_code="$(curl -sSL --proto '=https' --proto-redir '=https' \
                --connect-timeout "$_hf_connect" --max-time "$_hf_max" \
                -H "User-Agent: teslamate-manager-self-update" \
                -o "$_hf_dest" -w '%{http_code}' "$_hf_url" 2>/dev/null)"; then
                _hf_rc=0
            else
                _hf_rc=$?
            fi
        fi
        case "${_hf_code:-}" in
            [0-9][0-9][0-9]) HTTP_CODE="$_hf_code" ;;
            *) HTTP_CODE="000" ;;
        esac
        if [ "$_hf_rc" -eq 0 ] && [ -s "$_hf_dest" ]; then
            case "$HTTP_CODE" in
                2[0-9][0-9]) HTTP_KIND="ok"; return 0 ;;
            esac
        fi
        case "$HTTP_CODE" in
            404) HTTP_KIND="notfound" ;;
            403|429) HTTP_KIND="ratelimit" ;;
            000)
                if [ "$_hf_rc" -eq 28 ]; then
                    HTTP_KIND="timeout"
                else
                    HTTP_KIND="network"
                fi
                ;;
            *) HTTP_KIND="http" ;;
        esac
        return 1
    elif command -v wget >/dev/null 2>&1; then
        # wget 先校验 scheme（validate_https_url 已做）；支持 -S 时解析状态码
        _hf_err="${_hf_dest}.wgeterr"
        if wget --help 2>&1 | grep -q -- '-S'; then
            if wget -S -q -T "$_hf_max" \
                --header="User-Agent: teslamate-manager-self-update" \
                -O "$_hf_dest" "$_hf_url" 2>"$_hf_err"; then
                _hf_rc=0
            else
                _hf_rc=$?
            fi
            _hf_code="$(tr '\r' '\n' < "$_hf_err" 2>/dev/null | sed -n 's/.*HTTP\/[0-9.]* \([0-9][0-9][0-9]\).*/\1/p' | tail -n 1)"
            case "${_hf_code:-}" in
                [0-9][0-9][0-9]) HTTP_CODE="$_hf_code" ;;
            esac
            rm -f "$_hf_err"
        else
            if wget -q -T "$_hf_max" \
                --header="User-Agent: teslamate-manager-self-update" \
                -O "$_hf_dest" "$_hf_url" 2>/dev/null; then
                _hf_rc=0
            else
                _hf_rc=$?
            fi
        fi
        if [ "$_hf_rc" -eq 0 ] && [ -s "$_hf_dest" ]; then
            [ "$HTTP_CODE" = "000" ] && HTTP_CODE="200"
            HTTP_KIND="ok"
            return 0
        fi
        case "$HTTP_CODE" in
            404) HTTP_KIND="notfound" ;;
            403|429) HTTP_KIND="ratelimit" ;;
            000) HTTP_KIND="network" ;;
            *) HTTP_KIND="http" ;;
        esac
        return 1
    else
        HTTP_KIND="missing"
        return 1
    fi
}

# 带重试拉取：404/限流/地址非法/缺工具不重试；超时/网络/5xx 最多 3 轮
fetch_with_retry() {
    _fr_url="$1"
    _fr_dest="$2"
    _fr_connect="$3"
    _fr_max="$4"
    _fr_api="$5"
    _fr_attempt=1
    while [ "$_fr_attempt" -le 3 ]; do
        if http_fetch "$_fr_url" "$_fr_dest" "$_fr_connect" "$_fr_max" "$_fr_api"; then
            return 0
        fi
        case "$HTTP_KIND" in
            notfound|ratelimit|badurl|missing)
                return 1
                ;;
        esac
        if [ "$_fr_attempt" -lt 3 ]; then
            log_step "连接 GitHub 失败或太慢，${RETRY_SLEEP} 秒后重试（第 ${_fr_attempt}/3 轮）..."
            [ "$RETRY_SLEEP" -gt 0 ] && sleep "$RETRY_SLEEP"
        fi
        _fr_attempt=$((_fr_attempt + 1))
    done
    return 1
}

# HTTP 失败人话（保留状态码分类；$1=动作描述）
http_error_message() {
    case "$HTTP_KIND" in
        notfound)
            printf '%s失败：GitHub 返回 HTTP 404，没找到正式版（可能还没发布或地址失效）。工具未改动' "$1"
            ;;
        ratelimit)
            printf '%s失败：GitHub 返回 HTTP %s，疑似访问太频繁被限流，已停止重试。请稍等一会儿再试，工具未改动' "$1" "$HTTP_CODE"
            ;;
        timeout)
            printf '%s失败：连接 GitHub 超时（网络/代理太慢），已重试3轮。工具未改动，请检查网络/代理后稍后再试' "$1"
            ;;
        badurl)
            printf '%s失败：下载地址不是 https，为安全起见已拒绝。工具未改动' "$1"
            ;;
        missing)
            printf '%s失败：缺少 curl/wget，无法连接 GitHub。工具未改动' "$1"
            ;;
        http)
            printf '%s失败：GitHub 返回 HTTP %s。工具未改动，请稍后再试' "$1" "$HTTP_CODE"
            ;;
        *)
            printf '%s失败：连不上 GitHub（网络/代理问题），已重试3轮。工具未改动，请检查网络/代理后稍后再试' "$1"
            ;;
    esac
}

# 解析 Release JSON：输出 tag|asset_name|asset_url|sums_name|sums_url|alt_name|alt_url
# 挑选即校验：包名含 teslamate 与目标版本、扩展名合平台、链接为 https
parse_release() {
    json_file="$1"
    body_file="$2"
    PY=""
    if command -v python3 >/dev/null 2>&1; then
        PY="python3"
    elif command -v python >/dev/null 2>&1; then
        PY="python"
    fi
    if [ -n "$PY" ]; then
        "$PY" - "$json_file" "$PLATFORM" "$body_file" <<'PYEOF'
import json, re, sys
path, platform, body_file = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    d = json.load(open(path, encoding="utf-8"))
except Exception:
    sys.exit(1)
tag = (d.get("tag_name") or "").strip()
ver = tag[1:] if tag.startswith("v") else tag
body = d.get("body") or ""
with open(body_file, "w", encoding="utf-8") as f:
    f.write(body[:4000])
assets = d.get("assets") or []
def ok_name(name):
    if not name or "/" in name or "\\" in name or ".." in name or name.startswith("."):
        return False
    if not re.fullmatch(r"[A-Za-z0-9._+-]+", name):
        return False
    if "teslamate" not in name.lower():
        return False
    if not ver or not re.search(r"[-_]" + re.escape(ver) + r"[-_.]", name):
        return False
    return True
def pick(pred):
    for a in assets:
        name = a.get("name") or ""
        url = a.get("browser_download_url") or ""
        if pred(name) and url.startswith("https://"):
            return name, url
    return "", ""
if platform == "luci":
    ipk = pick(lambda n: ok_name(n) and n.lower().endswith(".ipk"))
    apk = pick(lambda n: ok_name(n) and n.lower().endswith(".apk"))
    asset_name, asset_url = ipk if ipk[0] else apk
    alt_name, alt_url = apk if ipk[0] else ("", "")
else:
    asset_name, asset_url = pick(
        lambda n: ok_name(n) and "cli" in n.lower() and n.lower().endswith(".tar.gz"))
    alt_name, alt_url = "", ""
sums_name, sums_url = pick(lambda n: n.upper().startswith("SHA256SUMS"))
print("|".join([tag, asset_name, asset_url, sums_name, sums_url, alt_name, alt_url]))
PYEOF
    else
        # 无 python 兜底：按平台分开选包（luci 认 ipk/apk、cli 认 cli tar.gz），
        # 同样核包名含 teslamate 与版本、链接为 https
        tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$json_file" | head -n 1)"
        printf '' > "$body_file"
        _pr_ver="${tag#v}"
        _pr_asset_name=""; _pr_asset_url=""
        _pr_alt_name=""; _pr_alt_url=""
        _pr_sums_name=""; _pr_sums_url=""
        grep -o 'https://[^"]*' "$json_file" > "${json_file}.urls" 2>/dev/null || true
        while IFS= read -r _pr_url || [ -n "$_pr_url" ]; do
            _pr_base="${_pr_url##*/}"
            case "$_pr_base" in
                ''|*..*|*[!A-Za-z0-9._+-]*) continue ;;
            esac
            _pr_lower="$(to_lower "$_pr_base")"
            case "$_pr_lower" in
                sha256sums*)
                    if [ -z "$_pr_sums_url" ]; then
                        _pr_sums_name="$_pr_base"; _pr_sums_url="$_pr_url"
                    fi
                    continue
                    ;;
            esac
            case "$_pr_lower" in *teslamate*) : ;; *) continue ;; esac
            case "$_pr_base" in
                *[-_]"$_pr_ver"[-_.]*) : ;;
                *) continue ;;
            esac
            if [ "$PLATFORM" = "cli" ]; then
                case "$_pr_lower" in
                    *cli*.tar.gz)
                        if [ -z "$_pr_asset_url" ]; then
                            _pr_asset_name="$_pr_base"; _pr_asset_url="$_pr_url"
                        fi
                        ;;
                esac
            else
                case "$_pr_lower" in
                    *.ipk)
                        if [ -z "$_pr_asset_url" ]; then
                            _pr_asset_name="$_pr_base"; _pr_asset_url="$_pr_url"
                        fi
                        ;;
                    *.apk)
                        if [ -z "$_pr_alt_url" ]; then
                            _pr_alt_name="$_pr_base"; _pr_alt_url="$_pr_url"
                        fi
                        ;;
                esac
            fi
        done < "${json_file}.urls"
        rm -f "${json_file}.urls"
        if [ "$PLATFORM" = "luci" ] && [ -z "$_pr_asset_url" ] && [ -n "$_pr_alt_url" ]; then
            _pr_asset_name="$_pr_alt_name"; _pr_asset_url="$_pr_alt_url"
            _pr_alt_name=""; _pr_alt_url=""
        fi
        printf '%s|%s|%s|%s|%s|%s|%s\n' "$tag" "$_pr_asset_name" "$_pr_asset_url" \
            "$_pr_sums_name" "$_pr_sums_url" "$_pr_alt_name" "$_pr_alt_url"
    fi
}

# 读包内工具版本号（装前暂存核对与装后核对共用）：新包读同目录 lib.sh 的
# TM_TOOL_VERSION（单一来源），旧包无此字段时回退读 tm-cli.sh 的 TM_CLI_VERSION。
read_tm_cli_version() {
    [ -f "$1" ] || return 0
    _rtv_lib="$(dirname -- "$1")/lib.sh"
    _rtv_ver=""
    if [ -f "$_rtv_lib" ]; then
        _rtv_ver="$(sed -n 's/^TM_TOOL_VERSION="\([^"]*\)".*/\1/p' "$_rtv_lib" 2>/dev/null | head -n 1)"
    fi
    if [ -z "$_rtv_ver" ]; then
        _rtv_ver="$(sed -n 's/^TM_CLI_VERSION="\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -n 1)"
    fi
    printf '%s' "$_rtv_ver"
}

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tm_selfupd.XXXXXX")"

log_step "正在检查工具更新（当前版本 ${CURRENT_VERSION}，只查官方仓库正式版）..."
if ! fetch_with_retry "$API_URL" "${TMP_DIR}/release.json" 15 120 1; then
    emit_err "$(http_error_message "检查工具更新")"
fi

parsed="$(parse_release "${TMP_DIR}/release.json" "${TMP_DIR}/body.txt" || true)"
[ -n "$parsed" ] || emit_err "GitHub 返回内容无法解析，工具未改动，请稍后再试"
tag="$(printf '%s' "$parsed" | cut -d'|' -f1)"
asset_name="$(printf '%s' "$parsed" | cut -d'|' -f2)"
asset_url="$(printf '%s' "$parsed" | cut -d'|' -f3)"
sums_name="$(printf '%s' "$parsed" | cut -d'|' -f4)"
sums_url="$(printf '%s' "$parsed" | cut -d'|' -f5)"
alt_name="$(printf '%s' "$parsed" | cut -d'|' -f6)"
alt_url="$(printf '%s' "$parsed" | cut -d'|' -f7)"
latest_version="${tag#v}"
[ -n "$latest_version" ] || emit_err "未查到工具正式版版本号，工具未改动"
valid_version "$latest_version" || emit_err "正式版版本号格式异常（$(safe_display "$tag")），为安全起见已拒绝，工具未改动"
# 包名出现即校验（含 ../ 的异常包名在 check 阶段也拒绝，不带到下载阶段）
if [ -n "$asset_name" ] && ! validate_asset_name "$asset_name" "$latest_version"; then
    emit_err "正式版工具包文件名异常（$(safe_display "$asset_name")），为安全起见已拒绝，工具未改动"
fi
if [ -n "$alt_name" ] && ! validate_asset_name "$alt_name" "$latest_version"; then
    emit_err "正式版工具包文件名异常（$(safe_display "$alt_name")），为安全起见已拒绝，工具未改动"
fi
if [ -n "$sums_name" ] && ! validate_sums_name "$sums_name"; then
    emit_err "正式版校验码文件名异常（$(safe_display "$sums_name")），为安全起见已拒绝，工具未改动"
fi
notes="$(cat "${TMP_DIR}/body.txt" 2>/dev/null || true)"

update_available=0
if version_gt "$latest_version" "$CURRENT_VERSION"; then
    update_available=1
fi

if [ "$MODE" = "check" ]; then
    if [ "$update_available" -eq 1 ]; then
        msg="发现工具新版 ${latest_version}（当前 ${CURRENT_VERSION}）。这是小提示，不会自动更新；想更新时点「更新工具」并确认即可。"
    else
        msg="工具已是最新版（${CURRENT_VERSION}）。"
    fi
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"current_version":"%s","latest_version":"%s","update_available":%s,"platform":"%s","asset_name":"%s","release_notes":"%s","message":"%s"}\n' \
            "$(json_escape "$CURRENT_VERSION")" "$(json_escape "$latest_version")" \
            "$([ "$update_available" -eq 1 ] && echo true || echo false)" \
            "$PLATFORM" "$(json_escape "$asset_name")" "$(json_escape "$notes")" "$(json_escape "$msg")"
    else
        printf '%s\n' "$msg"
        if [ "$update_available" -eq 1 ] && [ -n "$notes" ]; then
            printf '\n更新说明：\n%s\n' "$notes"
        fi
    fi
    exit 0
fi

# ---- apply（确认已在联网前拦截过）----
[ "$update_available" -eq 1 ] || emit_err "当前已是最新版（${CURRENT_VERSION}），无需更新"

# 按包管理器选包：apk 系统用 .apk，opkg 系统用 .ipk
if [ "$PLATFORM" = "luci" ]; then
    if command -v apk >/dev/null 2>&1 && ! command -v opkg >/dev/null 2>&1; then
        if [ -n "$alt_name" ]; then
            asset_name="$alt_name"; asset_url="$alt_url"
        fi
        case "$asset_name" in *.apk) : ;; *) emit_err "本机是 apk 包管理器，但正式版里没找到 .apk 包，工具未改动" ;; esac
    elif command -v opkg >/dev/null 2>&1; then
        case "$asset_name" in *.ipk) : ;; *) emit_err "本机是 opkg 包管理器，但正式版里没找到 .ipk 包，工具未改动" ;; esac
    else
        emit_err "本机没找到 opkg/apk 包管理器，无法安装 LuCI 包，工具未改动"
    fi
fi
[ -n "$asset_name" ] && [ -n "$asset_url" ] || emit_err "正式版里没找到适合本机的工具包，工具未改动"
[ -n "$sums_url" ] || emit_err "正式版里没找到校验码文件 SHA256SUMS，为安全起见不安装，工具未改动"
validate_asset_name "$asset_name" "$latest_version" || emit_err "工具包文件名异常（$(safe_display "$asset_name")），为安全起见已拒绝，工具未改动"
validate_https_url "$asset_url" || emit_err "工具包下载地址不是 https，为安全起见已拒绝，工具未改动"
validate_https_url "$sums_url" || emit_err "校验码下载地址不是 https，为安全起见已拒绝，工具未改动"
case "$asset_url" in
    */"$asset_name") : ;;
    *) emit_err "工具包下载地址与包名对不上，为安全起见已拒绝，工具未改动" ;;
esac
if [ -n "$sums_name" ]; then
    case "$sums_url" in
        */"$sums_name") : ;;
        *) emit_err "校验码下载地址与文件名对不上，为安全起见已拒绝，工具未改动" ;;
    esac
fi

# 安装目录与备份根预检（下载前先确认装得进去、备得下来，失败早停）
case "$INSTALL_DIR" in
    /|''|*/../*|*/..|../*|..) emit_err "安装目录异常（${INSTALL_DIR}），为安全起见已中止，工具未改动" ;;
    /*) : ;;
    *) emit_err "安装目录必须是绝对路径（${INSTALL_DIR}），已中止，工具未改动" ;;
esac
case "$BACKUP_ROOT" in
    /|''|*/../*|*/..|../*|..) emit_err "备份目录异常（${BACKUP_ROOT}），为安全起见已中止，工具未改动" ;;
    /*) : ;;
    *) emit_err "备份目录必须是绝对路径（${BACKUP_ROOT}），已中止，工具未改动" ;;
esac
if [ "$PLATFORM" = "cli" ]; then
    # CLI 必须装回现有安装目录：找不到现有 common/tm-cli.sh 说明目录不对，怕装错地方
    [ -f "${INSTALL_DIR}/common/tm-cli.sh" ] || emit_err "安装目录里没找到现有 common/tm-cli.sh（${INSTALL_DIR}），怕装错地方已中止，工具未改动"
    [ -w "$INSTALL_DIR" ] && [ -w "${INSTALL_DIR}/common" ] || emit_err "安装目录不可写（${INSTALL_DIR}），已中止，工具未改动（可能需要用管理员权限运行）"
fi
mkdir -p "$BACKUP_ROOT" 2>/dev/null || emit_err "无法创建备份根目录 ${BACKUP_ROOT}，已中止，工具未改动"
chmod 700 "$BACKUP_ROOT" 2>/dev/null || emit_err "无法把备份根目录权限设为 700（${BACKUP_ROOT}），已中止，工具未改动"
[ -w "$BACKUP_ROOT" ] || emit_err "备份根目录不可写（${BACKUP_ROOT}），已中止，工具未改动"
_probe="${BACKUP_ROOT}/.write-test.$$"
if ! (umask 077; : > "$_probe") 2>/dev/null; then
    emit_err "备份根目录写不进去（${BACKUP_ROOT}），已中止，工具未改动"
fi
rm -f "$_probe"

log_step "正在下载工具新版 ${latest_version}（${asset_name}）..."
if ! fetch_with_retry "$asset_url" "${TMP_DIR}/${asset_name}" 15 600 0; then
    emit_err "$(http_error_message "下载工具包")"
fi
if ! fetch_with_retry "$sums_url" "${TMP_DIR}/SHA256SUMS" 15 120 0; then
    emit_err "$(http_error_message "下载校验码文件")"
fi

log_step "正在核对校验码（对不上绝不安装）..."
# 容忍 ./ 前缀、*二进制标记、CRLF 行尾与大写摘要
expected="$(awk -v n="$asset_name" '
    {
        sub(/\r$/, "")
        name = $2
        sub(/^\*/, "", name)
        while (substr(name, 1, 2) == "./") name = substr(name, 3)
        if (name == n) { print tolower($1); exit }
    }' "${TMP_DIR}/SHA256SUMS")"
[ -n "$expected" ] || emit_err "校验码文件里没有 ${asset_name} 的记录，为安全起见不安装，工具未改动"
case "$expected" in
    *[!0-9a-f]*) emit_err "校验码记录格式异常，为安全起见不安装，工具未改动" ;;
esac
[ "${#expected}" -eq 64 ] || emit_err "校验码记录格式异常（长度不对），为安全起见不安装，工具未改动"
if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "${TMP_DIR}/${asset_name}" | awk '{print tolower($1)}')"
elif command -v openssl >/dev/null 2>&1; then
    actual="$(openssl dgst -sha256 "${TMP_DIR}/${asset_name}" | awk '{print tolower($NF)}')"
else
    emit_err "缺少 sha256sum/openssl，无法核对校验码，不安装"
fi
[ "$actual" = "$expected" ] || emit_err "校验码对不上，下载可能损坏或被篡改，已拒绝安装。工具未改动"
log_step "校验码核对通过。"

# ---- 安装前备份：同秒不冲突（时间+PID+序号原子建目录）、权限 700、任一步失败中止 ----
ts="$(date '+%Y%m%d_%H%M%S')"
backup_dir=""
_seq=0
while [ "$_seq" -lt 100 ]; do
    if [ "$_seq" -eq 0 ]; then
        _cand="${BACKUP_ROOT}/${ts}_from_${CURRENT_VERSION}_$$"
    else
        _cand="${BACKUP_ROOT}/${ts}_from_${CURRENT_VERSION}_$$_${_seq}"
    fi
    if mkdir "$_cand" 2>/dev/null; then
        backup_dir="$_cand"
        break
    fi
    [ -e "$_cand" ] || emit_err "无法创建备份目录 ${_cand}，已中止安装，工具未改动"
    _seq=$((_seq + 1))
done
[ -n "$backup_dir" ] || emit_err "备份目录同名冲突过多，已中止安装，工具未改动"
chmod 700 "$backup_dir" 2>/dev/null || emit_err "无法把备份目录权限设为 700（${backup_dir}），已中止安装，工具未改动"
[ -w "$backup_dir" ] || emit_err "备份目录不可写（${backup_dir}），已中止安装，工具未改动"
_probe="${backup_dir}/.write-test"
if ! (umask 077; : > "$_probe") 2>/dev/null; then
    emit_err "备份目录写不进去（${backup_dir}），已中止安装，工具未改动"
fi
rm -f "$_probe"

config_backed=0
for cfg in $CONFIG_PATHS; do
    if [ -e "$cfg" ] || [ -L "$cfg" ]; then
        _cfg_dest="${backup_dir}/$(basename -- "$cfg")"
        [ ! -e "$_cfg_dest" ] || emit_err "备份配置时目标重名（${cfg}），已中止安装，工具未改动"
        cp -a "$cfg" "${backup_dir}/" 2>/dev/null || emit_err "备份配置失败（${cfg}），已中止安装，工具未改动。备份目录 ${backup_dir}"
        config_backed=$((config_backed + 1))
    fi
done

old_common_backed=0
if [ -d "${INSTALL_DIR}/common" ]; then
    cp -a "${INSTALL_DIR}/common" "${backup_dir}/common_old" 2>/dev/null \
        || emit_err "备份旧版程序文件 common/ 失败，已中止安装，工具未改动。备份目录 ${backup_dir}"
    old_common_backed=1
elif [ "$PLATFORM" = "cli" ]; then
    emit_err "安装目录里没找到旧版 common/（${INSTALL_DIR}），已中止安装，工具未改动"
fi

# CLI 顶层入口与 VERSION 一并备份（回滚时原样恢复）
mkdir "${backup_dir}/old_top" 2>/dev/null || emit_err "创建备份子目录失败，已中止安装，工具未改动。备份目录 ${backup_dir}"
for _top_file in tm-cli VERSION; do
    if [ -e "${INSTALL_DIR}/${_top_file}" ] || [ -L "${INSTALL_DIR}/${_top_file}" ]; then
        cp -a "${INSTALL_DIR}/${_top_file}" "${backup_dir}/old_top/" 2>/dev/null \
            || emit_err "备份旧版 ${_top_file} 失败，已中止安装，工具未改动。备份目录 ${backup_dir}"
    fi
done

cp "${TMP_DIR}/${asset_name}" "${backup_dir}/" 2>/dev/null \
    || emit_err "保存新版安装包副本到备份目录失败，已中止安装，工具未改动。备份目录 ${backup_dir}"
{
    printf 'from_version=%s\n' "$CURRENT_VERSION"
    printf 'to_version=%s\n' "$latest_version"
    printf 'asset=%s\n' "$asset_name"
    printf 'sha256=%s\n' "$actual"
    printf 'platform=%s\n' "$PLATFORM"
    printf 'install_dir=%s\n' "$INSTALL_DIR"
    printf 'config_backed=%s\n' "$config_backed"
    printf 'old_common_backed=%s\n' "$old_common_backed"
} > "${backup_dir}/self-update.meta" 2>/dev/null \
    || emit_err "写备份说明失败，已中止安装，工具未改动。备份目录 ${backup_dir}"
chmod 600 "${backup_dir}/self-update.meta" 2>/dev/null || true
if [ "$old_common_backed" -eq 1 ]; then
    log_step "已备份：配置 ${config_backed} 处、旧版程序文件 common/、安装包副本，目录 ${backup_dir}（权限 700，装坏可退回）。"
else
    log_step "已备份：配置 ${config_backed} 处、安装包副本（未找到旧版 common/），目录 ${backup_dir}（权限 700）。"
fi

# CLI 回滚：把覆盖了一半/核版不对的 common 挪进备份留证，恢复旧 common 与顶层文件
rollback_cli() {
    _rb_ok=1
    if [ -e "${INSTALL_DIR}/common" ]; then
        mv "${INSTALL_DIR}/common" "${backup_dir}/failed_common" 2>/dev/null || _rb_ok=0
    fi
    if [ "$_rb_ok" -eq 1 ]; then
        cp -a "${backup_dir}/common_old" "${INSTALL_DIR}/common" 2>/dev/null || _rb_ok=0
    fi
    for _rb_file in tm-cli VERSION; do
        if [ -e "${backup_dir}/old_top/${_rb_file}" ]; then
            cp -a "${backup_dir}/old_top/${_rb_file}" "${INSTALL_DIR}/${_rb_file}" 2>/dev/null || _rb_ok=0
        else
            rm -f "${INSTALL_DIR}/${_rb_file}" 2>/dev/null || _rb_ok=0
        fi
    done
    if [ "$_rb_ok" -eq 1 ]; then
        _rb_ver="$(read_tm_cli_version "${INSTALL_DIR}/common/tm-cli.sh")"
        [ "$_rb_ver" = "$CURRENT_VERSION" ] || _rb_ok=0
    fi
    [ "$_rb_ok" -eq 1 ]
}

log_step "正在安装工具新版 ${latest_version}..."
install_ok=0
if [ "$PLATFORM" = "luci" ]; then
    case "$asset_name" in
        *.ipk)
            # 包管理器输出走 stderr，stdout 只留最终 JSON（task-runner 按 stdout 解析结果）
            if opkg install "${TMP_DIR}/${asset_name}" >&2; then
                install_ok=1
            fi
            ;;
        *.apk)
            if apk add --allow-untrusted "${TMP_DIR}/${asset_name}" >&2; then
                install_ok=1
            fi
            ;;
    esac
    actual_version="$(read_tm_cli_version "${INSTALL_DIR}/common/tm-cli.sh")"
    if [ "$install_ok" -ne 1 ]; then
        emit_err "包管理器安装失败，可能已部分安装。当前程序文件版本为 ${actual_version:-未知}（目标 ${latest_version}），配置与旧文件备份在 ${backup_dir}；请勿当作更新成功，必要时用备份退回或手动重装旧包"
    fi
    if [ "$actual_version" != "$latest_version" ]; then
        emit_err "安装后版本核对失败：common/tm-cli.sh 内版本号为 ${actual_version:-未知}，不是目标版 ${latest_version}，不算更新成功。配置与旧文件备份在 ${backup_dir}，请用备份退回或手动重装"
    fi
else
    # CLI 包结构：<顶层目录>/{tm-cli,VERSION,common/...}。先暂存解包、校验顶层
    # 目录唯一且无路径穿越/链接、包内版本对得上，再搬运覆盖安装目录；
    # 绝不把顶层目录直接解进安装目录（那样旧 common 没被覆盖却报成功）。
    stage_raw="${TMP_DIR}/stage_raw"
    mkdir -p "$stage_raw" || emit_err "无法准备暂存解包目录，已中止安装，工具未改动"
    tar -tzf "${TMP_DIR}/${asset_name}" > "${TMP_DIR}/tar.list" 2>/dev/null \
        || emit_err "工具包解不开（可能损坏），已中止安装，工具未改动。备份目录 ${backup_dir}"
    tar -tvzf "${TMP_DIR}/${asset_name}" > "${TMP_DIR}/tar.verbose" 2>/dev/null \
        || emit_err "工具包解不开（可能损坏），已中止安装，工具未改动。备份目录 ${backup_dir}"
    while IFS= read -r _tv_line || [ -n "$_tv_line" ]; do
        case "$_tv_line" in
            '-'*|'d'*) : ;;
            *) emit_err "工具包里有链接/设备等非常规文件，为安全起见已拒绝安装，工具未改动" ;;
        esac
    done < "${TMP_DIR}/tar.verbose"
    top_dir=""
    has_tm_cli_sh=0
    while IFS= read -r _entry || [ -n "$_entry" ]; do
        _e="${_entry#./}"
        [ -n "$_e" ] || continue
        case "$_e" in
            /*|../*|*/../*|*/..|..|*\\*)
                emit_err "工具包里有路径穿越条目（$(safe_display "$_entry")），为安全起见已拒绝安装，工具未改动"
                ;;
        esac
        case "$_e" in
            */*) : ;;
            *) emit_err "工具包结构异常（顶层散落文件 $(safe_display "$_entry")），已拒绝安装，工具未改动" ;;
        esac
        _top="${_e%%/*}"
        if [ -z "$top_dir" ]; then
            top_dir="$_top"
        elif [ "$_top" != "$top_dir" ]; then
            emit_err "工具包结构异常（多个顶层目录），已拒绝安装，工具未改动"
        fi
        if [ "$_e" = "${top_dir}/common/tm-cli.sh" ]; then
            has_tm_cli_sh=1
        fi
    done < "${TMP_DIR}/tar.list"
    [ -n "$top_dir" ] && [ "$has_tm_cli_sh" -eq 1 ] \
        || emit_err "工具包结构异常（缺 common/tm-cli.sh），已拒绝安装，工具未改动"
    tar -xzf "${TMP_DIR}/${asset_name}" -C "$stage_raw" 2>/dev/null \
        || emit_err "工具包解包失败，已中止安装，工具未改动。备份目录 ${backup_dir}"
    staged_root="${stage_raw}/${top_dir}"
    [ -f "${staged_root}/common/tm-cli.sh" ] \
        || emit_err "工具包结构异常（解包后缺 common/tm-cli.sh），已拒绝安装，工具未改动"
    staged_version="$(read_tm_cli_version "${staged_root}/common/tm-cli.sh")"
    if [ "$staged_version" != "$latest_version" ]; then
        emit_err "工具包内版本号为 ${staged_version:-未知}，不是目标版 ${latest_version}，已拒绝安装，工具未改动"
    fi
    if [ -f "${staged_root}/VERSION" ]; then
        staged_file_version="$(tr -d ' \t\r\n' < "${staged_root}/VERSION")"
        if [ "$staged_file_version" != "$latest_version" ]; then
            emit_err "工具包 VERSION 文件为 ${staged_file_version:-未知}，不是目标版 ${latest_version}，已拒绝安装，工具未改动"
        fi
    fi
    # 搬运覆盖（去掉顶层目录这一层）；部分覆盖失败立即回滚旧 common
    if ! cp -a "${staged_root}/." "${INSTALL_DIR}/" 2>/dev/null; then
        if rollback_cli; then
            emit_err "覆盖安装中途失败，已回滚到旧版 ${CURRENT_VERSION}（核对通过）。失败现场与备份在 ${backup_dir}"
        else
            emit_err "覆盖安装中途失败且自动回滚未完全成功，程序文件可能新旧混杂。备份在 ${backup_dir}，请手动用其中的 common_old 恢复 common/ 后再用"
        fi
    fi
    chmod 755 "${INSTALL_DIR}/tm-cli" 2>/dev/null || true
    for _sh_file in "${INSTALL_DIR}/common/"*.sh; do
        [ -f "$_sh_file" ] && chmod 755 "$_sh_file" 2>/dev/null || true
    done
    actual_version="$(read_tm_cli_version "${INSTALL_DIR}/common/tm-cli.sh")"
    if [ "$actual_version" != "$latest_version" ]; then
        if rollback_cli; then
            emit_err "安装后版本核对失败：common/tm-cli.sh 内版本号为 ${actual_version:-未知}，不是目标版 ${latest_version}，已回滚到旧版 ${CURRENT_VERSION}，不算更新成功。备份在 ${backup_dir}"
        else
            emit_err "安装后版本核对失败：common/tm-cli.sh 内版本号为 ${actual_version:-未知}，不是目标版 ${latest_version}，且自动回滚未完全成功。备份在 ${backup_dir}，请手动用其中的 common_old 恢复 common/ 后再用"
        fi
    fi
    install_ok=1
fi

msg="工具已更新到 ${latest_version}（原 ${CURRENT_VERSION}），已核对 common/tm-cli.sh 版本为 ${actual_version}。配置与旧文件备份在 ${backup_dir}。"
if [ "$JSON_OUTPUT" -eq 1 ]; then
    printf '{"ok":true,"current_version":"%s","latest_version":"%s","verified_version":"%s","backup_dir":"%s","message":"%s"}\n' \
        "$(json_escape "$CURRENT_VERSION")" "$(json_escape "$latest_version")" \
        "$(json_escape "$actual_version")" "$(json_escape "$backup_dir")" "$(json_escape "$msg")"
else
    printf '[OK] %s\n' "$msg"
fi
