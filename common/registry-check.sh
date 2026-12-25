#!/bin/sh
# TeslaMate OneKey 镜像源两级并发测活与 NTP/时钟体检共用模块
# 供 部署向导 部署向导、common/upgrade.sh、common/cn-dashboards.sh、common/tm-cli.sh 共用。
#
# 功能：
# 1. 镜像源测活（默认 --check / --best-url）：
#    - 源列表从可配文件读取（默认优先 /etc/teslamate-onekey/registries.conf，其次同目录 registries.conf），不写死第三方域名
#    - 一级探测：GET <url>/v2/，200/401 算连通；严格区分 429 限流 / 5xx / 000(超时不可达) / 其它 HTTP 错误
#    - 二级探测：对一级连通且最快的 Top N（默认 2）源做 manifest HEAD 轻探
#    - 单源超时：默认 --connect-timeout 10 -m 20（经代理建 TLS 连接慢，短超时会误判）；默认并发上限 4
#    - 结果按可用性与耗时升序输出 JSON
# 2. NTP/时钟体检（--check-ntp）：
#    - 按 chronyc -> timedatectl -> ntpq 顺序检测同步状态与时钟偏差
#    - 未知绝不算 0（offset_sec 为 null，offset_known 为 false，status 为 unknown）
#    - 偏差超阈值明示 Tesla OAuth 刷新失败风险

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

MODE="check"
REG_CONFIG=""
PROBE_IMAGE="${TM_PROBE_IMAGE:-teslamate/teslamate:4.5.0}"
CONNECT_TIMEOUT="10"
MAX_TIME="20"
CONCURRENCY="4"
TOP_K="2"
RETRIES="3"
NTP_WARN_SEC="30"
NTP_CRIT_SEC="120"
JSON_OUTPUT=1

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

