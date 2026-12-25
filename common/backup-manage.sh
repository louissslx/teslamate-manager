#!/bin/sh
# 备份列表、7日+4周+3月保留策略（含 dry-run 预览）、星标锁定/解锁、定时备份（cron）与多重确认删除脚本
# 安全约束：
# 1. 严防路径穿越：操作目标必须匹配 ^teslamate_[0-9]{8}_[0-9]{6}\.dump$ 且位于真实备份目录内
# 2. 删除必须多重确认（--confirm-name 匹配文件名 + --confirm-token DELETE），已锁定备份须先解锁
# 3. 保留策略（7日+4周+3月）仅清理未锁定（pinned=0）的自动备份（source=auto），三件套 .dump/.sha256/.meta 原子删
# 4. 手动备份（source=manual）、已锁定备份（pinned=1）及无 source 字段的旧格式备份（保守按 manual）永不自动删除
# 5. 定时任务与手动备份共用 backup.sh 互斥锁，防并发写坏备份

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/teslamate-onekey}"
SCRIPTS_DIR="${SCRIPTS_DIR:-$SCRIPT_DIR}"
CRONTAB_FILE="${CRONTAB_FILE:-${TM_CRONTAB_FILE:-/etc/crontabs/root}}"
BACKUP_STATUS_FILE="${BACKUP_STATUS_FILE:-/etc/teslamate-onekey/backup-status.json}"
CRON_MARKER="# teslamate-onekey-auto-backup"
OLD_DAYS_THRESHOLD=7

ACTION=""
DEL_FILE=""
CONFIRM_NAME=""
CONFIRM_TOKEN=""
PIN_VALUE=""
DRY_RUN=0
LOCK_HELD=0
CRON_ENABLED="0"
CRON_HOUR="3"
CRON_MINUTE="30"
CRON_WEEKDAY="*"
KEEP_COUNT="7"
KEEP_DAILY="${BACKUP_KEEP_DAILY:-7}"
KEEP_WEEKLY="${BACKUP_KEEP_WEEKLY:-4}"
KEEP_MONTHLY="${BACKUP_KEEP_MONTHLY:-3}"

emit_err() {
    now="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '{"ok":false,"error":"%s","checked_at":"%s"}\n' "$(tm_json_escape "$1")" "$now"
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --list) ACTION="list"; shift ;;
        --get-schedule) ACTION="get_schedule"; shift ;;
        --set-schedule) ACTION="set_schedule"; shift ;;
        --delete) ACTION="delete"; shift ;;
        --pin) ACTION="pin"; shift ;;
        --prune) ACTION="prune"; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --lock-held) LOCK_HELD=1; shift ;;
        --backup-dir) [ $# -ge 2 ] || emit_err "缺少 --backup-dir"; BACKUP_DIR="$2"; shift 2 ;;
        --config) [ $# -ge 2 ] || emit_err "缺少 --config"; CONFIG_FILE="$2"; shift 2 ;;
        --scripts-dir) [ $# -ge 2 ] || emit_err "缺少 --scripts-dir"; SCRIPTS_DIR="$2"; shift 2 ;;
        --status-file) [ $# -ge 2 ] || emit_err "缺少 --status-file"; BACKUP_STATUS_FILE="$2"; shift 2 ;;
        --file) [ $# -ge 2 ] || emit_err "缺少 --file"; DEL_FILE="$2"; shift 2 ;;
        --pinned) [ $# -ge 2 ] || emit_err "缺少 --pinned"; PIN_VALUE="$2"; shift 2 ;;
        --confirm-name) [ $# -ge 2 ] || emit_err "缺少 --confirm-name"; CONFIRM_NAME="$2"; shift 2 ;;
        --confirm-token) [ $# -ge 2 ] || emit_err "缺少 --confirm-token"; CONFIRM_TOKEN="$2"; shift 2 ;;
        --enabled) [ $# -ge 2 ] || emit_err "缺少 --enabled"; CRON_ENABLED="$2"; shift 2 ;;
        --hour) [ $# -ge 2 ] || emit_err "缺少 --hour"; CRON_HOUR="$2"; shift 2 ;;
        --minute) [ $# -ge 2 ] || emit_err "缺少 --minute"; CRON_MINUTE="$2"; shift 2 ;;
        --weekday) [ $# -ge 2 ] || emit_err "缺少 --weekday"; CRON_WEEKDAY="$2"; shift 2 ;;
        --keep-count) [ $# -ge 2 ] || emit_err "缺少 --keep-count"; KEEP_COUNT="$2"; shift 2 ;;
        --keep-daily) [ $# -ge 2 ] || emit_err "缺少 --keep-daily"; KEEP_DAILY="$2"; shift 2 ;;
        --keep-weekly) [ $# -ge 2 ] || emit_err "缺少 --keep-weekly"; KEEP_WEEKLY="$2"; shift 2 ;;
        --keep-monthly) [ $# -ge 2 ] || emit_err "缺少 --keep-monthly"; KEEP_MONTHLY="$2"; shift 2 ;;
        --json) shift ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

