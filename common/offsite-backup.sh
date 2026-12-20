#!/bin/sh
# TeslaMate 异地加密包备份脚本（仅使用 rclone copy 上传加密迁移包）
# 安全硬边界：
# 1. 绝不使用 rclone sync / --delete / purge / delete，只用 rclone copy 上传本地加密包（.tmbundle.enc）
# 2. rclone.conf 严格巡检 600/400 权限，配置展示全量脱敏，绝不回显 token / secret / pass / key
# 3. 远端路径严格校验（防路径穿越 ..、控制字符、空白、选项注入）
# 4. 失败重试设明确上限（默认 2，硬上限 5），失败后输出明确报错并触发 告警引擎 alert-hook.sh
# 5. 远端保留策略（7日/4周/3月）仅提示建议，绝不自动删除远端文件
# 6. 依赖 rclone 缺失时明说并给出安装指引，绝不假装成功

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

ACTION=""
CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
RCLONE_CONF="${RCLONE_CONFIG:-/etc/teslamate-onekey/rclone.conf}"
REMOTE_SPEC="${OFFSITE_REMOTE:-}"
OFFSITE_STATUS_FILE="${OFFSITE_STATUS_FILE:-/etc/teslamate-onekey/offsite-status.json}"
OFFSITE_ALERT_HOOK="${OFFSITE_ALERT_HOOK:-${SCRIPT_DIR}/alert-hook.sh}"
OFFSITE_FILE=""
OFFSITE_KEEP_DAILY="${OFFSITE_KEEP_DAILY:-7}"
OFFSITE_KEEP_WEEKLY="${OFFSITE_KEEP_WEEKLY:-4}"
OFFSITE_KEEP_MONTHLY="${OFFSITE_KEEP_MONTHLY:-3}"
MAX_RETRIES="${OFFSITE_MAX_RETRIES:-2}"
HARD_MAX_RETRIES=5
RETRY_DELAY="${OFFSITE_RETRY_DELAY:-1}"
TIMEOUT_SEC="${OFFSITE_TIMEOUT_SEC:-60}"
DRY_RUN=0
JSON_OUTPUT=0
RCLONE_BIN="${RCLONE_BIN:-rclone}"
OFFSITE_ALLOW_ANY_MODE=0
LOCK_HELD=0

json_esc() {
    tm_json_escape "$1"
}

load_safe_env() {
    f="$1"
    [ -f "$f" ] || return 0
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
            RCLONE_CONFIG) [ -n "$val" ] && RCLONE_CONF="$val" ;;
            OFFSITE_REMOTE) [ -n "$val" ] && REMOTE_SPEC="$val" ;;
            OFFSITE_STATUS_FILE) [ -n "$val" ] && OFFSITE_STATUS_FILE="$val" ;;
            OFFSITE_ALERT_HOOK) [ -n "$val" ] && OFFSITE_ALERT_HOOK="$val" ;;
            OFFSITE_MAX_RETRIES) [ -n "$val" ] && MAX_RETRIES="$val" ;;
            OFFSITE_KEEP_DAILY) [ -n "$val" ] && OFFSITE_KEEP_DAILY="$val" ;;
            OFFSITE_KEEP_WEEKLY) [ -n "$val" ] && OFFSITE_KEEP_WEEKLY="$val" ;;
            OFFSITE_KEEP_MONTHLY) [ -n "$val" ] && OFFSITE_KEEP_MONTHLY="$val" ;;
        esac
    done < "$f"
}

usage() {
    cat <<'EOF'
用法: offsite-backup.sh <操作> [选项]

操作:
  --status              查看异地备份状态（rclone 可用性、rclone.conf 600、远端校验、本地加密包、上次状态）
  --config-show         脱敏展示 rclone.conf 与异地配置（绝不回显 token/secret/pass/key）
  --upload              使用 rclone copy 上传本地加密包（.tmbundle.enc + 可选 .sha256）到异地远端
  --retention-hint      输出远端保留策略建议（7日/4周/3月，仅提示不自动删除远端）

选项:
  --config <路径>       onekey.env 路径（默认 /etc/teslamate-onekey/onekey.env）
  --backup-dir <目录>   本地备份根目录（加密包位于 <目录>/bundles）
  --rclone-conf <路径>  rclone.conf 路径（默认 /etc/teslamate-onekey/rclone.conf）
  --remote <remote:dir> 异地远端目标（格式 remote:path/to/dir，严禁 .. 与危险字符）
  --file <文件名>       指定上传的 .tmbundle.enc 文件名（不指定则取最新有效加密包）
  --retries <次数>      失败重试上限（默认 2，硬上限 5）
  --retry-delay <秒>    重试间隔秒数（默认 1）
  --timeout <秒>        单次 rclone copy 超时秒数（默认 60）
  --status-file <路径>  异地状态 JSON 文件路径
  --alert-hook <路径>   失败告警钩子脚本路径（默认同目录 alert-hook.sh）
  --dry-run             仅演练校验与命令构造（透传 rclone copy --dry-run）
  --json                输出 JSON 格式结果
  -h, --help            显示帮助
EOF
}