while [ $# -gt 0 ]; do
    case "$1" in
        --check) MODE="check"; shift ;;
        --best-url) MODE="best_url"; JSON_OUTPUT=0; shift ;;
        --check-ntp|--ntp-check) MODE="ntp"; shift ;;
        --config) [ $# -ge 2 ] || emit_err "缺少 --config 参数值"; REG_CONFIG="$2"; shift 2 ;;
        --probe-image) [ $# -ge 2 ] || emit_err "缺少 --probe-image 参数值"; PROBE_IMAGE="$2"; shift 2 ;;
        --connect-timeout) [ $# -ge 2 ] || emit_err "缺少 --connect-timeout 参数值"; CONNECT_TIMEOUT="$2"; shift 2 ;;
        --max-time) [ $# -ge 2 ] || emit_err "缺少 --max-time 参数值"; MAX_TIME="$2"; shift 2 ;;
        --concurrency) [ $# -ge 2 ] || emit_err "缺少 --concurrency 参数值"; CONCURRENCY="$2"; shift 2 ;;
        --top-k) [ $# -ge 2 ] || emit_err "缺少 --top-k 参数值"; TOP_K="$2"; shift 2 ;;
        --retries) [ $# -ge 2 ] || emit_err "缺少 --retries 参数值"; RETRIES="$2"; shift 2 ;;
        --ntp-warn-sec) [ $# -ge 2 ] || emit_err "缺少 --ntp-warn-sec 参数值"; NTP_WARN_SEC="$2"; shift 2 ;;
        --ntp-crit-sec) [ $# -ge 2 ] || emit_err "缺少 --ntp-crit-sec 参数值"; NTP_CRIT_SEC="$2"; shift 2 ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help)
            cat <<'EOF'
Usage:
  registry-check.sh [--check|--best-url] [--config FILE] [--probe-image IMG]
                    [--connect-timeout SEC] [--max-time SEC] [--concurrency N] [--top-k N] [--json]
  registry-check.sh --check-ntp [--ntp-warn-sec SEC] [--ntp-crit-sec SEC] [--json]
EOF
            exit 0
            ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

tm_validate_positive_int "$CONNECT_TIMEOUT" || emit_err "--connect-timeout 必须为正整数"
tm_validate_positive_int "$MAX_TIME" || emit_err "--max-time 必须为正整数"
tm_validate_positive_int "$CONCURRENCY" || emit_err "--concurrency 必须为正整数"
tm_validate_positive_int "$TOP_K" || emit_err "--top-k 必须为正整数"
tm_validate_positive_int "$RETRIES" || emit_err "--retries 必须为正整数"
# 重试上限：每轮最长约20秒+轮间等待，超过5轮只会长时间占住页面任务
if [ "$RETRIES" -lt 1 ] || [ "$RETRIES" -gt 5 ]; then
    emit_err "--retries 必须在 1-5 之间（默认 3）"
fi
tm_validate_positive_int "$NTP_WARN_SEC" || emit_err "--ntp-warn-sec 必须为正整数"
tm_validate_positive_int "$NTP_CRIT_SEC" || emit_err "--ntp-crit-sec 必须为正整数"

# ==============================================================================
# 模式 B：NTP / 时钟体检（未知不算 0）
# ==============================================================================
run_ntp_check() {
    PY="$(tm_find_python || true)"
    [ -n "$PY" ] || emit_err "依赖缺失：未找到 python3/python，无法解析 NTP 体检结果"

    chrony_out=""
    timedate_out=""
    ntpq_out=""
    if command -v chronyc >/dev/null 2>&1; then
        chrony_out="$(chronyc tracking 2>/dev/null || true)"
    fi
    if [ -z "$chrony_out" ] && command -v timedatectl >/dev/null 2>&1; then
        timedate_out="$(timedatectl show -p NTPSynchronized -p TimeUSec 2>/dev/null || timedatectl status 2>/dev/null || true)"
    fi
    if [ -z "$chrony_out" ] && command -v ntpq >/dev/null 2>&1; then
        ntpq_out="$(ntpq -c rv 2>/dev/null || true)"
    fi

    TM_CHRONY_OUT="$chrony_out" \
    TM_TIMEDATE_OUT="$timedate_out" \
    TM_NTPQ_OUT="$ntpq_out" \
    "$PY" - "$NTP_WARN_SEC" "$NTP_CRIT_SEC" <<'PYEOF'
import datetime
import json
import os
import re
import sys

warn_sec = int(sys.argv[1])
crit_sec = int(sys.argv[2])
now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")

chrony_out = os.environ.get("TM_CHRONY_OUT", "")
timedate_out = os.environ.get("TM_TIMEDATE_OUT", "")
ntpq_out = os.environ.get("TM_NTPQ_OUT", "")

source = "unknown"
sync_state = "unknown"
offset_known = False
offset_sec = None
detail = ""

# 1. chronyc tracking
if chrony_out.strip():
    source = "chronyc"
    m_sys = re.search(r"System time\s*:\s*([0-9.eE+-]+)\s+seconds\s+(slow|fast)", chrony_out, re.IGNORECASE)
    if m_sys:
        val = float(m_sys.group(1))
        if m_sys.group(2).lower() == "slow":
            val = -val
        offset_sec = round(val, 4)
        offset_known = True
    m_leap = re.search(r"Leap status\s*:\s*([^\r\n]+)", chrony_out, re.IGNORECASE)
    if m_leap:
        leap = m_leap.group(1).strip()
        detail = f"chronyc Leap status: {leap}"
        if "not synchronised" in leap.lower() or "not synchronized" in leap.lower():
            sync_state = "unsynced"
        elif "normal" in leap.lower():
            sync_state = "synced"

# 2. ntpq -c rv (if chrony didn't provide offset)
if not offset_known and ntpq_out.strip():
    m_off = re.search(r"\boffset=([0-9.eE+-]+)", ntpq_out)
    if m_off:
        source = "ntpq"
        # ntpq rv offset is in milliseconds
        offset_sec = round(float(m_off.group(1)) / 1000.0, 4)
        offset_known = True
        sync_state = "synced"
        detail = "ntpq offset parsed (ms->s)"

# 3. timedatectl
if timedate_out.strip():
    if source == "unknown":
        source = "timedatectl"
    if sync_state == "unknown":
        if re.search(r"NTPSynchronized=yes|System clock synchronized:\s*yes", timedate_out, re.IGNORECASE):
            sync_state = "synced"
        elif re.search(r"NTPSynchronized=no|System clock synchronized:\s*no", timedate_out, re.IGNORECASE):
            sync_state = "unsynced"
    if not detail:
        detail = "timedatectl status checked"

abs_offset = round(abs(offset_sec), 4) if offset_known and offset_sec is not None else None

if offset_known and abs_offset is not None:
    if abs_offset > crit_sec:
        status = "critical"
        oauth_risk = True
        msg = f"严重警告：系统时钟偏差 {offset_sec}s（超过 {crit_sec}s），Tesla OAuth 令牌刷新极可能失败，请立即校准 NTP/chrony！"
    elif abs_offset > warn_sec:
        status = "warn"
        oauth_risk = True
        msg = f"警告：系统时钟偏差 {offset_sec}s（超过 {warn_sec}s），可能导致 Tesla OAuth 刷新失败或 TLS 校验异常，建议检查 NTP 同步。"
    else:
        status = "ok"
        oauth_risk = False
        msg = f"系统时钟正常：偏差 {offset_sec}s（阈值 {warn_sec}s / {crit_sec}s）。"
else:
    if sync_state == "unsynced":
        status = "warn"
        oauth_risk = True
        msg = "警告：系统时钟未同步（偏移量未知，绝不按 0 秒计），Tesla OAuth 刷新可能失败，请开启 NTP/chrony。"
    elif sync_state == "synced":
        status = "ok"
        oauth_risk = False
        msg = "系统时钟显示已同步（但未取得精确偏移量，offset_sec 保持为未知/null）。"
    else:
        status = "unknown"
        oauth_risk = True
        msg = "未知：未能检测 NTP/chrony 同步状态与时钟偏差（未知不算 0 秒），请人工确认系统时间准确以防 Tesla OAuth 刷新失败。"

print(json.dumps({
    "ok": True,
    "checked_at": now,
    "source": source,
    "sync_state": sync_state,
    "offset_known": offset_known,
    "offset_sec": offset_sec,
    "abs_offset_sec": abs_offset,
    "status": status,
    "warn_threshold_sec": warn_sec,
    "crit_threshold_sec": crit_sec,
    "oauth_risk": oauth_risk,
    "detail": detail,
    "message": msg,
}, ensure_ascii=False))
PYEOF
    exit 0
}


# 失败重试包装器：测活全灭时自动重试（共 RETRIES 轮，轮间等待约 5 秒/15 秒）。
# 背景：软路由经代理连镜像源建 TLS 连接可达 4 秒以上，首轮慢/抖动不应直接判死。
if [ "$MODE" != "ntp" ] && [ "${TM_REGCHK_INNER:-0}" != "1" ] && [ "$RETRIES" -gt 1 ]; then
    attempt=1
    last_out=""
    last_rc=1
    inner_err_file="$(mktemp "${TMPDIR:-/tmp}/tm_regchk_err.XXXXXX" 2>/dev/null)" || inner_err_file=""
    while [ "$attempt" -le "$RETRIES" ]; do
        # 按已解析参数逐项带引号重调用（路径含空格不丢不拆，不用 $* 拼串）
        # 内层 stderr 落临时文件后脱敏透传，关键行不丢；stdout 只收结果
        if [ "$MODE" = "best_url" ]; then
            set -- --best-url
        else
            set -- --check --json
        fi
        set -- "$@" --probe-image "$PROBE_IMAGE" \
            --connect-timeout "$CONNECT_TIMEOUT" --max-time "$MAX_TIME" \
            --concurrency "$CONCURRENCY" --top-k "$TOP_K" --retries "$RETRIES"
        [ -n "$REG_CONFIG" ] && set -- "$@" --config "$REG_CONFIG"
        if [ -n "$inner_err_file" ]; then
            last_out="$(TM_REGCHK_INNER=1 sh "$0" "$@" 2>"$inner_err_file")" && last_rc=0 || last_rc=$?
            if [ -s "$inner_err_file" ]; then
                tm_sanitize_stream < "$inner_err_file" >&2 || true
            fi
        else
            # 临时文件建不了时 stderr 直接透传，stdout 仍只收结果
            last_out="$(TM_REGCHK_INNER=1 sh "$0" "$@")" && last_rc=0 || last_rc=$?
        fi
        if [ "$MODE" = "best_url" ]; then
            [ "$last_rc" -eq 0 ] && [ -n "$last_out" ] && { [ -n "$inner_err_file" ] && rm -f "$inner_err_file"; printf '%s\n' "$last_out"; exit 0; }
        else
            case "$last_out" in
                *'"best_url": "'*'"'*)
                    best_found="$(printf '%s' "$last_out" | sed -n 's/.*"best_url": "\([^"]*\)".*/\1/p' | head -n 1)"
                    [ -n "$best_found" ] && { [ -n "$inner_err_file" ] && rm -f "$inner_err_file"; printf '%s\n' "$last_out"; exit 0; }
                    ;;
            esac
        fi
        # 本地致命错误（配置缺失/curl 缺失等 emit_err 的 {"ok":false）重试也不会好，不白等两轮；
        # 正常测活结果是 "ok": true（带空格），全灭也走重试，不会被这条误伤。
        case "$last_out" in
            *'{"ok":false'*) break ;;
        esac
        if [ "$attempt" -lt "$RETRIES" ]; then
            if [ "$attempt" -eq 1 ]; then wait_sec=5; else wait_sec=15; fi
            printf '[STEP] 镜像源测活第 %s 轮未发现可用源，%s 秒后自动重试（共 %s 轮）...\n' "$attempt" "$wait_sec" "$RETRIES" >&2
            sleep "$wait_sec"
        fi
        attempt=$((attempt + 1))
    done
    [ -n "$inner_err_file" ] && rm -f "$inner_err_file"
    [ -n "$last_out" ] && printf '%s\n' "$last_out"
    exit "$last_rc"
fi

if [ "$MODE" = "ntp" ]; then
    run_ntp_check
fi

# ==============================================================================
# 模式 A：镜像源两级并发测活
# ==============================================================================
if [ -z "$REG_CONFIG" ]; then
    if [ -f "/etc/teslamate-onekey/registries.conf" ]; then
        REG_CONFIG="/etc/teslamate-onekey/registries.conf"
    elif [ -f "${SCRIPT_DIR}/registries.conf" ]; then
        REG_CONFIG="${SCRIPT_DIR}/registries.conf"
    fi
fi

[ -n "$REG_CONFIG" ] && [ -f "$REG_CONFIG" ] || emit_err "未找到镜像源配置文件（请创建 /etc/teslamate-onekey/registries.conf 或通过 --config 指定）"
tm_assert_not_web_dir "$REG_CONFIG" || emit_err "安全拦截：镜像源配置文件禁止位于 Web 目录"

command -v curl >/dev/null 2>&1 || emit_err "依赖缺失：未找到 curl，无法执行镜像源测活"
PY="$(tm_find_python || true)"
[ -n "$PY" ] || emit_err "依赖缺失：未找到 python3/python，无法汇总镜像源测活结果"

# 解析探测镜像为 repo 与 ref
case "$PROBE_IMAGE" in
    *:*)
        PROBE_REPO="${PROBE_IMAGE%:*}"
        PROBE_REF="${PROBE_IMAGE##*:}"
        ;;
    *)
        PROBE_REPO="$PROBE_IMAGE"
        PROBE_REF="latest"
        ;;