tm_assert_not_web_dir "$BACKUP_DIR" || emit_err "安全拦截：备份目录禁止在 Web 目录下"

config_get_val() {
    ckey="$1"
    [ -f "$CONFIG_FILE" ] || return 1
    cval="$(awk -F '=' -v k="$ckey" '
        $0 ~ /^[[:space:]]*#/ || $0 ~ /^[[:space:]]*$/ { next }
        $1 == k { sub(/^[^=]*=/, ""); gsub(/\r$/, ""); gsub(/^["'"'"']|["'"'"']$/, ""); print; exit }
    ' "$CONFIG_FILE" 2>/dev/null || true)"
    [ -n "$cval" ] && printf '%s' "$cval"
}

uci_get_val() {
    ukey="$1"
    udef="$2"
    ekey="$(printf '%s' "$ukey" | tr '[:lower:]' '[:upper:]')"
    eval "eval_v=\${${ekey}:-}"
    if [ -n "$eval_v" ]; then
        printf '%s' "$eval_v"
        return 0
    fi
    if command -v uci >/dev/null 2>&1; then
        uval="$(uci -q get "teslamate.main.${ukey}" 2>/dev/null || true)"
        if [ -n "$uval" ]; then
            printf '%s' "$uval"
            return 0
        fi
    fi
    cval="$(config_get_val "$ekey" || true)"
    if [ -n "$cval" ]; then
        printf '%s' "$cval"
        return 0
    fi
    printf '%s' "$udef"
}

validate_backup_dump_name() {
    fname="$1"
    tm_validate_safe_filename "$fname" || return 1
    printf '%s' "$fname" | grep -Eq '^teslamate_[0-9]{8}_[0-9]{6}\.dump$'
}

meta_get() {
    mfile="$1"
    mkey="$2"
    [ -f "$mfile" ] || return 0
    awk -F '=' -v k="$mkey" '
        $0 == "---table_stats---" { exit }
        $1 == k { sub(/^[^=]*=/, ""); gsub(/\r$/, ""); print; exit }
    ' "$mfile" 2>/dev/null || true
}

# 旧格式无 source 字段时保守按 manual 处理，永不自动删
resolve_source_info() {
    mfile="$1"
    raw_src="$(meta_get "$mfile" source)"
    case "$raw_src" in
        auto)
            META_SOURCE="auto"
            META_SOURCE_LEGACY="false"
            ;;
        manual)
            META_SOURCE="manual"
            META_SOURCE_LEGACY="false"
            ;;
        *)
            META_SOURCE="manual"
            META_SOURCE_LEGACY="true"
            ;;
    esac
    raw_pin="$(meta_get "$mfile" pinned)"
    if [ "$raw_pin" = "1" ]; then
        META_PINNED="1"
    else
        META_PINNED="0"
    fi
    META_TAG="$(meta_get "$mfile" tag)"
    raw_ver="$(meta_get "$mfile" verified)"
    case "$raw_ver" in
        ok|failed) META_VERIFIED="$raw_ver" ;;
        *) META_VERIFIED="unknown" ;;
    esac
}