emit_error() {
    code="$1"
    msg="$(tm_sanitize_text "$2")"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"code":"%s","error":"%s"}\n' \
            "$(json_esc "$code")" "$(json_esc "$msg")"
    else
        printf '[ERROR] (%s) %s\n' "$code" "$msg" >&2
    fi
    exit 1
}

get_file_perm() {
    f="$1"
    if stat -c '%a' "$f" >/dev/null 2>&1; then
        stat -c '%a' "$f"
    else
        ls -ld "$f" 2>/dev/null | awk '{
            m=$1; u=0; g=0; o=0
            if (substr(m,2,1)=="r") u+=4
            if (substr(m,3,1)=="w") u+=2
            if (substr(m,4,1)=="x" || substr(m,4,1)=="s") u+=1
            if (substr(m,5,1)=="r") g+=4
            if (substr(m,6,1)=="w") g+=2
            if (substr(m,7,1)=="x" || substr(m,7,1)=="s") g+=1
            if (substr(m,8,1)=="r") o+=4
            if (substr(m,9,1)=="w") o+=2
            if (substr(m,10,1)=="x" || substr(m,10,1)=="t") o+=1
            printf "%d%d%d", u, g, o
        }'
    fi
}

rclone_available() {
    if command -v "$RCLONE_BIN" >/dev/null 2>&1; then
        return 0
    fi
    [ -x "$RCLONE_BIN" ] && return 0
    return 1
}

rclone_install_hint() {
    printf '%s' '未检测到 rclone：OpenWrt/iStoreOS 可执行 opkg update && opkg install rclone（或 apk add rclone），NAS/Linux 可从官方安装脚本或包管理器安装；本工具不会假装上传成功。'
}

check_rclone_conf_perm() {
    if [ ! -f "$RCLONE_CONF" ]; then
        printf 'missing'
        return 1
    fi
    if [ -L "$RCLONE_CONF" ]; then
        printf 'symlink'
        return 1
    fi
    perm="$(get_file_perm "$RCLONE_CONF")"
    case "$perm" in
        600|400)
            printf '%s' "$perm"
            return 0
            ;;
        *)
            printf '%s' "$perm"
            return 1
            ;;
    esac
}