esac
case "$PROBE_REPO" in
    */*) : ;;
    *) PROBE_REPO="library/${PROBE_REPO}" ;;
esac

# 临时目录（退出清理）
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tm_regchk.XXXXXX" 2>/dev/null || mktemp -d)"
cleanup_tmp() {
    rm -rf "$TMP_DIR" 2>/dev/null || true
}
trap cleanup_tmp EXIT

# 解析源列表（过滤注释、空行、非法 URL）
ITEMS_FILE="${TMP_DIR}/items.tsv"
: > "$ITEMS_FILE"
idx=0
while IFS= read -r raw_line || [ -n "$raw_line" ]; do
    # 去掉 CR
    line="$(printf '%s' "$raw_line" | tr -d '\r')"
    # 跳过空行与注释
    case "$line" in
        ''|'#'*|' '*|'	'*)
            trimmed="$(printf '%s' "$line" | sed 's/^[[:space:]]*//')"
            case "$trimmed" in ''|'#'*) continue ;; esac
            line="$trimmed"
            ;;
    esac
    name="$(printf '%s' "$line" | cut -d'|' -f1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    url="$(printf '%s' "$line" | cut -d'|' -f2 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | sed 's|/*$||')"
    rtype="$(printf '%s' "$line" | cut -d'|' -f3 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    [ -n "$rtype" ] || rtype="mirror"
    # 安全校验
    case "$url" in
        http://*|https://*) : ;;
        *) continue ;;
    esac
    case "$name" in
        ''|*[!A-Za-z0-9._-]*) continue ;;
    esac
    idx=$((idx + 1))
    printf '%s\t%s\t%s\t%s\n' "$idx" "$name" "$url" "$rtype" >> "$ITEMS_FILE"