# 7日 + 4周 + 3月 GFS 保留策略计算器（纯 POSIX sh + awk，不依赖 GNU date -d / python）
# 输出格式每行：ACTION|bname|size_bytes|created_at|source|pinned|reason
# ACTION: PROTECT | KEEP | DELETE
evaluate_retention_plan() {
    eval_dir="$1"
    kd="$2"
    kw="$3"
    km="$4"
    [ -d "$eval_dir" ] || return 0

    real_eval_dir="$(cd "$eval_dir" && pwd -P)"
    # 列出标准命名且为普通文件（非软链）的备份，按文件名倒序（最新在前）
    candidates=""
    for f in "${real_eval_dir}"/teslamate_*.dump; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        bn="$(basename "$f")"
        validate_backup_dump_name "$bn" || continue
        candidates="${candidates}${bn}
"
    done
    [ -n "$candidates" ] || return 0

    printf '%s' "$candidates" | sort -r | while IFS= read -r bn; do
        [ -n "$bn" ] || continue
        f="${real_eval_dir}/${bn}"
        sz="$(wc -c < "$f" 2>/dev/null | tr -d ' ' || echo 0)"
        tm_validate_positive_int "$sz" || sz=0
        # 从文件名提取 YYYYMMDD 与 HHMMSS
        ts_part="${bn#teslamate_}"
        ts_part="${ts_part%.dump}"
        ymd="${ts_part%_*}"
        hms="${ts_part#*_}"
        c_at="$(meta_get "${f}.meta" created_at)"
        if [ -z "$c_at" ]; then
            c_at="$(printf '%s-%s-%s %s:%s:%s' \
                "$(printf '%s' "$ymd" | cut -c1-4)" \
                "$(printf '%s' "$ymd" | cut -c5-6)" \
                "$(printf '%s' "$ymd" | cut -c7-8)" \
                "$(printf '%s' "$hms" | cut -c1-2)" \
                "$(printf '%s' "$hms" | cut -c3-4)" \
                "$(printf '%s' "$hms" | cut -c5-6)")"
        fi
        resolve_source_info "${f}.meta"
        printf '%s|%s|%s|%s|%s|%s|%s\n' "$bn" "$ymd" "$sz" "$c_at" "$META_SOURCE" "$META_PINNED" "$META_SOURCE_LEGACY"
    done | awk -F '|' -v kd="$kd" -v kw="$kw" -v km="$km" '
        function jdn(y, m, d,   a, yy, mm) {
            a = int((14 - m) / 12)
            yy = y + 4800 - a
            mm = m + 12 * a - 3
            return d + int((153 * mm + 2) / 5) + 365 * yy + int(yy / 4) - int(yy / 100) + int(yy / 400) - 32045
        }
        function iso_week_key(y, m, d,   jd, dow, thu_jd, wy, jan1_jd, wnum) {
            jd = jdn(y, m, d)
            dow = (jd % 7) + 1
            thu_jd = jd + (4 - dow)
            wy = y
            if (thu_jd < jdn(y, 1, 1)) {
                wy = y - 1
            } else if (thu_jd >= jdn(y + 1, 1, 1)) {
                wy = y + 1
            }
            jan1_jd = jdn(wy, 1, 1)
            wnum = int((thu_jd - jan1_jd) / 7) + 1
            return sprintf("%04d-W%02d", wy, wnum)
        }
        BEGIN {
            day_cnt = 0
            week_cnt = 0
            month_cnt = 0
        }
        {
            bn = $1; ymd = $2; sz = $3; cat = $4; src = $5; pin = $6; leg = $7
            if (pin == "1") {
                printf "PROTECT|%s|%s|%s|%s|%s|pinned\n", bn, sz, cat, src, pin
                next
            }
            if (src != "auto") {
                r = (leg == "true") ? "legacy_manual" : "manual"
                printf "PROTECT|%s|%s|%s|%s|%s|%s\n", bn, sz, cat, src, pin, r
                next
            }
            y = substr(ymd, 1, 4) + 0
            m = substr(ymd, 5, 2) + 0
            d = substr(ymd, 7, 2) + 0
            day_k = sprintf("%04d-%02d-%02d", y, m, d)
            week_k = iso_week_key(y, m, d)
            month_k = sprintf("%04d-%02d", y, m)

            reasons = ""
            if (kd > 0 && !(day_k in seen_day) && day_cnt < kd) {
                seen_day[day_k] = 1
                day_cnt++
                reasons = (reasons == "") ? "daily" : (reasons ",daily")
            }
            if (kw > 0 && !(week_k in seen_week) && week_cnt < kw) {
                seen_week[week_k] = 1
                week_cnt++
                reasons = (reasons == "") ? "weekly" : (reasons ",weekly")
            }
            if (km > 0 && !(month_k in seen_month) && month_cnt < km) {
                seen_month[month_k] = 1
                month_cnt++
                reasons = (reasons == "") ? "monthly" : (reasons ",monthly")
            }
            if (reasons != "") {
                printf "KEEP|%s|%s|%s|%s|%s|%s\n", bn, sz, cat, src, pin, reasons
            } else {
                printf "DELETE|%s|%s|%s|%s|%s|exceeds_policy\n", bn, sz, cat, src, pin
            }
        }
    '
}

read_last_backup_status_json() {
    st_file="$BACKUP_STATUS_FILE"
    if [ ! -f "$st_file" ] && [ -f "${BACKUP_DIR}/.backup-status.json" ]; then
        st_file="${BACKUP_DIR}/.backup-status.json"
    fi
    if [ -f "$st_file" ] && [ ! -L "$st_file" ]; then
        raw="$(tr '\n\r' '  ' < "$st_file" 2>/dev/null || true)"
        case "$raw" in
            '{'*'}'*) printf '%s' "$raw"; return 0 ;;
        esac
    fi
    printf 'null'
}

