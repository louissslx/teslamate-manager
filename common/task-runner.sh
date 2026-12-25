#!/bin/sh
# 长操作异步任务执行器与状态轮询器（防 LuCI / ubus 超时）
# 用法:
#   task-runner.sh --start <type> -- <cmd> [args...]
#   task-runner.sh --status <task_id>
#   task-runner.sh --list

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

TASK_ROOT="${TM_TASK_ROOT:-/tmp/teslamate-onekey-tasks}"
mkdir -p "$TASK_ROOT"
chmod 700 "$TASK_ROOT"

validate_task_id() {
    tid="${1:-}"
    [ -n "$tid" ] || return 1
    printf '%s' "$tid" | grep -Eq '^[a-z0-9_-]{4,64}$'
}

validate_task_type() {
    tt="${1:-}"
    case "$tt" in
        backup|apply_zh|cn_dashboards|upgrade|rollback|bundle_export|bundle_import|port_change|diag_bundle|docker_prune|wizard_deploy|offsite_upload|self_update|self_update_check|check_update) return 0 ;;
        *) return 1 ;;
    esac
}

# task-runner 层补充脱敏（不改 lib.sh）：冒号形式与常见令牌前缀
# lib 的 tm_sanitize_stream 只覆盖 key=value 与 JSON "key":"value"，日志里
# token: xxx / password: xxx / Authorization: xxx 与 ghp_/sk- 前缀会漏。
extra_sanitize_stream() {
    sed -E \
        -e 's/(Authorization[[:space:]]*:[[:space:]]*)(Bearer|Basic|Token|ApiKey)?[[:space:]]*[^[:space:]","'"'"']+/\1[REDACTED]/gi' \
        -e 's/((^|[^A-Za-z0-9_])[A-Za-z0-9_]*(token|password|passwd|passphrase|api_key|apikey|secret|access_token)[[:space:]]*:[[:space:]]*"?)[^[:space:]","'"'"']+/\1[REDACTED]/gi' \
        -e 's/github_pat_[A-Za-z0-9_]{20,}/[REDACTED_GITHUB_TOKEN]/g' \
        -e 's/ghp_[A-Za-z0-9]{20,}/[REDACTED_GITHUB_TOKEN]/g' \
        -e 's/gho_[A-Za-z0-9]{20,}/[REDACTED_GITHUB_TOKEN]/g' \
        -e 's/(^|[^A-Za-z0-9_-])sk-[A-Za-z0-9_-]{16,}/\1[REDACTED_API_KEY]/g'
}

sanitize_all() {
    tm_sanitize_stream | extra_sanitize_stream
}

# log_tail 上限：单行截断 500 字节、总长 16KB（按行从头丢弃，避免截断多字节字符）
cap_log_stream() {
    awk -v maxline=500 -v maxbytes=16384 '
        {
            line = $0
            if (length(line) > maxline) line = substr(line, 1, maxline) "...[truncated]"
            n++
            lines[n] = line
            total += length(line) + 1
            while (total > maxbytes && n > 1) {
                total -= length(lines[1]) + 1
                for (i = 1; i < n; i++) lines[i] = lines[i + 1]
                delete lines[n]
                n--
            }
        }
        END { for (i = 1; i <= n; i++) print lines[i] }
    ' | if command -v iconv >/dev/null 2>&1; then
        iconv -f UTF-8 -t UTF-8 -c 2>/dev/null || true
    else
        cat
    fi
}

# 文件 mtime（epoch 秒），stat 输出非数字一律归 0，防数值比较报错
file_mtime() {
    m="$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0)"
    case "$m" in
        ''|*[!0-9]*) m=0 ;;
    esac
    printf '%s' "$m"
}

# 陈旧 running 判定：状态为 running 但进程已不在（重启/被杀后 status 永远 running）
# - 有 pid 文件且进程不存在、且 status 超过 60 秒未更新 -> 陈旧
# - 无 pid 文件（旧版任务）且最近活动（status/raw/log mtime）超过 2 小时 -> 陈旧
task_is_stale_running() {
    td="$1"
    sf="${td}/status.json"
    [ -f "$sf" ] || return 1
    grep -q '"state":"running"' "$sf" 2>/dev/null || return 1
    now_s="$(date '+%s')"
    case "$now_s" in ''|*[!0-9]*) return 1 ;; esac
    if [ -f "${td}/pid" ]; then
        pid_v="$(cat "${td}/pid" 2>/dev/null || true)"
        case "$pid_v" in
            ''|*[!0-9]*) ;;
            *)
                if kill -0 "$pid_v" 2>/dev/null; then
                    return 1
                fi
                st_m="$(file_mtime "$sf")"
                [ $((now_s - st_m)) -gt 60 ] && return 0
                return 1
                ;;
        esac
    fi
    last_m=0
    for lf in "$sf" "${td}/raw.err" "${td}/raw.out" "${td}/output.log"; do
        if [ -f "$lf" ]; then
            m="$(file_mtime "$lf")"
            [ "$m" -gt "$last_m" ] && last_m="$m"
        fi
    done
    [ "$last_m" -gt 0 ] && [ $((now_s - last_m)) -gt 7200 ] && return 0
    return 1
}

