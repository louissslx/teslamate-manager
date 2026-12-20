#!/bin/sh
# TeslaMate 标准化告警钩子（衔接 备份模块 backup.sh 与 告警引擎 alert-engine.sh）
# 安全约束：
# 1. 仅负责在备份失败等事件发生时异步/短超时触发 alert-engine.sh --evaluate --notify
# 2. 发送失败绝不阻塞主流程，始终返回 0

set -u

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
EVENT="backup_failed"
SEVERITY="error"

while [ $# -gt 0 ]; do
    case "$1" in
        --event) [ $# -ge 2 ] && { EVENT="$2"; shift 2; } || shift ;;
        --severity) [ $# -ge 2 ] && { SEVERITY="$2"; shift 2; } || shift ;;
        --code|--source|--file|--message) [ $# -ge 2 ] && shift 2 || shift ;;
        *) shift ;;
    esac
done

ENGINE="${SCRIPT_DIR}/alert-engine.sh"
if [ -f "$ENGINE" ]; then
    sh "$ENGINE" --evaluate --notify --timeout 5 --trigger "${EVENT}:${SEVERITY}" --json >/dev/null 2>&1 || true
fi

exit 0