do_list() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    now_epoch="$(date +%s)"
    locked="false"
    tm_is_locked "backup" && locked="true"

    free_mb="未知"
    if [ -d "$BACKUP_DIR" ]; then
        f_val="$(df -Pm "$BACKUP_DIR" 2>/dev/null | awk 'NR==2 {print $4}' || true)"
        tm_validate_positive_int "${f_val:-}" && free_mb="$f_val"
    fi

    kd="$KEEP_DAILY"; kw="$KEEP_WEEKLY"; km="$KEEP_MONTHLY"
    tm_validate_positive_int "$kd" || kd=7
    tm_validate_positive_int "$kw" || kw=4
    tm_validate_positive_int "$km" || km=3

    plan_text="$(evaluate_retention_plan "$BACKUP_DIR" "$kd" "$kw" "$km" || true)"

    items=""
    total=0
    total_bytes=0
    prune_candidate_count=0
    if [ -d "$BACKUP_DIR" ]; then
        real_dir="$(cd "$BACKUP_DIR" && pwd -P)"
        # 按文件名倒序（最新在前）遍历
        for bn in $(for f in "${real_dir}"/teslamate_*.dump; do
            [ -f "$f" ] && [ ! -L "$f" ] || continue
            b="$(basename "$f")"
            validate_backup_dump_name "$b" && printf '%s\n' "$b"
        done | sort -r); do
            f="${real_dir}/${bn}"
            [ -f "$f" ] || continue
            total=$((total + 1))
            size_b="$(wc -c < "$f" 2>/dev/null | tr -d ' ' || echo 0)"
            tm_validate_positive_int "$size_b" || size_b=0
            sha_b=0; meta_b=0
            [ -f "${f}.sha256" ] && sha_b="$(wc -c < "${f}.sha256" 2>/dev/null | tr -d ' ' || echo 0)"
            [ -f "${f}.meta" ] && meta_b="$(wc -c < "${f}.meta" 2>/dev/null | tr -d ' ' || echo 0)"
            tm_validate_positive_int "$sha_b" || sha_b=0
            tm_validate_positive_int "$meta_b" || meta_b=0
            total_bytes=$((total_bytes + size_b + sha_b + meta_b))

            mtime_epoch="$(stat -c '%Y' "$f" 2>/dev/null || echo 0)"
            created_at="$(meta_get "${f}.meta" created_at)"
            pg_ver="$(meta_get "${f}.meta" postgres_version)"
            [ -n "$pg_ver" ] || pg_ver="未知"
            if [ -z "$created_at" ] && tm_validate_positive_int "$mtime_epoch" && [ "$mtime_epoch" -gt 0 ]; then
                # BusyBox date 未必支持 @epoch：退回 stat 人类可读时间，再不行才未知
                created_at="$(date -d "@${mtime_epoch}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || stat -c '%y' "$f" 2>/dev/null | cut -d. -f1 || echo '未知')"
                [ -n "$created_at" ] || created_at="未知"
            fi
            [ -n "$created_at" ] || created_at="未知"

            has_sha="false"
            [ -f "${f}.sha256" ] && has_sha="true"

            resolve_source_info "${f}.meta"
            pinned_json="false"
            [ "$META_PINNED" = "1" ] && pinned_json="true"

            plan_line="$(printf '%s\n' "$plan_text" | awk -F '|' -v target="$bn" '$2 == target {print $1 "|" $7; exit}')"
            plan_act="${plan_line%%|*}"
            plan_rsn="${plan_line#*|}"
            will_prune="false"
            if [ "$plan_act" = "DELETE" ]; then
                will_prune="true"
                prune_candidate_count=$((prune_candidate_count + 1))
            fi

            age_days="-1"
            is_old="false"
            old_reason=""
            if tm_validate_positive_int "$mtime_epoch" && [ "$mtime_epoch" -gt 0 ]; then
                diff_s=$((now_epoch - mtime_epoch))
                [ "$diff_s" -lt 0 ] && diff_s=0
                age_days=$((diff_s / 86400))
                if [ "$age_days" -ge "$OLD_DAYS_THRESHOLD" ]; then
                    is_old="true"
                    old_reason="已超过 ${OLD_DAYS_THRESHOLD} 天"
                fi
            fi

            entry="$(printf '{"name":"%s","size_bytes":%s,"created_at":"%s","postgres_version":"%s","has_sha256":%s,"age_days":%s,"is_old":%s,"old_reason":"%s","source":"%s","source_legacy":%s,"pinned":%s,"tag":"%s","verified":"%s","will_prune":%s,"retention_reason":"%s"}' \
                "$(tm_json_escape "$bn")" \
                "$size_b" \
                "$(tm_json_escape "$created_at")" \
                "$(tm_json_escape "$pg_ver")" \
                "$has_sha" \
                "$age_days" \
                "$is_old" \
                "$(tm_json_escape "$old_reason")" \
                "$(tm_json_escape "$META_SOURCE")" \
                "$META_SOURCE_LEGACY" \
                "$pinned_json" \
                "$(tm_json_escape "$META_TAG")" \
                "$(tm_json_escape "$META_VERIFIED")" \
                "$will_prune" \
                "$(tm_json_escape "$plan_rsn")")"
            if [ -z "$items" ]; then
                items="$entry"
            else
                items="${items},${entry}"
            fi
        done
    fi

    # 读取定时清理计划供前端显示“下次清理”
    cron_en="$(uci_get_val backup_cron_enabled 0)"
    cron_hr="$(uci_get_val backup_cron_hour 3)"
    cron_mn="$(uci_get_val backup_cron_minute 30)"
    cron_wd="$(uci_get_val backup_cron_weekday '*')"
    cron_active="false"
    if [ -f "$CRONTAB_FILE" ] && grep -qF "$CRON_MARKER" "$CRONTAB_FILE" 2>/dev/null; then
        cron_active="true"
    elif [ "$cron_en" = "1" ]; then
        cron_active="true"
    fi

    last_status_json="$(read_last_backup_status_json)"

    printf '{"ok":true,"checked_at":"%s","backup_dir":"%s","free_mb":"%s","total_bytes":%s,"backup_locked":%s,"total":%s,"prune_candidate_count":%s,"retention_policy":{"daily":%s,"weekly":%s,"monthly":%s},"next_prune":{"cron_active":%s,"hour":"%s","minute":"%s","weekday":"%s"},"last_backup_status":%s,"items":[%s]}\n' \
        "$checked_at" \
        "$(tm_json_escape "$BACKUP_DIR")" \
        "$(tm_json_escape "$free_mb")" \
        "$total_bytes" \
        "$locked" \
        "$total" \
        "$prune_candidate_count" \
        "$kd" \
        "$kw" \
        "$km" \
        "$cron_active" \
        "$(tm_json_escape "$cron_hr")" \
        "$(tm_json_escape "$cron_mn")" \
        "$(tm_json_escape "$cron_wd")" \
        "$last_status_json" \
        "$items"
}