done < "$REG_CONFIG"

if [ "$idx" -eq 0 ]; then
    emit_err "镜像源配置 ${REG_CONFIG} 中未找到有效条目（格式：name|https://host|mirror）"
fi

# 单源一级探测函数
probe_v2() {
    p_idx="$1"
    p_name="$2"
    p_url="$3"
    p_type="$4"
    out_file="${TMP_DIR}/l1_${p_idx}.tsv"

    # curl 失败时 -w 仍会输出 000 与耗时，不能再拼一段 000 0（会把耗时粘连成假数）
    raw="$(curl -sS -o /dev/null --connect-timeout "$CONNECT_TIMEOUT" -m "$MAX_TIME" \
        -w '%{http_code} %{time_total}' "${p_url}/v2/" 2>/dev/null || true)"
    code="$(printf '%s' "$raw" | awk '{print $1}')"
    tsec="$(printf '%s' "$raw" | awk '{print $2}')"
    [ -n "$code" ] || code="000"
    [ -n "$tsec" ] || tsec="0"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$p_idx" "$p_name" "$p_url" "$p_type" "$code" "$tsec" > "$out_file"
}

# 一级并发测活（按 CONCURRENCY 分批，防止低配软路由 fork 过多 curl）
running=0
while IFS='	' read -r p_idx p_name p_url p_type; do
    probe_v2 "$p_idx" "$p_name" "$p_url" "$p_type" &
    running=$((running + 1))
    if [ "$running" -ge "$CONCURRENCY" ]; then
        wait
        running=0
    fi