cleanup_old_tasks() {
    # 仅保留最近 20 个已结束任务目录，防止 /tmp 堆积；running 任务绝不删（陈旧 running 除外）
    count=0
    for d in $(ls -1dt "${TASK_ROOT}"/*/ 2>/dev/null || true); do
        d="${d%/}"
        if [ -f "${d}/status.json" ] && grep -q '"state":"running"' "${d}/status.json" 2>/dev/null \
            && ! task_is_stale_running "$d"; then
            continue
        fi
        count=$((count + 1))
        if [ "$count" -gt 20 ]; then
            rm -rf "$d" 2>/dev/null || true
        fi
    done
}

start_task() {
    task_type="$1"
    shift
    if ! validate_task_type "$task_type"; then
        printf '{"ok":false,"error":"不支持的任务类型"}\n'
        exit 1
    fi
    if [ $# -eq 0 ]; then
        printf '{"ok":false,"error":"缺少要执行的命令"}\n'
        exit 1
    fi

    cleanup_old_tasks

    ts="$(date '+%Y%m%d_%H%M%S')"
    rand_suffix="$$"
    task_id="${task_type}_${ts}_${rand_suffix}"
    task_dir="${TASK_ROOT}/${task_id}"
    mkdir -p "$task_dir"
    chmod 700 "$task_dir"

    started_at="$(date '+%Y-%m-%d %H:%M:%S')"
    started_epoch="$(date '+%s')"
    case "$started_epoch" in ''|*[!0-9]*) started_epoch=0 ;; esac
    status_file="${task_dir}/status.json"
    log_file="${task_dir}/output.log"
    result_file="${task_dir}/result.json"

    umask 077
    printf '{"ok":true,"task_id":"%s","type":"%s","state":"running","started_at":"%s","started_epoch":%s,"finished_at":"","exit_code":null,"message":"任务已在后台启动，正在执行..."}\n' \
        "$task_id" "$task_type" "$started_at" "$started_epoch" > "$status_file"
    : > "$log_file"

    # 可选受限 stdin 文件（如口令 JSON），仅 600 权限，由后台子进程读取后立即销毁
    stdin_payload="${TM_TASK_STDIN_FILE:-}"

    # 后台子进程执行并捕获脱敏输出，完成后原子更新 status.json
    # 忽略 SIGHUP：自更新装包会重启 rpcd，父进程会话断开不应连带杀掉正在跑的长任务
    (
        trap '' HUP
        set +e
        if [ -n "$stdin_payload" ] && [ -f "$stdin_payload" ]; then
            "$@" < "$stdin_payload" > "${task_dir}/raw.out" 2> "${task_dir}/raw.err"
            rc=$?
            rm -f "$stdin_payload" 2>/dev/null || true
        else
            "$@" </dev/null > "${task_dir}/raw.out" 2> "${task_dir}/raw.err"
            rc=$?
        fi
        finished_at="$(date '+%Y-%m-%d %H:%M:%S')"

        # 合并并脱敏日志
        {
            [ -s "${task_dir}/raw.err" ] && cat "${task_dir}/raw.err"
            [ -s "${task_dir}/raw.out" ] && cat "${task_dir}/raw.out"
        } | sanitize_all > "$log_file"

        # 提取结果 JSON：优先整段 stdout（兼容多行 pretty JSON），失败再退回最后一行
        result_json=""
        if command -v python3 >/dev/null 2>&1 && [ -s "${task_dir}/raw.out" ]; then
            result_json="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d,ensure_ascii=False,separators=(",",":")))' "${task_dir}/raw.out" 2>/dev/null | sanitize_all || true)"
        fi
        last_line="$(tail -n 1 "${task_dir}/raw.out" 2>/dev/null | sanitize_all || true)"
        rm -f "${task_dir}/raw.out" "${task_dir}/raw.err"

        case "$result_json" in
            \{*\})
                printf '%s\n' "$result_json" > "$result_file"
                ;;
            *)
                case "$last_line" in
                    \{*\})
                        printf '%s\n' "$last_line" > "$result_file"
                        ;;
                    *)
                        printf '{"ok":%s,"raw_message":"%s"}\n' \
                            "$([ "$rc" -eq 0 ] && echo true || echo false)" \
                            "$(tm_json_escape "$last_line")" > "$result_file"
                        ;;
                esac
                ;;
        esac

        if [ "$rc" -eq 0 ]; then
            state="success"
            msg="任务执行完成"
        else
            state="failed"
            msg="任务执行失败（退出码 ${rc}），请查看下方日志"
        fi

        tmp_st="${status_file}.tmp"
        printf '{"ok":true,"task_id":"%s","type":"%s","state":"%s","started_at":"%s","started_epoch":%s,"finished_at":"%s","exit_code":%s,"message":"%s"}\n' \
            "$task_id" "$task_type" "$state" "$started_at" "$started_epoch" "$finished_at" "$rc" "$(tm_json_escape "$msg")" > "$tmp_st"
        mv "$tmp_st" "$status_file"
    ) >/dev/null 2>&1 &
    # 记录后台进程 PID，供陈旧 running 判定（进程没了但状态还 running 时自愈为 failed）
    printf '%s\n' "$!" > "${task_dir}/pid" 2>/dev/null || true

    printf '{"ok":true,"task_id":"%s","type":"%s","state":"running","started_at":"%s","message":"任务已在后台启动"}\n' \
        "$task_id" "$task_type" "$started_at"
}

get_task_status() {
    task_id="${1:-}"
    if ! validate_task_id "$task_id"; then
        printf '{"ok":false,"error":"非法 task_id"}\n'
        exit 1
    fi
    task_dir="${TASK_ROOT}/${task_id}"
    status_file="${task_dir}/status.json"
    log_file="${task_dir}/output.log"
    result_file="${task_dir}/result.json"

    if [ ! -f "$status_file" ]; then
        printf '{"ok":false,"error":"未找到对应任务记录（可能已过期清理）","task_id":"%s"}\n' "$task_id"
        exit 1
    fi

    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"

    # 陈旧 running 自愈：进程已不在（设备重启/rpcd 重启后被杀）但状态还停在 running，
    # 改记为 failed 并写清原因，前端不用无限轮询
    if task_is_stale_running "$task_dir"; then
        tmp_st="${status_file}.tmp"
        if sed -e 's/"state":"running"/"state":"failed"/' \
            -e "s/\"finished_at\":\"\"/\"finished_at\":\"${checked_at}\"/" \
            -e 's/"exit_code":null/"exit_code":1/' \
            -e 's/"message":"[^"]*"/"message":"任务进程已不在运行（可能因设备或服务重启中断），已标记为失败，请重新发起"/' \
            "$status_file" > "$tmp_st" 2>/dev/null; then
            mv "$tmp_st" "$status_file" 2>/dev/null || rm -f "$tmp_st"
        else
            rm -f "$tmp_st" 2>/dev/null || true
        fi
    fi

    # 运行中 output.log 尚未生成，实时读 raw.err/raw.out 尾部（脱敏），进度才看得见
    log_tail=""
    log_mtime=0
    for lf in "${task_dir}/raw.err" "${task_dir}/raw.out" "$log_file"; do
        if [ -f "$lf" ]; then
            m="$(file_mtime "$lf")"
            [ "$m" -gt "$log_mtime" ] && log_mtime="$m"
        fi
    done
    if [ -s "${task_dir}/raw.err" ] || [ -s "${task_dir}/raw.out" ]; then
        log_tail="$( { tail -n 120 "${task_dir}/raw.err" 2>/dev/null; tail -n 20 "${task_dir}/raw.out" 2>/dev/null; } | sanitize_all | cap_log_stream || true)"
    elif [ -f "$log_file" ]; then
        log_tail="$(tail -n 80 "$log_file" 2>/dev/null | sanitize_all | cap_log_stream || true)"
    fi
    server_now="$(date '+%s')"
    case "$server_now" in ''|*[!0-9]*) server_now=0 ;; esac

    result_raw="null"
    if [ -f "$result_file" ] && [ -s "$result_file" ]; then
        result_raw="$(cat "$result_file" 2>/dev/null || echo 'null')"
    fi

    st_raw="$(cat "$status_file" 2>/dev/null || echo '{"state":"unknown"}')"
    # 组装完整响应（避免嵌套引号破坏 JSON）
    printf '{"ok":true,"checked_at":"%s","server_now":%s,"log_updated_at":%s,"task":%s,"result":%s,"log_tail":"%s"}\n' \
        "$checked_at" \
        "$server_now" \
        "$log_mtime" \
        "$st_raw" \
        "$result_raw" \
        "$(tm_json_escape "$log_tail")"
}

list_tasks() {
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    items=""
    for d in $(ls -1dt "${TASK_ROOT}"/*/ 2>/dev/null | head -n 10 || true); do
        sf="${d}status.json"
        [ -f "$sf" ] || continue
        item="$(cat "$sf" 2>/dev/null || true)"
        [ -n "$item" ] || continue
        if [ -z "$items" ]; then
            items="$item"
        else
            items="${items},${item}"
        fi
    done
    printf '{"ok":true,"checked_at":"%s","tasks":[%s]}\n' "$checked_at" "$items"
}

case "${1:-}" in
    --start)
        shift
        [ $# -ge 3 ] || { printf '{"ok":false,"error":"用法: task-runner.sh --start <type> -- <cmd...>"}\n'; exit 1; }
        t_type="$1"
        shift
        [ "$1" = "--" ] || { printf '{"ok":false,"error":"缺少 -- 分隔符"}\n'; exit 1; }
        shift
        start_task "$t_type" "$@"
        ;;
    --status)
        shift
        get_task_status "${1:-}"
        ;;
    --list)
        list_tasks
        ;;
    *)
        printf '{"ok":false,"error":"用法: task-runner.sh {--start <type> -- <cmd...>|--status <task_id>|--list}"}\n'
        exit 1
        ;;
esac
