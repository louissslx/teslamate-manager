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
        backup|apply_zh|cn_dashboards|upgrade|rollback|bundle_export|bundle_import|port_change|diag_bundle|docker_prune|wizard_deploy|offsite_upload) return 0 ;;
        *) return 1 ;;
    esac
}

cleanup_old_tasks() {
    # 仅保留最近 20 个任务目录，防止 /tmp 堆积
    count=0
    for d in $(ls -1dt "${TASK_ROOT}"/*/ 2>/dev/null || true); do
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
    status_file="${task_dir}/status.json"
    log_file="${task_dir}/output.log"
    result_file="${task_dir}/result.json"

    umask 077
    printf '{"ok":true,"task_id":"%s","type":"%s","state":"running","started_at":"%s","finished_at":"","exit_code":null,"message":"任务已在后台启动，正在执行..."}\n' \
        "$task_id" "$task_type" "$started_at" > "$status_file"
    : > "$log_file"

    # 可选受限 stdin 文件（如口令 JSON），仅 600 权限，由后台子进程读取后立即销毁
    stdin_payload="${TM_TASK_STDIN_FILE:-}"

    # 后台子进程执行并捕获脱敏输出，完成后原子更新 status.json
    (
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
        } | tm_sanitize_stream > "$log_file"

        # 提取结果 JSON：优先整段 stdout（兼容多行 pretty JSON），失败再退回最后一行
        result_json=""
        if command -v python3 >/dev/null 2>&1 && [ -s "${task_dir}/raw.out" ]; then
            result_json="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d,ensure_ascii=False,separators=(",",":")))' "${task_dir}/raw.out" 2>/dev/null | tm_sanitize_stream || true)"
        fi
        last_line="$(tail -n 1 "${task_dir}/raw.out" 2>/dev/null | tm_sanitize_stream || true)"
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
        printf '{"ok":true,"task_id":"%s","type":"%s","state":"%s","started_at":"%s","finished_at":"%s","exit_code":%s,"message":"%s"}\n' \
            "$task_id" "$task_type" "$state" "$started_at" "$finished_at" "$rc" "$(tm_json_escape "$msg")" > "$tmp_st"
        mv "$tmp_st" "$status_file"
    ) >/dev/null 2>&1 &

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
    log_tail=""
    if [ -f "$log_file" ]; then
        log_tail="$(tail -n 80 "$log_file" 2>/dev/null | tm_sanitize_stream || true)"
    fi

    result_raw="null"
    if [ -f "$result_file" ] && [ -s "$result_file" ]; then
        result_raw="$(cat "$result_file" 2>/dev/null || echo 'null')"
    fi

    st_raw="$(cat "$status_file" 2>/dev/null || echo '{"state":"unknown"}')"
    # 组装完整响应（避免嵌套引号破坏 JSON）
    printf '{"ok":true,"checked_at":"%s","task":%s,"result":%s,"log_tail":"%s"}\n' \
        "$checked_at" \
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