do_pin() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    validate_backup_dump_name "$DEL_FILE" || emit_err "安全拦截：非法文件名（仅允许标准 teslamate_*.dump）"
    case "$PIN_VALUE" in
        1|true) PIN_VALUE="1" ;;
        0|false) PIN_VALUE="0" ;;
        *) emit_err "pinned 参数非法（仅限 0 或 1）" ;;
    esac

    [ -d "$BACKUP_DIR" ] || emit_err "备份目录不存在: $BACKUP_DIR"
    real_dir="$(cd "$BACKUP_DIR" && pwd -P)"
    target="${real_dir}/${DEL_FILE}"
    if [ ! -f "$target" ] || [ -L "$target" ]; then
        emit_err "目标备份文件不存在或为符号链接: $DEL_FILE"
    fi

    if [ "$LOCK_HELD" -eq 0 ]; then
        if ! tm_acquire_lock "backup"; then
            emit_err "当前有备份或升级任务正在运行，请稍后再修改锁定状态"
        fi
        trap 'tm_release_lock' EXIT
    fi

    meta_file="${target}.meta"
    tmp_meta="${meta_file}.pin_tmp.$$"
    umask 077
    if [ -f "$meta_file" ] && [ ! -L "$meta_file" ]; then
        resolve_source_info "$meta_file"
        awk -v new_pin="$PIN_VALUE" -v def_src="$META_SOURCE" '
            BEGIN { seen_pin = 0; seen_src = 0; in_stats = 0 }
            $0 == "---table_stats---" {
                if (!seen_src) { print "source=" def_src; seen_src = 1 }
                if (!seen_pin) { print "pinned=" new_pin; seen_pin = 1 }
                in_stats = 1
                print
                next
            }
            !in_stats && /^source=/ { seen_src = 1; print; next }
            !in_stats && /^pinned=/ { print "pinned=" new_pin; seen_pin = 1; next }
            { print }
            END {
                if (!in_stats) {
                    if (!seen_src) print "source=" def_src
                    if (!seen_pin) print "pinned=" new_pin
                }
            }
        ' "$meta_file" > "$tmp_meta"
    else
        {
            printf 'backup_file=%s\n' "$target"
            printf 'source=manual\n'
            printf 'pinned=%s\n' "$PIN_VALUE"
        } > "$tmp_meta"
    fi
    chmod 600 "$tmp_meta"
    mv "$tmp_meta" "$meta_file"
    chmod 600 "$meta_file"

    pin_bool="false"
    msg="已取消星标锁定"
    if [ "$PIN_VALUE" = "1" ]; then
        pin_bool="true"
        msg="已星标锁定（永不自动清理）"
    fi
    printf '{"ok":true,"checked_at":"%s","file":"%s","pinned":%s,"message":"%s"}\n' \
        "$checked_at" \
        "$(tm_json_escape "$DEL_FILE")" \
        "$pin_bool" \
        "$(tm_json_escape "$msg")"
}