# 严格校验远端路径格式 remote:path，防止路径穿越、选项注入、命令拼接字符
validate_remote_spec() {
    spec="$1"
    [ -n "$spec" ] || return 1
    case "$spec" in
        -*) return 1 ;;
    esac
    # 拒绝控制字符、空白、反斜杠、常见 shell 元字符
    if printf '%s' "$spec" | LC_ALL=C grep -Eq '[[:space:]\\;&|`$<>\"'"'"']'; then
        return 1
    fi
    # 必须包含 ':' 分隔 remote 名称与路径
    case "$spec" in
        *:*) ;;
        *) return 1 ;;
    esac
    r_name="${spec%%:*}"
    r_path="${spec#*:}"
    # remote 名称只允许字母/数字/下划线/短横线
    printf '%s' "$r_name" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$' || return 1
    # 路径部分不允许为空或仅斜杠
    trimmed_path="${r_path#/}"
    trimmed_path="${trimmed_path%/}"
    [ -n "$trimmed_path" ] || return 1
    # 禁止连续点路径穿越（.. / ../ / /.. / a/../b）
    case "/${r_path}/" in
        */../*|*/./*) return 1 ;;
    esac
    # 禁止 URL 协议伪装或重复冒号（如 ::）
    case "$r_path" in
        *//*) return 1 ;;
    esac
    # 路径字符白名单
    printf '%s' "$r_path" | grep -Eq '^[A-Za-z0-9._/@+-]+$' || return 1
    return 0
}

# 校验并解析本地待上传加密包路径（复用 bundle.sh 产物命名与 Salted__ 魔数）
resolve_local_bundle() {
    bdir="${BACKUP_DIR}/bundles"
    if [ -n "$OFFSITE_FILE" ]; then
        tm_validate_safe_filename "$OFFSITE_FILE" || return 1
        printf '%s' "$OFFSITE_FILE" | grep -Eq '^[A-Za-z0-9._-]+\.tmbundle\.enc$' || return 1
        cand="${bdir}/${OFFSITE_FILE}"
        [ -f "$cand" ] && [ ! -L "$cand" ] || return 1
    else
        [ -d "$bdir" ] || return 1
        cand=""
        # 按修改时间/字典序倒序取最新 .tmbundle.enc
        for f in $(ls -1t "${bdir}"/*.tmbundle.enc 2>/dev/null || true); do
            [ -f "$f" ] && [ ! -L "$f" ] || continue
            cand="$f"
            break
        done
        [ -n "$cand" ] || return 1
    fi
    tm_assert_not_web_dir "$(dirname "$cand")" || return 1
    fsize="$(wc -c < "$cand" | tr -d ' ')"
    [ "$fsize" -gt 16 ] || return 1
    magic="$(dd if="$cand" bs=1 count=8 2>/dev/null || true)"
    [ "$magic" = "Salted__" ] || return 1
    RESOLVED_BUNDLE="$cand"
    RESOLVED_BUNDLE_NAME="$(basename "$cand")"
    RESOLVED_BUNDLE_SIZE="$fsize"
    return 0
}

# 脱敏输出 rclone.conf（只保留节名 [remote]、type、非敏感结构键，其他敏感键值一律 [REDACTED]）
sanitize_rclone_conf() {
    f="$1"
    [ -f "$f" ] || return 0
    awk '
    {
        line = $0
        sub(/\r$/, "", line)
        if (line ~ /^[[:space:]]*$/ || line ~ /^[[:space:]]*[#;]/) {
            next
        }
        if (line ~ /^[[:space:]]*\[[^]]+\][[:space:]]*$/) {
            print line
            next
        }
        eq = index(line, "=")
        if (eq > 0) {
            key = substr(line, 1, eq - 1)
            val = substr(line, eq + 1)
            ktrim = key
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", ktrim)
            klow = tolower(ktrim)
            if (klow == "type" || klow == "provider" || klow == "region" || klow == "vendor" || klow == "storage_class" || klow == "acl") {
                vtrim = val
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", vtrim)
                print ktrim " = " vtrim
            } else if (klow == "endpoint" || klow == "url" || klow == "host" || klow == "bucket") {
                vtrim = val
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", vtrim)
                # 仅保留协议与主干，去除内嵌 user:pass@ 与查询参数
                sub(/:\/\/[^\/@]+:[^\/@]+@/, "://[REDACTED_AUTH]@", vtrim)
                sub(/\?.*$/, "?[REDACTED]", vtrim)
                print ktrim " = " vtrim
            } else if (klow ~ /(pass|password|passwd|token|secret|key|auth|credential|cookie|session|sas|sig|bearer|private)/) {
                print ktrim " = [REDACTED]"
            } else {
                # 未知键默认脱敏，防止云盘专属私密字段泄露
                print ktrim " = [REDACTED]"
            }
        }
    }' "$f" | tm_sanitize_stream
}

write_offsite_status() {
    st_status="$1"
    st_code="$2"
    st_file="$3"
    st_remote="$4"
    st_attempts="$5"
    st_msg="$(tm_sanitize_text "$6")"
    st_now="$(date '+%Y-%m-%d %H:%M:%S')"
    st_sev="info"
    st_alert="false"
    if [ "$st_status" != "ok" ]; then
        st_sev="error"
        st_alert="true"
    fi

    target="$OFFSITE_STATUS_FILE"
    tdir="$(dirname "$target")"
    if [ ! -d "$tdir" ] || [ ! -w "$tdir" ]; then
        if [ -d "$BACKUP_DIR" ] && [ -w "$BACKUP_DIR" ]; then
            target="${BACKUP_DIR}/.offsite-status.json"
            tdir="$BACKUP_DIR"
        else
            target=""
        fi
    fi

    if [ -n "$target" ] && tm_assert_not_web_dir "$tdir"; then
        tmp="${target}.tmp.$$"
        umask 077
        printf '{"event":"offsite_backup","status":"%s","severity":"%s","alert_active":%s,"code":"%s","file":"%s","remote":"%s","attempts":%s,"message":"%s","updated_at":"%s"}\n' \
            "$(json_esc "$st_status")" \
            "$st_sev" \
            "$st_alert" \
            "$(json_esc "$st_code")" \
            "$(json_esc "$st_file")" \
            "$(json_esc "$st_remote")" \
            "$st_attempts" \
            "$(json_esc "$st_msg")" \
            "$st_now" > "$tmp" 2>/dev/null && chmod 600 "$tmp" 2>/dev/null && mv "$tmp" "$target" 2>/dev/null && chmod 600 "$target" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
    fi

    # 失败时接入 告警引擎 alert-hook.sh（绝不阻塞主流程）
    if [ "$st_status" != "ok" ] && [ -n "$OFFSITE_ALERT_HOOK" ] && [ -x "$OFFSITE_ALERT_HOOK" ] && [ ! -L "$OFFSITE_ALERT_HOOK" ]; then
        "$OFFSITE_ALERT_HOOK" \
            --event "offsite_backup_failed" \
            --severity "error" \
            --code "$st_code" \
            --source "offsite" \
            --file "$st_file" \
            --message "$st_msg" >/dev/null 2>&1 || true
    fi
}

do_status() {
    has_rclone="false"
    rc_ver=""
    hint=""
    if rclone_available; then
        has_rclone="true"
        rc_ver="$("$RCLONE_BIN" version 2>/dev/null | head -n 1 | tr -d '\r' || true)"
    else
        hint="$(rclone_install_hint)"
    fi

    conf_perm="missing"
    conf_ok="false"
    if conf_perm="$(check_rclone_conf_perm)"; then
        conf_ok="true"
    fi

    remote_ok="false"
    safe_remote=""
    if [ -n "$REMOTE_SPEC" ] && validate_remote_spec "$REMOTE_SPEC"; then
        remote_ok="true"
        safe_remote="$(tm_sanitize_text "$REMOTE_SPEC")"
    elif [ -n "$REMOTE_SPEC" ]; then
        safe_remote="[INVALID_REMOTE]"
    fi

    bundle_found="false"
    b_name=""
    b_size=0
    if resolve_local_bundle 2>/dev/null; then
        bundle_found="true"
        b_name="$RESOLVED_BUNDLE_NAME"
        b_size="$RESOLVED_BUNDLE_SIZE"
    fi

    last_json="null"
    for cand_st in "$OFFSITE_STATUS_FILE" "${BACKUP_DIR}/.offsite-status.json"; do
        if [ -f "$cand_st" ] && [ ! -L "$cand_st" ]; then
            last_json="$(tr -d '\r\n' < "$cand_st" | tm_sanitize_stream)"
            case "$last_json" in
                \{*\}) ;;
                *) last_json="null" ;;
            esac
            break
        fi
    done

    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"rclone_available":%s,"rclone_version":"%s","install_hint":"%s","rclone_conf_path":"%s","rclone_conf_perm":"%s","rclone_conf_ok":%s,"remote":"%s","remote_ok":%s,"upload_mode":"copy_only","retention_policy":"%s/%s/%s","retention_auto_delete":false,"latest_bundle_found":%s,"latest_bundle":"%s","latest_bundle_size":%s,"last_status":%s}\n' \
            "$has_rclone" \
            "$(json_esc "$rc_ver")" \
            "$(json_esc "$hint")" \
            "$(json_esc "$RCLONE_CONF")" \
            "$(json_esc "$conf_perm")" \
            "$conf_ok" \
            "$(json_esc "$safe_remote")" \
            "$remote_ok" \
            "$OFFSITE_KEEP_DAILY" "$OFFSITE_KEEP_WEEKLY" "$OFFSITE_KEEP_MONTHLY" \
            "$bundle_found" \
            "$(json_esc "$b_name")" \
            "$b_size" \
            "$last_json"
    else
        printf '=== 异地备份状态（仅 rclone copy，绝不使用 sync）===\n'
        printf 'rclone 可用: %s %s\n' "$has_rclone" "${rc_ver}"
        [ -n "$hint" ] && printf '安装指引: %s\n' "$hint"
        printf 'rclone.conf: %s (权限: %s, 600合格: %s)\n' "$RCLONE_CONF" "$conf_perm" "$conf_ok"
        printf '远端目标: %s (校验通过: %s)\n' "${safe_remote:-未配置}" "$remote_ok"
        printf '最新加密包: %s (%s bytes)\n' "${b_name:-未找到}" "$b_size"
        printf '保留策略: %s日/%s周/%s月（仅提示，不自动删除远端）\n' "$OFFSITE_KEEP_DAILY" "$OFFSITE_KEEP_WEEKLY" "$OFFSITE_KEEP_MONTHLY"
    fi
}

do_config_show() {
    conf_perm="missing"
    conf_ok="false"
    if conf_perm="$(check_rclone_conf_perm)"; then
        conf_ok="true"
    fi
    safe_remote=""
    remote_ok="false"
    if [ -n "$REMOTE_SPEC" ] && validate_remote_spec "$REMOTE_SPEC"; then
        remote_ok="true"
        safe_remote="$(tm_sanitize_text "$REMOTE_SPEC")"
    elif [ -n "$REMOTE_SPEC" ]; then
        safe_remote="[INVALID_REMOTE]"
    fi

    sanitized_content=""
    if [ -f "$RCLONE_CONF" ] && [ ! -L "$RCLONE_CONF" ]; then
        sanitized_content="$(sanitize_rclone_conf "$RCLONE_CONF")"
    fi

    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"rclone_conf_path":"%s","rclone_conf_perm":"%s","rclone_conf_ok":%s,"remote":"%s","remote_ok":%s,"upload_mode":"copy_only","sanitized_config":"%s","message":"已对凭据字段全量脱敏（不回显 token/secret/pass/key）"}\n' \
            "$(json_esc "$RCLONE_CONF")" \
            "$(json_esc "$conf_perm")" \
            "$conf_ok" \
            "$(json_esc "$safe_remote")" \
            "$remote_ok" \
            "$(json_esc "$sanitized_content")"
    else
        printf '=== 异地备份配置（已脱敏）===\n'
        printf 'rclone.conf: %s (权限: %s, 600合格: %s)\n' "$RCLONE_CONF" "$conf_perm" "$conf_ok"
        printf '远端目标: %s (校验通过: %s)\n' "${safe_remote:-未配置}" "$remote_ok"
        printf '上传模式: copy_only（禁用 sync 与 --delete）\n'
        if [ -n "$sanitized_content" ]; then
            printf '%s\n' "$sanitized_content"
        else
            printf '(配置文件不存在或为空)\n'
        fi
    fi
}

do_retention_hint() {
    bdir="${BACKUP_DIR}/bundles"
    count=0
    if [ -d "$bdir" ]; then
        count="$(ls -1 "${bdir}"/*.tmbundle.enc 2>/dev/null | wc -l | tr -d ' ')"
    fi
    hint_msg="保留策略建议为 ${OFFSITE_KEEP_DAILY}日/${OFFSITE_KEEP_WEEKLY}周/${OFFSITE_KEEP_MONTHLY}月；本工具绝不自动删除远端文件，请人工核对远端目录后按白名单手动清理。"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"auto_delete":false,"keep_daily":%s,"keep_weekly":%s,"keep_monthly":%s,"local_bundle_count":%s,"whitelist_pattern":"^teslamate_bundle_[0-9]{8}_[0-9]{6}\\\\.tmbundle\\\\.enc(\\\\.sha256)?$","message":"%s"}\n' \
            "$OFFSITE_KEEP_DAILY" "$OFFSITE_KEEP_WEEKLY" "$OFFSITE_KEEP_MONTHLY" \
            "$count" "$(json_esc "$hint_msg")"
    else
        printf '=== 远端保留策略提示（不自动删除）===\n'
        printf '建议保留: %s日 / %s周 / %s月\n' "$OFFSITE_KEEP_DAILY" "$OFFSITE_KEEP_WEEKLY" "$OFFSITE_KEEP_MONTHLY"
        printf '本地加密包数量: %s\n' "$count"
        printf '文件白名单正则: ^teslamate_bundle_[0-9]{8}_[0-9]{6}\\.tmbundle\\.enc(\\.sha256)?$\n'
        printf '%s\n' "$hint_msg"
    fi
}

do_upload() {
    # 1. rclone 依赖检查（缺失明说，绝不假装成功）
    if ! rclone_available; then
        msg="$(rclone_install_hint)"
        write_offsite_status "failed" "rclone_missing" "${OFFSITE_FILE:-}" "${REMOTE_SPEC:-}" 0 "$msg"
        emit_error "rclone_missing" "$msg"
    fi

    # 2. rclone.conf 600 权限巡检
    conf_perm=""
    if ! conf_perm="$(check_rclone_conf_perm)"; then
        if [ "$conf_perm" = "missing" ]; then
            msg="未找到 rclone 配置文件: ${RCLONE_CONF}（请先配置并执行 chmod 600 ${RCLONE_CONF}）"
            write_offsite_status "failed" "rclone_conf_missing" "${OFFSITE_FILE:-}" "${REMOTE_SPEC:-}" 0 "$msg"
            emit_error "rclone_conf_missing" "$msg"
        elif [ "$conf_perm" = "symlink" ]; then
            msg="安全拦截：rclone 配置文件禁止为符号链接: ${RCLONE_CONF}"
            write_offsite_status "failed" "rclone_conf_symlink" "${OFFSITE_FILE:-}" "${REMOTE_SPEC:-}" 0 "$msg"
            emit_error "rclone_conf_symlink" "$msg"
        else
            msg="安全拦截：rclone 配置文件权限不安全（当前 ${conf_perm}，必须为 600 或 400）；请执行 chmod 600 ${RCLONE_CONF}"
            write_offsite_status "failed" "rclone_conf_perm" "${OFFSITE_FILE:-}" "${REMOTE_SPEC:-}" 0 "$msg"
            emit_error "rclone_conf_perm" "$msg"
        fi
    fi

    # 3. 远端路径校验（防路径穿越/选项注入/危险字符）
    if ! validate_remote_spec "$REMOTE_SPEC"; then
        msg="安全拦截：远端路径非法（要求 remote:path，禁止 .. 路径穿越、空白与危险字符）"
        write_offsite_status "failed" "invalid_remote" "${OFFSITE_FILE:-}" "[INVALID_REMOTE]" 0 "$msg"
        emit_error "invalid_remote" "$msg"
    fi

    # 4. 重试上限校验
    case "$MAX_RETRIES" in
        ''|*[!0-9]*) emit_error "invalid_retries" "重试次数必须为非负整数" ;;
    esac
    if [ "$MAX_RETRIES" -gt "$HARD_MAX_RETRIES" ]; then
        MAX_RETRIES="$HARD_MAX_RETRIES"
    fi

    # 5. 本地加密包校验
    if ! resolve_local_bundle; then
        msg="未找到有效的本地加密迁移包（要求位于 ${BACKUP_DIR}/bundles/*.tmbundle.enc 且含 Salted__ 头）"
        write_offsite_status "failed" "bundle_not_found" "${OFFSITE_FILE:-}" "$REMOTE_SPEC" 0 "$msg"
        emit_error "bundle_not_found" "$msg"
    fi

    # 6. 互斥锁（避免并发上传）
    if [ "$LOCK_HELD" -eq 0 ]; then
        if ! tm_acquire_lock "offsite"; then
            emit_error "lock_busy" "已有其他异地备份任务正在运行，请稍后重试"
        fi
    fi

    # 7. 执行 rclone copy（硬编码 copy，绝不使用 sync / --delete）
    max_attempts=$((MAX_RETRIES + 1))
    attempt=0
    upload_ok=0
    last_err=""

    while [ "$attempt" -lt "$max_attempts" ]; do
        attempt=$((attempt + 1))
        err_file="${TMPDIR:-/tmp}/tm-offsite-err.$$.${attempt}"
        umask 077
        set -- "$RCLONE_BIN" --config "$RCLONE_CONF" copy "$RESOLVED_BUNDLE" "$REMOTE_SPEC" --retries 1 --contimeout 10s --timeout "${TIMEOUT_SEC}s"
        if [ "$DRY_RUN" -eq 1 ]; then
            set -- "$@" --dry-run
        fi
        if "$@" >/dev/null 2>"$err_file"; then
            # 如有同目录 .sha256 校验文件，一并 copy 上传
            sha_file="${RESOLVED_BUNDLE}.sha256"
            if [ -f "$sha_file" ] && [ ! -L "$sha_file" ]; then
                if [ "$DRY_RUN" -eq 1 ]; then
                    "$RCLONE_BIN" --config "$RCLONE_CONF" copy "$sha_file" "$REMOTE_SPEC" --retries 1 --contimeout 10s --timeout "${TIMEOUT_SEC}s" --dry-run >/dev/null 2>>"$err_file" || true
                else
                    "$RCLONE_BIN" --config "$RCLONE_CONF" copy "$sha_file" "$REMOTE_SPEC" --retries 1 --contimeout 10s --timeout "${TIMEOUT_SEC}s" >/dev/null 2>>"$err_file" || true
                fi
            fi
            rm -f "$err_file"
            upload_ok=1
            break
        else
            last_err="$(cat "$err_file" 2>/dev/null | head -n 5 | tm_sanitize_stream | tr '\n' ' ' || true)"
            rm -f "$err_file"
            if [ "$attempt" -lt "$max_attempts" ] && [ "$RETRY_DELAY" -gt 0 ]; then
                sleep "$RETRY_DELAY"
            fi
        fi
    done

    if [ "$upload_ok" -ne 1 ]; then
        msg="异地上传失败（已达重试上限 ${attempt}/${max_attempts} 次）: ${last_err:-未知错误}"
        write_offsite_status "failed" "upload_failed" "$RESOLVED_BUNDLE_NAME" "$REMOTE_SPEC" "$attempt" "$msg"
        emit_error "upload_failed" "$msg"
    fi

    msg="异地上传成功（仅 rclone copy，远端保留策略 ${OFFSITE_KEEP_DAILY}日/${OFFSITE_KEEP_WEEKLY}周/${OFFSITE_KEEP_MONTHLY}月 仅提示不自动删）"
    [ "$DRY_RUN" -eq 1 ] && msg="演练模式完成（rclone copy --dry-run，未实际上传）"
    write_offsite_status "ok" "ok" "$RESOLVED_BUNDLE_NAME" "$REMOTE_SPEC" "$attempt" "$msg"

    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"action":"upload","upload_mode":"copy_only","dry_run":%s,"file":"%s","size_bytes":%s,"remote":"%s","attempts":%s,"retention_auto_delete":false,"message":"%s"}\n' \
            "$( [ "$DRY_RUN" -eq 1 ] && printf 'true' || printf 'false' )" \
            "$(json_esc "$RESOLVED_BUNDLE_NAME")" \
            "$RESOLVED_BUNDLE_SIZE" \
            "$(json_esc "$REMOTE_SPEC")" \
            "$attempt" \
            "$(json_esc "$msg")"
    else
        printf '[OK] %s: %s -> %s (尝试 %s 次)\n' "$msg" "$RESOLVED_BUNDLE_NAME" "$REMOTE_SPEC" "$attempt"
    fi
}

# 解析参数
while [ $# -gt 0 ]; do
    case "$1" in
        --status) ACTION="status"; shift ;;
        --config-show) ACTION="config_show"; shift ;;
        --upload) ACTION="upload"; shift ;;
        --retention-hint) ACTION="retention_hint"; shift ;;
        --config) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --config"; CONFIG_FILE="$2"; load_safe_env "$CONFIG_FILE"; shift 2 ;;
        --backup-dir) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --backup-dir"; BACKUP_DIR="$2"; shift 2 ;;
        --rclone-conf) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --rclone-conf"; RCLONE_CONF="$2"; shift 2 ;;
        --remote) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --remote"; REMOTE_SPEC="$2"; shift 2 ;;
        --file) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --file"; OFFSITE_FILE="$2"; shift 2 ;;
        --retries) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --retries"; MAX_RETRIES="$2"; shift 2 ;;
        --retry-delay) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --retry-delay"; RETRY_DELAY="$2"; shift 2 ;;
        --timeout) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --timeout"; TIMEOUT_SEC="$2"; shift 2 ;;
        --status-file) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --status-file"; OFFSITE_STATUS_FILE="$2"; shift 2 ;;
        --alert-hook) [ $# -ge 2 ] || emit_error "bad_arg" "缺少 --alert-hook"; OFFSITE_ALERT_HOOK="$2"; shift 2 ;;
        --lock-held) LOCK_HELD=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) emit_error "bad_arg" "不支持的参数: $1" ;;
    esac
done

load_safe_env "$CONFIG_FILE"
# 若命令行未显式覆盖，支持环境变量 RCLONE_CONFIG / OFFSITE_REMOTE 兜底

case "$ACTION" in
    status) do_status ;;
    config_show) do_config_show ;;
    upload) do_upload ;;
    retention_hint) do_retention_hint ;;
    '')
        usage
        exit 1
        ;;
esac