done < "$ITEMS_FILE"
wait

# 挑出一级连通且最快的 Top K 源进行二级 manifest HEAD 轻探
L1_MERGED="${TMP_DIR}/merged_l1.tsv"
: > "$L1_MERGED"
for f in "${TMP_DIR}"/l1_*.tsv; do
    [ -f "$f" ] && cat "$f" >> "$L1_MERGED"
done

TOP_FILE="${TMP_DIR}/top_k.tsv"
"$PY" - "$L1_MERGED" "$TOP_K" > "$TOP_FILE" <<'PYEOF'
import sys
path, top_k = sys.argv[1], int(sys.argv[2])
rows = []
with open(path, "r", encoding="utf-8", errors="replace") as f:
    for line in f:
        parts = line.rstrip("\n").split("\t")
        if len(parts) < 6:
            continue
        idx, name, url, rtype, code, tsec = parts[:6]
        if code in ("200", "401"):
            try:
                lat = float(tsec)
            except Exception:
                lat = 9999.0
            rows.append((lat, idx, name, url))
rows.sort(key=lambda x: x[0])
for _, idx, name, url in rows[:top_k]:
    sys.stdout.write(f"{idx}\t{name}\t{url}\n")
PYEOF

probe_manifest() {
    m_idx="$(printf '%s' "$1" | tr -d '\r')"
    m_url="$(printf '%s' "$2" | tr -d '\r')"
    m_out="${TMP_DIR}/l2_${m_idx}.tsv"
    m_target="${m_url}/v2/${PROBE_REPO}/manifests/${PROBE_REF}"
    raw="$(curl -sS -I -o /dev/null --connect-timeout "$CONNECT_TIMEOUT" -m "$MAX_TIME" \
        -H "Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json" \
        -w '%{http_code} %{time_total}' "$m_target" 2>/dev/null || true)"
    code="$(printf '%s' "$raw" | awk '{print $1}')"
    tsec="$(printf '%s' "$raw" | awk '{print $2}')"
    [ -n "$code" ] || code="000"
    [ -n "$tsec" ] || tsec="0"
    printf '%s\t%s\t%s\n' "$m_idx" "$code" "$tsec" > "$m_out"
}

if [ -s "$TOP_FILE" ]; then
    while IFS='	' read -r m_idx _ m_url || [ -n "${m_idx:-}" ]; do
        [ -n "${m_idx:-}" ] || continue
        probe_manifest "$m_idx" "$m_url" &
    done < "$TOP_FILE"
    wait
fi