do_prune() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    tm_validate_positive_int "$KEEP_DAILY" || emit_err "keep-daily 必须为非负整数"
    tm_validate_positive_int "$KEEP_WEEKLY" || emit_err "keep-weekly 必须为非负整数"
    tm_validate_positive_int "$KEEP_MONTHLY" || emit_err "keep-monthly 必须为非负整数"

    [ -d "$BACKUP_DIR" ] || {
        printf '{"ok":true,"checked_at":"%s","dry_run":%s,"policy":{"daily":%s,"weekly":%s,"monthly":%s},"total_count":0,"protected_count":0,"keep_count":0,"delete_count":0,"reclaim_bytes":0,"to_delete":[]}\n' \
            "$checked_at" "$([ "$DRY_RUN" -eq 1 ] && echo true || echo false)" "$KEEP_DAILY" "$KEEP_WEEKLY" "$KEEP_MONTHLY"
        return 0
    }
    real_dir="$(cd "$BACKUP_DIR" && pwd -P)"

    if [ "$DRY_RUN" -eq 0 ] && [ "$LOCK_HELD" -eq 0 ]; then
        if ! tm_acquire_lock "backup"; then
            emit_err "当前有备份或升级任务正在运行，暂不执行自动清理（互斥锁保护）"
        fi
        trap 'tm_release_lock' EXIT
    fi

    plan_text="$(evaluate_retention_plan "$real_dir" "$KEEP_DAILY" "$KEEP_WEEKLY" "$KEEP_MONTHLY" || true)"

    total_count=0
    protected_count=0
    keep_count=0
    delete_count=0
    reclaim_bytes=0
    del_items=""

    if [ -n "$plan_text" ]; then
        # 使用临时文件避免 subshell 丢失计数变量
        tmp_plan="${real_dir}/.tm_prune_plan.$$"
        umask 077
        printf '%s\n' "$plan_text" > "$tmp_plan"
        while IFS='|' read -r act bn sz cat src pin rsn; do
            [ -n "$act" ] || continue
            total_count=$((total_count + 1))
            case "$act" in
                PROTECT) protected_count=$((protected_count + 1)) ;;
                KEEP)    keep_count=$((keep_count + 1)) ;;
                DELETE)
                    # 二次防线：仅允许删标准命名、真实目录内、非软链、source=auto 且 pinned!=1
                    validate_backup_dump_name "$bn" || continue
                    target="${real_dir}/${bn}"
                    [ -f "$target" ] && [ ! -L "$target" ] || continue
                    resolve_source_info "${target}.meta"
                    if [ "$META_SOURCE" != "auto" ] || [ "$META_PINNED" = "1" ]; then
                        protected_count=$((protected_count + 1))
                        continue
                    fi
                    sha_b=0; meta_b=0
                    [ -f "${target}.sha256" ] && sha_b="$(wc -c < "${target}.sha256" 2>/dev/null | tr -d ' ' || echo 0)"
                    [ -f "${target}.meta" ] && meta_b="$(wc -c < "${target}.meta" 2>/dev/null | tr -d ' ' || echo 0)"
                    tm_validate_positive_int "$sz" || sz=0
                    tm_validate_positive_int "$sha_b" || sha_b=0
                    tm_validate_positive_int "$meta_b" || meta_b=0
                    item_total_b=$((sz + sha_b + meta_b))

                    if [ "$DRY_RUN" -eq 0 ]; then
                        # 三件套原子删（.dump / .sha256 / .meta 同删）
                        rm -f "$target" "${target}.sha256" "${target}.meta"
                    fi

                    delete_count=$((delete_count + 1))
                    reclaim_bytes=$((reclaim_bytes + item_total_b))
                    entry="$(printf '{"name":"%s","created_at":"%s","size_bytes":%s,"source":"%s","reason":"%s"}' \
                        "$(tm_json_escape "$bn")" \
                        "$(tm_json_escape "$cat")" \
                        "$item_total_b" \
                        "$(tm_json_escape "$src")" \
                        "$(tm_json_escape "$rsn")")"
                    if [ -z "$del_items" ]; then
                        del_items="$entry"
                    else
                        del_items="${del_items},${entry}"
                    fi
                    ;;
            esac
        done < "$tmp_plan"
        rm -f "$tmp_plan" 2>/dev/null || true
    fi

    printf '{"ok":true,"checked_at":"%s","dry_run":%s,"policy":{"daily":%s,"weekly":%s,"monthly":%s},"total_count":%s,"protected_count":%s,"keep_count":%s,"delete_count":%s,"reclaim_bytes":%s,"to_delete":[%s]}\n' \
        "$checked_at" \
        "$([ "$DRY_RUN" -eq 1 ] && echo true || echo false)" \
        "$KEEP_DAILY" \
        "$KEEP_WEEKLY" \
        "$KEEP_MONTHLY" \
        "$total_count" \
        "$protected_count" \
        "$keep_count" \
        "$delete_count" \
        "$reclaim_bytes" \
        "$del_items"
}

