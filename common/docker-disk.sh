#!/bin/sh
# Docker 空间占用展示与悬空镜像安全清理脚本（三期 A3b）
# 安全边界（硬约束）：
# 1. 仅支持只读查询（--usage）与悬空镜像清理（--prune-dangling）
# 2. 清理动作严格白名单：仅允许执行 `docker image prune -f`
#    绝不执行 volume prune / system prune / -a / --volumes，绝不触碰任何数据卷或运行中容器
# 3. 清理必须显式携带 --confirm PRUNE_IMAGES，并在清理前后分别采集占用对比

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib.sh
. "${SCRIPT_DIR}/lib.sh"

ACTION="usage"
CONFIRM_TOKEN=""
JSON_OUTPUT=0

emit_err() {
    msg="$1"
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"docker_available":false,"checked_at":"%s","error":"%s"}\n' \
            "$checked_at" "$(tm_json_escape "$msg")"
    else
        printf '[ERROR] %s\n' "$msg" >&2
    fi
    exit 1
}

collect_df_snapshot_json() {
    dangling_cnt="$(docker images -f dangling=true -q 2>/dev/null | awk 'NF{c++} END{print c+0}')"
    raw_df="$(docker system df --format '{{.Type}}	{{.TotalCount}}	{{.Active}}	{{.Size}}	{{.Reclaimable}}' 2>/dev/null || true)"
    items_json=""
    images_size="未知"
    images_reclaimable="未知"
    volumes_size="未知"

    if [ -n "$raw_df" ]; then
        while IFS="$(printf '\t')" read -r dtype dtotal dactive dsize dreclaim; do
            [ -n "$dtype" ] || continue
            case "$dtype" in
                Images)
                    images_size="${dsize:-未知}"
                    images_reclaimable="${dreclaim:-未知}"
                    ;;
                "Local Volumes")
                    volumes_size="${dsize:-未知}"
                    ;;
            esac
            entry="$(printf '{"type":"%s","total":"%s","active":"%s","size":"%s","reclaimable":"%s"}' \
                "$(tm_json_escape "$dtype")" \
                "$(tm_json_escape "${dtotal:-未知}")" \
                "$(tm_json_escape "${dactive:-未知}")" \
                "$(tm_json_escape "${dsize:-未知}")" \
                "$(tm_json_escape "${dreclaim:-未知}")")"
            if [ -z "$items_json" ]; then
                items_json="$entry"
            else
                items_json="${items_json},${entry}"
            fi
        done <<EOF
$raw_df
EOF
    fi

    printf '{"dangling_images_count":%s,"images_size":"%s","images_reclaimable":"%s","volumes_size":"%s","items":[%s]}' \
        "$dangling_cnt" \
        "$(tm_json_escape "$images_size")" \
        "$(tm_json_escape "$images_reclaimable")" \
        "$(tm_json_escape "$volumes_size")" \
        "$items_json"
}

check_docker_ready() {
    command -v docker >/dev/null 2>&1 || emit_err "未找到 docker 命令"
    docker info >/dev/null 2>&1 || emit_err "Docker 服务未运行或当前用户无访问权限"
}

do_usage() {
    check_docker_ready
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"
    snap="$(collect_df_snapshot_json)"
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"action":"usage","docker_available":true,"checked_at":"%s","snapshot":%s,"safety_note":"仅支持清理未被引用的悬空镜像（docker image prune -f），绝不触碰数据卷（volume）与运行中容器"}\n' \
            "$checked_at" "$snap"
    else
        printf '=== Docker 空间占用 (%s) ===\n' "$checked_at"
        docker system df 2>/dev/null || true
    fi
}

do_prune_dangling() {
    if [ "$CONFIRM_TOKEN" != "PRUNE_IMAGES" ]; then
        emit_err "安全拦截：缺少显式确认参数 --confirm PRUNE_IMAGES，已拒绝清理"
    fi
    check_docker_ready

    if ! tm_acquire_lock "docker_prune"; then
        emit_err "已有另一项 Docker 镜像清理任务正在执行，请稍后再试"
    fi
    trap 'tm_release_lock' EXIT INT TERM

    before_snap="$(collect_df_snapshot_json)"

    # 严格白名单命令：仅清理悬空镜像（dangling images），绝不带 -a / --volumes，绝不触碰 volume
    prune_out="$(docker image prune -f 2>&1 | tm_sanitize_stream || true)"
    reclaimed_space="$(printf '%s\n' "$prune_out" | sed -n 's/^Total reclaimed space:[[:space:]]*//p' | tail -n 1)"
    [ -n "$reclaimed_space" ] || reclaimed_space="0B"

    after_snap="$(collect_df_snapshot_json)"
    checked_at="$(date '+%Y-%m-%d %H:%M:%S')"

    tm_release_lock
    trap - EXIT INT TERM

    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":true,"action":"prune_dangling","checked_at":"%s","command":"docker image prune -f","volume_touched":false,"reclaimed_space":"%s","before":%s,"after":%s,"message":"悬空镜像安全清理完成（未触碰任何数据卷）","output":"%s"}\n' \
            "$checked_at" \
            "$(tm_json_escape "$reclaimed_space")" \
            "$before_snap" \
            "$after_snap" \
            "$(tm_json_escape "$prune_out")"
    else
        printf '[OK] 悬空镜像清理完成，释放空间: %s\n%s\n' "$reclaimed_space" "$prune_out"
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
        --usage) ACTION="usage"; shift ;;
        --prune-dangling) ACTION="prune_dangling"; shift ;;
        --confirm) [ $# -ge 2 ] || emit_err "缺少 --confirm 参数"; CONFIRM_TOKEN="$2"; shift 2 ;;
        --json) JSON_OUTPUT=1; shift ;;
        -h|--help)
            printf '用法: docker-disk.sh [--usage|--prune-dangling --confirm PRUNE_IMAGES] [--json]\n'
            exit 0
            ;;
        *) emit_err "不支持的参数: $1" ;;
    esac
done

case "$ACTION" in
    usage) do_usage ;;
    prune_dangling) do_prune_dangling ;;
    *) emit_err "不支持的操作: $ACTION" ;;
esac