L2_MERGED="${TMP_DIR}/merged_l2.tsv"
: > "$L2_MERGED"
for f in "${TMP_DIR}"/l2_*.tsv; do
    [ -f "$f" ] && cat "$f" >> "$L2_MERGED"
done

# 汇总排序输出 JSON（或仅输出 best_url）
"$PY" - "$MODE" "$REG_CONFIG" "$PROBE_IMAGE" "$CONCURRENCY" "$CONNECT_TIMEOUT" "$MAX_TIME" "$L1_MERGED" "$L2_MERGED" <<'PYEOF'
import datetime
import json
import sys

mode, cfg, probe_img, conc, c_to, m_to, l1_path, l2_path = sys.argv[1:9]
now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")

def to_ms(tsec_str):
    try:
        v = float(tsec_str)
        if v < 0:
            return None
        return int(round(v * 1000))
    except Exception:
        return None

def classify(code):
    if code in ("200", "401"):
        return "ok", True, "连通正常"
    if code == "429":
        return "rate_limited", False, "触发 429 限流，建议登录 Docker Hub 或切换镜像源"
    if len(code) == 3 and code.isdigit() and 500 <= int(code) <= 599:
        return "server_error", False, f"源站服务端错误（HTTP {code}）"
    if code in ("000", "", "0"):
        return "unreachable", False, "连接超时或不可达：源可能太慢（经代理建连接慢）或网络不通，已自动重试多轮仍未通"
    return "http_error", False, f"异常响应（HTTP {code}）"

l2_map = {}
with open(l2_path, "r", encoding="utf-8", errors="replace") as f:
    for line in f:
        parts = line.rstrip("\n").split("\t")
        if len(parts) >= 3:
            l2_map[parts[0]] = (parts[1], to_ms(parts[2]))

results = []
summary = {
    "total": 0,
    "reachable": 0,
    "rate_limited": 0,
    "server_error": 0,
    "unreachable": 0,
    "http_error": 0,
}

with open(l1_path, "r", encoding="utf-8", errors="replace") as f:
    for line in f:
        parts = line.rstrip("\n").split("\t")
        if len(parts) < 6:
            continue
        idx, name, url, rtype, code, tsec = parts[:6]
        status, reachable, msg = classify(code)
        lat_ms = to_ms(tsec)
        level = 1
        m_status = "skipped"
        m_code = ""
        m_lat_ms = None
        m_ok = False
        if idx in l2_map:
            level = 2
            m_code, m_lat_ms = l2_map[idx]
            m_status, m_ok, m_msg = classify(m_code)
            if not m_ok:
                msg = f"/v2/ 连通但 manifest HEAD 探测{m_msg}"
            else:
                msg = "两级探测均通过"
        summary["total"] += 1
        if reachable:
            summary["reachable"] += 1
        if status in summary:
            summary[status] += 1
        results.append({
            "name": name,
            "url": url,
            "type": rtype,
            "status": status,
            "http_code": code,
            "latency_ms": lat_ms,
            "reachable": reachable,
            "level": level,
            "manifest_ok": m_ok,
            "manifest_status": m_status,
            "manifest_http_code": m_code,
            "manifest_latency_ms": m_lat_ms,
            "message": msg,
        })

# 排序：两级通过 > 一级连通 > 其它；同级按耗时升序（无耗时放最后）
def sort_key(r):
    if r["reachable"] and r["manifest_ok"]:
        tier = 0
    elif r["reachable"]:
        tier = 1
    elif r["status"] == "rate_limited":
        tier = 2
    else:
        tier = 3
    lat = r["latency_ms"] if r["latency_ms"] is not None else 999999
    return (tier, lat, r["name"])

results.sort(key=sort_key)

best = None
for r in results:
    if r["reachable"] and (r["manifest_status"] in ("ok", "skipped")):
        best = r
        break
if best is None:
    for r in results:
        if r["reachable"]:
            best = r
            break

if mode == "best_url":
    if best:
        print(best["url"])
        sys.exit(0)
    sys.exit(1)

print(json.dumps({
    "ok": True,
    "checked_at": now,
    "config_file": cfg,
    "probe_image": probe_img,
    "concurrency": int(conc),
    "connect_timeout": int(c_to),
    "max_time": int(m_to),
    "best_registry": best["name"] if best else "",
    "best_url": best["url"] if best else "",
    "summary": summary,
    "results": results,
}, ensure_ascii=False))
PYEOF