do_get_schedule() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    en="$(uci_get_val backup_cron_enabled 0)"
    hr="$(uci_get_val backup_cron_hour 3)"
    mn="$(uci_get_val backup_cron_minute 30)"
    wd="$(uci_get_val backup_cron_weekday '*')"
    kc="$(uci_get_val backup_keep_count 7)"

    cron_active="false"
    cron_line=""
    if [ -f "$CRONTAB_FILE" ]; then
        cron_line="$(grep -F "$CRON_MARKER" "$CRONTAB_FILE" 2>/dev/null | head -n 1 || true)"
        [ -n "$cron_line" ] && cron_active="true"
    fi

    cron_available="false"
    if [ -x /etc/init.d/cron ] || [ -d /etc/crontabs ] || command -v crontab >/dev/null 2>&1; then
        cron_available="true"
    fi

    printf '{"ok":true,"checked_at":"%s","enabled":%s,"hour":"%s","minute":"%s","weekday":"%s","keep_count":%s,"retention_policy":{"daily":%s,"weekly":%s,"monthly":%s},"cron_available":%s,"cron_active":%s,"cron_line":"%s"}\n' \
        "$checked_at" \
        "$([ "$en" = "1" ] && echo true || echo false)" \
        "$(tm_json_escape "$hr")" \
        "$(tm_json_escape "$mn")" \
        "$(tm_json_escape "$wd")" \
        "${kc:-7}" \
        "$KEEP_DAILY" \
        "$KEEP_WEEKLY" \
        "$KEEP_MONTHLY" \
        "$cron_available" \
        "$cron_active" \
        "$(tm_json_escape "$cron_line")"
}

do_set_schedule() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    case "$CRON_ENABLED" in
        0|1|true|false) ;;
        *) emit_err "enabled 参数非法（仅限 0 或 1）" ;;
    esac
    [ "$CRON_ENABLED" = "true" ] && CRON_ENABLED="1"
    [ "$CRON_ENABLED" = "false" ] && CRON_ENABLED="0"

    tm_validate_positive_int "$CRON_HOUR" && [ "$CRON_HOUR" -ge 0 ] && [ "$CRON_HOUR" -le 23 ] || emit_err "小时必须为 0-23 整数"
    tm_validate_positive_int "$CRON_MINUTE" && [ "$CRON_MINUTE" -ge 0 ] && [ "$CRON_MINUTE" -le 59 ] || emit_err "分钟必须为 0-59 整数"
    case "$CRON_WEEKDAY" in
        '*'|0|1|2|3|4|5|6) ;;
        *) emit_err "星期参数非法（仅限 * 或 0-6）" ;;
    esac
    tm_validate_positive_int "$KEEP_COUNT" && [ "$KEEP_COUNT" -ge 1 ] && [ "$KEEP_COUNT" -le 90 ] || emit_err "保留份数必须为 1-90 整数"

    # 写入 UCI（若宿主机支持）
    if command -v uci >/dev/null 2>&1; then
        uci set "teslamate.main.backup_cron_enabled=${CRON_ENABLED}"
        uci set "teslamate.main.backup_cron_hour=${CRON_HOUR}"
        uci set "teslamate.main.backup_cron_minute=${CRON_MINUTE}"
        uci set "teslamate.main.backup_cron_weekday=${CRON_WEEKDAY}"
        uci set "teslamate.main.backup_keep_count=${KEEP_COUNT}"
        uci commit teslamate
    fi

    # 落地 cron 文件（OpenWrt 默认 /etc/crontabs/root，通用 NAS 可由 CRONTAB_FILE / TM_CRONTAB_FILE 指定）
    cron_dir="$(dirname "$CRONTAB_FILE")"
    if [ ! -d "$cron_dir" ]; then
        if command -v uci >/dev/null 2>&1; then
            emit_err "系统缺少 cron 目录 ($cron_dir)，无法落地定时任务（UCI 配置已保存）"
        else
            emit_err "系统缺少 cron 目录 ($cron_dir)，请通过 CRONTAB_FILE/TM_CRONTAB_FILE 指定宿主机 cron 文件路径"
        fi
    fi

    tmp_cron="${CRONTAB_FILE}.tm_tmp.$$"
    umask 077
    if [ -f "$CRONTAB_FILE" ]; then
        grep -vF "$CRON_MARKER" "$CRONTAB_FILE" > "$tmp_cron" 2>/dev/null || : > "$tmp_cron"
    else
        : > "$tmp_cron"
    fi

    new_line=""
    if [ "$CRON_ENABLED" = "1" ]; then
        new_line="${CRON_MINUTE} ${CRON_HOUR} * * ${CRON_WEEKDAY} /bin/sh ${SCRIPTS_DIR}/backup.sh --source auto --config ${CONFIG_FILE} --backup-dir ${BACKUP_DIR} --keep-daily ${KEEP_DAILY} --keep-weekly ${KEEP_WEEKLY} --keep-monthly ${KEEP_MONTHLY} --non-interactive >/dev/null 2>&1 ${CRON_MARKER}"
        printf '%s\n' "$new_line" >> "$tmp_cron"
    fi
    mv "$tmp_cron" "$CRONTAB_FILE"
    chmod 600 "$CRONTAB_FILE" 2>/dev/null || true

    if [ -x /etc/init.d/cron ]; then
        /etc/init.d/cron reload >/dev/null 2>&1 || /etc/init.d/cron restart >/dev/null 2>&1 || true
    fi

    msg="定时备份已关闭并从 cron 移除"
    [ "$CRON_ENABLED" = "1" ] && msg="定时备份已开启并写入 cron（7日+4周+3月自动保留策略，手动/锁定备份永不自动删）"

    printf '{"ok":true,"checked_at":"%s","enabled":%s,"hour":"%s","minute":"%s","weekday":"%s","keep_count":%s,"retention_policy":{"daily":%s,"weekly":%s,"monthly":%s},"cron_line":"%s","message":"%s"}\n' \
        "$checked_at" \
        "$([ "$CRON_ENABLED" = "1" ] && echo true || echo false)" \
        "$CRON_HOUR" \
        "$CRON_MINUTE" \
        "$CRON_WEEKDAY" \
        "$KEEP_COUNT" \
        "$KEEP_DAILY" \
        "$KEEP_WEEKLY" \
        "$KEEP_MONTHLY" \
        "$(tm_json_escape "$new_line")" \
        "$(tm_json_escape "$msg")"
}

do_delete() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    # 多重确认校验
    [ "$CONFIRM_TOKEN" = "DELETE" ] || emit_err "安全拦截：缺少确认口令（confirm_token 必须为 DELETE）"
    [ -n "$DEL_FILE" ] && [ "$DEL_FILE" = "$CONFIRM_NAME" ] || emit_err "安全拦截：二次确认文件名不匹配，已拒绝删除"

    # 严防路径穿越：只允许标准命名 teslamate_YYYYMMDD_HHMMSS.dump
    validate_backup_dump_name "$DEL_FILE" || emit_err "安全拦截：非法文件名（仅允许标准格式的 teslamate_*.dump 备份文件）"

    [ -d "$BACKUP_DIR" ] || emit_err "备份目录不存在: $BACKUP_DIR"
    real_dir="$(cd "$BACKUP_DIR" && pwd -P)"
    target="${real_dir}/${DEL_FILE}"

    if [ ! -f "$target" ] || [ -L "$target" ]; then
        emit_err "目标备份文件不存在或为符号链接，已拒绝删除: $DEL_FILE"
    fi

    resolve_source_info "${target}.meta"
    if [ "$META_PINNED" = "1" ]; then
        emit_err "安全拦截：该备份已星标锁定，请先取消锁定后再手动删除"
    fi

    # 互斥锁保护，避免删除正在写入/校验的备份
    if ! tm_acquire_lock "backup"; then
        emit_err "当前有备份或升级任务正在运行，请稍后再删除备份"
    fi
    trap 'tm_release_lock' EXIT

    rm -f "$target" "${target}.sha256" "${target}.meta"

    printf '{"ok":true,"checked_at":"%s","deleted":"%s","message":"已安全删除备份文件及其校验/元数据文件"}\n' \
        "$checked_at" \
        "$(tm_json_escape "$DEL_FILE")"
}

case "$ACTION" in
    list) do_list ;;
    pin) do_pin ;;
    prune) do_prune ;;
    get_schedule) do_get_schedule ;;
    set_schedule) do_set_schedule ;;
    delete) do_delete ;;
    *) emit_err "请指定操作: --list | --pin | --prune | --get-schedule | --set-schedule | --delete" ;;
esac
