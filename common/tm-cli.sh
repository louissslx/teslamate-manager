#!/bin/sh
# TeslaMate OneKey 通用 NAS 运维 CLI 与双语交互菜单
# 定位：通用 NAS（群晖/威联通/绿联/极空间/Unraid/通用 Linux Docker）的唯一官方入口（C1 面板不做）
# 原则：
#   1. 复用 common/ 既有运维脚本，不重造轮子
#   2. 中英双语严格走 common/locales/{zh,en}.json 单源（python3 -> jq -> POSIX sh/awk 极简降级）
#   3. 配置路径显式可配、默认保守；严防路径穿越与 Web 根目录写入
#   4. 密钥/口令绝不进入命令行参数、环境变量或日志，破坏性操作须多重确认

set -eu

TM_CLI_VERSION="" # 取 lib.sh 的 TM_TOOL_VERSION（单一来源，见下方 source 后赋值）

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
DEFAULT_INSTALL_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." 2>/dev/null && pwd || printf '%s' "$SCRIPT_DIR")"

# 显式可配项（默认值保守，优先 CLI 参数 > 环境变量 > onekey.env > 默认值）
TM_INSTALL_DIR="${TM_INSTALL_DIR:-$DEFAULT_INSTALL_DIR}"
TM_COMMON_DIR="${TM_COMMON_DIR:-$SCRIPT_DIR}"
TM_CONFIG_DIR="${TM_CONFIG_DIR:-/etc/teslamate-onekey}"
TM_CONFIG_FILE="${TM_CONFIG_FILE:-${ONEKEY_CONFIG:-${TM_CONFIG_DIR}/onekey.env}}"
TM_GRAFANA_ENV="${TM_GRAFANA_ENV:-${GRAFANA_ENV:-${TM_CONFIG_DIR}/grafana.env}}"
TM_DATA_DIR="${TM_DATA_DIR:-${BACKUP_DIR:-/var/backups/teslamate-onekey}}"
TM_COMPOSE_DIR="${TM_COMPOSE_DIR:-${COMPOSE_DIR:-}}"
TM_LANG="${TM_LANG:-zh}"
TM_DRY_RUN="${TM_DRY_RUN:-0}"
TM_I18N_BACKEND="${TM_I18N_BACKEND:-auto}"

if [ -f "${TM_COMMON_DIR}/lib.sh" ]; then
    # shellcheck source=lib.sh
    . "${TM_COMMON_DIR}/lib.sh"
    TM_CLI_VERSION="${TM_TOOL_VERSION:-}"
    if [ -z "$TM_CLI_VERSION" ]; then
        printf '[ERROR] lib.sh 未提供 TM_TOOL_VERSION，版本未知，已中止\n' >&2
        exit 1
    fi
else
    printf '[ERROR] 缺少公共地基库: %s/lib.sh\n' "$TM_COMMON_DIR" >&2
    exit 1
fi

# 路径安全校验：拒绝包含 .. 路径穿越或 Web 根目录
validate_safe_path() {
    p="$1"
    [ -n "$p" ] || return 0
    case "$p" in
        *..*)
            printf '[ERROR] %s: %s\n' "$(t cli.msg.path_unsafe)" "$p" >&2
            exit 1
            ;;
    esac
    if ! tm_assert_not_web_dir "$p"; then
        printf '[ERROR] %s: %s\n' "$(t cli.msg.path_unsafe)" "$p" >&2
        exit 1
    fi
}

# 从 onekey.env 读取未显式覆盖的保守配置项（绝不回显密钥）
load_env_defaults() {
    [ -f "$TM_CONFIG_FILE" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        k="${line%%=*}"
        v="${line#*=}"
        v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
        case "$k" in
            COMPOSE_DIR)
                if [ -z "$TM_COMPOSE_DIR" ] && [ -n "$v" ]; then TM_COMPOSE_DIR="$v"; fi
                ;;
            BACKUP_DIR)
                if [ "$TM_DATA_DIR" = "/var/backups/teslamate-onekey" ] && [ -n "$v" ]; then TM_DATA_DIR="$v"; fi
                ;;
            TM_LANG)
                if [ -z "${TM_LANG_EXPLICIT:-}" ] && [ -n "$v" ]; then TM_LANG="$v"; fi
                ;;
        esac
    done < "$TM_CONFIG_FILE"
}

# 检测双语 JSON 解析后端：python3 -> jq -> sh（POSIX awk 极简降级）
detect_i18n_backend() {
    case "$TM_I18N_BACKEND" in
        python3|jq|sh)
            printf '%s' "$TM_I18N_BACKEND"
            return 0
            ;;
    esac
    if tm_find_python >/dev/null 2>&1; then
        printf 'python3'
    elif command -v jq >/dev/null 2>&1; then
        printf 'jq'
    else
        printf 'sh'
    fi
}

# 纯 POSIX sh/awk 极简读取 common/locales/<lang>.json 中 "ui" 对象的单行键值
# 说明：common/locales/{zh,en}.json 由统一 JSON 格式生成，ui 键值对均为扁平单行字符串。
i18n_read_sh() {
    file="$1"
    key="$2"
    [ -f "$file" ] || return 1
    awk -v target="$key" '
        BEGIN { in_ui = 0; found = 0 }
        /^[[:space:]]*"ui"[[:space:]]*:[[:space:]]*\{/ { in_ui = 1; next }
        in_ui && /^[[:space:]]*\}/ { in_ui = 0; exit }
        in_ui {
            pat = "\"" target "\"[[:space:]]*:[[:space:]]*\""
            if (match($0, pat)) {
                rest = substr($0, RSTART + RLENGTH)
                sub(/",[[:space:]]*$/, "", rest)
                sub(/"[[:space:]]*$/, "", rest)
                gsub(/\\"/, "\"", rest)
                gsub(/\\\\/, "\\", rest)
                print rest
                found = 1
                exit
            }
        }
        END { if (!found) exit 1 }
    ' "$file" 2>/dev/null
}

i18n_read_one() {
    backend="$1"
    file="$2"
    key="$3"
    [ -f "$file" ] || return 1
    case "$backend" in
        python3)
            py="$(tm_find_python || true)"
            [ -n "$py" ] || return 1
            "$py" -c '
import json, sys
try:
    d = json.load(open(sys.argv[1], "r", encoding="utf-8"))
    v = d.get("ui", {}).get(sys.argv[2], "")
    if isinstance(v, str) and v.strip():
        sys.stdout.write(v)
        sys.exit(0)
except Exception:
    pass
sys.exit(1)
' "$file" "$key" 2>/dev/null
            ;;
        jq)
            val="$(jq -r --arg k "$key" '.ui[$k] // empty' "$file" 2>/dev/null || true)"
            [ -n "$val" ] && { printf '%s' "$val"; return 0; }
            return 1
            ;;
        sh|*)
            i18n_read_sh "$file" "$key"
            ;;
    esac
}

# 翻译查询：current_lang -> zh -> 安全占位文案（绝不暴露原始键名）
t() {
    key="$1"
    lang="$TM_LANG"
    case "$lang" in
        zh|en) ;;
        *) lang="zh" ;;
    esac
    backend="$(detect_i18n_backend)"
    locales_dir="${TM_COMMON_DIR}/locales"
    cur_file="${locales_dir}/${lang}.json"
    zh_file="${locales_dir}/zh.json"

    val="$(i18n_read_one "$backend" "$cur_file" "$key" || true)"
    if [ -n "$val" ]; then
        printf '%s' "$val"
        return 0
    fi
    if [ "$lang" != "zh" ]; then
        val="$(i18n_read_one "$backend" "$zh_file" "$key" || true)"
        if [ -n "$val" ]; then
            printf '%s' "$val"
            return 0
        fi
    fi
    if [ "$lang" = "en" ]; then
        printf 'Unavailable text'
    else
        printf '文案暂缺'
    fi
}

require_script() {
    rel="$1"
    full="${TM_COMMON_DIR}/${rel}"
    if [ ! -f "$full" ]; then
        printf '[ERROR] %s: %s\n' "$(t cli.msg.script_missing)" "$full" >&2
        exit 1
    fi
    printf '%s' "$full"
}

# 统一执行或演练底层 common 脚本（传递显式环境变量）
# TM_INSTALL_DIR 必须透传：self-update 靠它把 CLI 包覆盖回本安装目录，
# 不透传会装到默认目录造成假成功。备份根同理，落到数据目录下 self-update/。
run_common_cmd() {
    _rcc_self_update_backup="${TM_SELF_UPDATE_BACKUP_DIR:-${TM_DATA_DIR}/self-update}"
    if [ "$TM_DRY_RUN" = "1" ]; then
        printf '%s\n' "$(t cli.msg.dry_run)"
        printf '  ONEKEY_CONFIG=%s BACKUP_DIR=%s COMPOSE_DIR=%s TM_INSTALL_DIR=%s TM_SELF_UPDATE_BACKUP_DIR=%s ' \
            "$TM_CONFIG_FILE" "$TM_DATA_DIR" "$TM_COMPOSE_DIR" "$TM_INSTALL_DIR" "$_rcc_self_update_backup"
        printf '%s ' "$@"
        printf '\n'
        return 0
    fi
    ONEKEY_CONFIG="$TM_CONFIG_FILE" \
    GRAFANA_ENV="$TM_GRAFANA_ENV" \
    GRAFANA_ENV_FILE="$TM_GRAFANA_ENV" \
    BACKUP_DIR="$TM_DATA_DIR" \
    COMPOSE_DIR="$TM_COMPOSE_DIR" \
    TM_INSTALL_DIR="$TM_INSTALL_DIR" \
    TM_SELF_UPDATE_BACKUP_DIR="$_rcc_self_update_backup" \
    "$@"
}

# 破坏性操作多重确认（非演练模式必须显式输入指定确认词）
confirm_destructive() {
    expected_token="$1"
    provided_token="${2:-}"
    if [ "$TM_DRY_RUN" = "1" ]; then
        return 0
    fi
    if [ -n "$provided_token" ]; then
        if [ "$provided_token" = "$expected_token" ]; then
            return 0
        fi
        printf '[ERROR] %s (need: %s)\n' "$(t cli.msg.cancelled)" "$expected_token" >&2
        return 1
    fi
    printf '%s [%s]: ' "$(t cli.msg.confirm_destructive)" "$expected_token"
    if ! IFS= read -r ans; then
        printf '\n[INFO] %s\n' "$(t cli.msg.cancelled)" >&2
        return 1
    fi
    if [ "$ans" != "$expected_token" ]; then
        printf '[INFO] %s\n' "$(t cli.msg.cancelled)" >&2
        return 1
    fi
    return 0
}

print_global_help() {
    printf '%s (v%s)\n' "$(t cli.app.title)" "$TM_CLI_VERSION"
    printf '%s\n\n' "$(t cli.app.subtitle)"
    printf '%s\n' "$(t cli.help.usage)"
    printf '%s\n' "$(t cli.help.commands)"
    printf '%s\n' "$(t cli.help.options)"
}

cmd_config() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli config [--dry-run]\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    printf '=== %s ===\n' "$(t cli.cfg.header)"
    printf '  %-18s : %s\n' "$(t cli.cfg.install_dir)" "$TM_INSTALL_DIR"
    printf '  %-18s : %s\n' "$(t cli.cfg.common_dir)" "$TM_COMMON_DIR"
    printf '  %-18s : %s\n' "$(t cli.cfg.data_dir)" "$TM_DATA_DIR"
    printf '  %-18s : %s\n' "$(t cli.cfg.config_dir)" "$TM_CONFIG_DIR"
    printf '  %-18s : %s\n' "$(t cli.cfg.config_file)" "$TM_CONFIG_FILE"
    printf '  %-18s : %s\n' "$(t cli.cfg.compose_dir)" "${TM_COMPOSE_DIR:-<auto/unset>}"
    printf '  %-18s : %s\n' "$(t cli.cfg.lang)" "$TM_LANG"
    printf '  %-18s : %s\n' "$(t cli.cfg.i18n_backend)" "$(detect_i18n_backend)"
}

cmd_status() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli status [--dry-run]\n'
                printf '  Checks host dependencies, ports, token status, fake-ip, and Docker disk usage.\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    run_common_cmd sh "$(require_script lib.sh)" --check-deps --json
    run_common_cmd sh "$(require_script port-change.sh)" --get --json --config "$TM_CONFIG_FILE"
    run_common_cmd sh "$(require_script token-status.sh)" --json
    run_common_cmd sh "$(require_script fakeip-check.sh)" --json
    run_common_cmd sh "$(require_script docker-disk.sh)" --json
}

cmd_backup() {
    sub="run"
    if [ $# -gt 0 ]; then
        case "$1" in
            run|list|prune|schedule) sub="$1"; shift ;;
            -h|--help)
                printf 'Usage: tm-cli backup [run|list|prune|schedule] [--dry-run]\n'
                printf '  Delegates to common/backup.sh and common/backup-manage.sh.\n'
                return 0
                ;;
        esac
    fi
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli backup [run|list|prune|schedule] [--dry-run]\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    case "$sub" in
        run)
            run_common_cmd sh "$(require_script backup.sh)" --source manual --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --non-interactive
            ;;
        list)
            run_common_cmd sh "$(require_script backup-manage.sh)" --list --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR"
            ;;
        prune)
            run_common_cmd sh "$(require_script backup-manage.sh)" --prune --dry-run --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR"
            ;;
        schedule)
            run_common_cmd sh "$(require_script backup-manage.sh)" --get-schedule --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR"
            ;;
    esac
}

cmd_restore() {
    dump_file=""
    confirm_tok=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli restore --file <teslamate_YYYYMMDD_HHMMSS.dump> [--confirm RESTORE] [--dry-run]\n'
                printf '  Delegates to common/restore.sh with filename validation and destructive confirmation.\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            --file)
                [ $# -ge 2 ] || { printf '[ERROR] %s: --file\n' "$(t cli.msg.missing_arg)" >&2; return 1; }
                dump_file="$2"; shift 2
                ;;
            --confirm)
                [ $# -ge 2 ] || { printf '[ERROR] %s: --confirm\n' "$(t cli.msg.missing_arg)" >&2; return 1; }
                confirm_tok="$2"; shift 2
                ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    if [ -z "$dump_file" ]; then
        printf '[ERROR] %s: --file\n' "$(t cli.msg.missing_arg)" >&2
        return 1
    fi
    if ! tm_validate_safe_filename "$dump_file"; then
        printf '[ERROR] %s: %s\n' "$(t cli.msg.path_unsafe)" "$dump_file" >&2
        return 1
    fi
    confirm_destructive "RESTORE" "$confirm_tok" || return 1
    run_common_cmd sh "$(require_script restore.sh)" --config "$TM_CONFIG_FILE" --file "${TM_DATA_DIR}/${dump_file}"
}

cmd_export() {
    out_file=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli export [--output <filename.tmbundle.enc>] [--dry-run]\n'
                printf '  Delegates to common/bundle.sh --export (passphrase read via stdin/prompt only).\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            --output)
                [ $# -ge 2 ] || { printf '[ERROR] %s: --output\n' "$(t cli.msg.missing_arg)" >&2; return 1; }
                out_file="$2"; shift 2
                ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    if [ -n "$out_file" ]; then
        if ! tm_validate_safe_filename "$out_file"; then
            printf '[ERROR] %s: %s\n' "$(t cli.msg.path_unsafe)" "$out_file" >&2
            return 1
        fi
    fi
    printf '[INFO] %s\n' "$(t cli.msg.secret_notice)"
    if [ -n "$out_file" ]; then
        run_common_cmd sh "$(require_script bundle.sh)" --export --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --output "$out_file"
    else
        run_common_cmd sh "$(require_script bundle.sh)" --export --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR"
    fi
}

cmd_import() {
    in_file=""
    confirm_tok=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli import --file <bundle.tmbundle.enc> [--confirm IMPORT] [--dry-run]\n'
                printf '  Delegates to common/bundle.sh --import with path validation and destructive confirmation.\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            --file)
                [ $# -ge 2 ] || { printf '[ERROR] %s: --file\n' "$(t cli.msg.missing_arg)" >&2; return 1; }
                in_file="$2"; shift 2
                ;;
            --confirm)
                [ $# -ge 2 ] || { printf '[ERROR] %s: --confirm\n' "$(t cli.msg.missing_arg)" >&2; return 1; }
                confirm_tok="$2"; shift 2
                ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    if [ -z "$in_file" ]; then
        printf '[ERROR] %s: --file\n' "$(t cli.msg.missing_arg)" >&2
        return 1
    fi
    if ! tm_validate_safe_filename "$in_file"; then
        printf '[ERROR] %s: %s\n' "$(t cli.msg.path_unsafe)" "$in_file" >&2
        return 1
    fi
    printf '[INFO] %s\n' "$(t cli.msg.secret_notice)"
    confirm_destructive "IMPORT" "$confirm_tok" || return 1
    run_common_cmd sh "$(require_script bundle.sh)" --import --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --file "$in_file" --confirm-import YES --confirm-bundle "$in_file"
}

cmd_ports() {
    mode="get"
    tm_port=""
    gf_port=""
    if [ $# -gt 0 ]; then
        case "$1" in
            get|set) mode="$1"; shift ;;
            -h|--help)
                printf 'Usage: tm-cli ports [get | set --tm-port <port> --gf-port <port>] [--dry-run]\n'
                printf '  Delegates to common/port-change.sh.\n'
                return 0
                ;;
        esac
    fi
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli ports [get | set --tm-port <port> --gf-port <port>] [--dry-run]\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            --tm-port)
                [ $# -ge 2 ] || { printf '[ERROR] %s: --tm-port\n' "$(t cli.msg.missing_arg)" >&2; return 1; }
                tm_port="$2"; shift 2
                ;;
            --gf-port)
                [ $# -ge 2 ] || { printf '[ERROR] %s: --gf-port\n' "$(t cli.msg.missing_arg)" >&2; return 1; }
                gf_port="$2"; shift 2
                ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    if [ "$mode" = "get" ]; then
        run_common_cmd sh "$(require_script port-change.sh)" --get --json --config "$TM_CONFIG_FILE"
        return 0
    fi
    if [ -z "$tm_port" ] || [ -z "$gf_port" ]; then
        printf '[ERROR] %s: --tm-port / --gf-port\n' "$(t cli.msg.missing_arg)" >&2
        return 1
    fi
    if ! tm_validate_positive_int "$tm_port" || ! tm_validate_positive_int "$gf_port" || [ "$tm_port" -lt 1024 ] || [ "$tm_port" -gt 65535 ] || [ "$gf_port" -lt 1024 ] || [ "$gf_port" -gt 65535 ] || [ "$tm_port" = "$gf_port" ]; then
        printf '[ERROR] Invalid port range or duplicate ports: tm=%s gf=%s\n' "$tm_port" "$gf_port" >&2
        return 1
    fi
    confirm_destructive "YES" "" || return 1
    run_common_cmd sh "$(require_script port-change.sh)" --apply --teslamate-port "$tm_port" --grafana-port "$gf_port" --confirm-port YES --config "$TM_CONFIG_FILE"
}

cmd_password() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli password [--dry-run]\n'
                printf '  Delegates to common/grafana-password.sh (reads JSON credentials from stdin only).\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    printf '[INFO] %s\n' "$(t cli.msg.secret_notice)"
    run_common_cmd sh "$(require_script grafana-password.sh)" --config "$TM_GRAFANA_ENV" --json
}

cmd_upgrade() {
    mode="upgrade"
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli upgrade [--check | --rollback] [--dry-run]\n'
                printf '  Delegates to common/upgrade.sh, common/check-update.sh, or common/rollback.sh.\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            --check) mode="check"; shift ;;
            --rollback) mode="rollback"; shift ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    case "$mode" in
        check)
            run_common_cmd sh "$(require_script check-update.sh)" --json
            ;;
        rollback)
            # rollback.sh 不认 --config，且真执行要 --confirm-rollback YES +
            # --confirm-backup <备份文件名>：先 dry-run 只读核对拿到目标备份名，
            # 让用户原样输入该文件名二次确认，再真执行。--dry-run 时只演练。
            if [ "$TM_DRY_RUN" = "1" ]; then
                run_common_cmd sh "$(require_script rollback.sh)" --backup-dir "$TM_DATA_DIR" --dry-run
                return $?
            fi
            _rb_script="$(require_script rollback.sh)" || return 1
            if _rb_dry="$(run_common_cmd sh "$_rb_script" --backup-dir "$TM_DATA_DIR" --dry-run --json)"; then
                _rb_rc=0
            else
                _rb_rc=$?
            fi
            if [ "$_rb_rc" -ne 0 ]; then
                printf '%s\n' "$_rb_dry" >&2
                return "$_rb_rc"
            fi
            _rb_backup="$(printf '%s' "$_rb_dry" | sed -n 's/.*"backup_file"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
            _rb_bname="$(basename -- "$_rb_backup")"
            if [ -z "$_rb_bname" ] || [ "$_rb_bname" = "." ]; then
                printf '[ERROR] 双回滚演练未返回目标备份文件名，已中止\n' >&2
                return 1
            fi
            printf '%s\n' "$_rb_dry"
            confirm_destructive "$_rb_bname" "" || return 1
            run_common_cmd sh "$_rb_script" --backup-dir "$TM_DATA_DIR" \
                --confirm-rollback YES --confirm-backup "$_rb_bname"
            ;;
        upgrade)
            confirm_destructive "YES" "" || return 1
            run_common_cmd sh "$(require_script upgrade.sh)" --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --confirm-upgrade YES
            ;;
    esac
}

cmd_dashboards() {
    # 仪表盘包管理与 LuCI 共用 common/cn-dashboards.sh 核心，三壳不各写一份。
    # 用法: tm-cli dashboards [apply-zh|status|check|preview|import|verify|uninstall]
    #        [--repo owner/repo] [--source-dir DIR] [--auto-zh 1|0] [--overwrite-conflicts 1]
    mode="apply-zh"
    if [ $# -gt 0 ]; then
        case "$1" in
            apply-zh|status|check|preview|import|verify|uninstall|cn-pack) mode="$1"; shift ;;
            -h|--help)
                printf 'Usage: tm-cli dashboards [apply-zh|status|check|preview|import|verify|uninstall] [--repo owner/repo] [--source-dir DIR] [--auto-zh 1|0] [--overwrite-conflicts 1]\n'
                printf '  Presets: wjsall/teslamate-chinese-dashboards (中文), jheredianet/Teslamate-CustomGrafanaDashboards (English), teslamate-org/teslamate (official)\n'
                return 0
                ;;
        esac
    fi
    [ "$mode" = "cn-pack" ] && mode="status"
    if [ "$mode" = "apply-zh" ]; then
        while [ $# -gt 0 ]; do
            case "$1" in
                -n|--dry-run) TM_DRY_RUN=1; shift ;;
                *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
            esac
        done
        run_common_cmd sh "$(require_script zh-pack/apply-zh.sh)"
        return $?
    fi
    # 子命令后也认 -n/--dry-run 与 -h/--help（与其余子命令一致），不透传给核心脚本报错
    _dash_n=$#
    while [ "$_dash_n" -gt 0 ]; do
        _dash_n=$((_dash_n - 1))
        case "$1" in
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            -h|--help)
                printf 'Usage: tm-cli dashboards [apply-zh|status|check|preview|import|verify|uninstall] [--repo owner/repo] [--source-dir DIR] [--auto-zh 1|0] [--overwrite-conflicts 1]\n'
                return 0
                ;;
            *) set -- "$@" "$1"; shift ;;
        esac
    done
    case "$mode" in
        status) mode="--status" ;;
        check) mode="--check-update" ;;
        preview) mode="--preview" ;;
        import) mode="--import" ;;
        verify) mode="--verify-reimport" ;;
        uninstall) mode="--uninstall" ;;
    esac
    # 状态文件与 grafana.env 跟 CLI 配置目录走（NAS 上 /etc 可能不可写或非配置位）；
    # 默认值放用户参数之前，用户显式 --state-file/--grafana-env 后出现者覆盖。
    run_common_cmd sh "$(require_script cn-dashboards.sh)" "$mode" \
        --grafana-env "$TM_GRAFANA_ENV" \
        --state-file "${TM_CONFIG_DIR}/cn-dashboards-state.json" \
        "$@" --json
}

cmd_diag() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli diag [--dry-run]\n'
                printf '  Delegates to common/diag-bundle.sh.\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    run_common_cmd sh "$(require_script diag-bundle.sh)" --config "$TM_CONFIG_FILE"
}

cmd_wizard() {
    sub="status"
    if [ $# -gt 0 ]; then
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli wizard [status|step <1..6|name>|resume|rollback|reset] [options]\n'
                return 0
                ;;
            status|step|resume|run|rollback|reset)
                sub="$1"; shift
                ;;
            -*)
                sub="raw"
                ;;
            *)
                printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2
                return 1
                ;;
        esac
    fi
    wiz_script="$(require_script wizard.sh)"
    wiz_state="${TM_CONFIG_DIR}/wizard-state.json"
    case "$sub" in
        status)
            run_common_cmd sh "$wiz_script" --status --state-file "$wiz_state" --compose-dir "$TM_COMPOSE_DIR" "$@"
            ;;
        step)
            [ $# -ge 1 ] || { printf '[ERROR] Missing step number/name (1..6)\n' >&2; return 1; }
            st_arg="$1"; shift
            run_common_cmd sh "$wiz_script" --step "$st_arg" --state-file "$wiz_state" --compose-dir "$TM_COMPOSE_DIR" "$@"
            ;;
        resume|run)
            run_common_cmd sh "$wiz_script" --resume --state-file "$wiz_state" --compose-dir "$TM_COMPOSE_DIR" "$@"
            ;;
        rollback)
            run_common_cmd sh "$wiz_script" --rollback --state-file "$wiz_state" --compose-dir "$TM_COMPOSE_DIR" "$@"
            ;;
        reset)
            run_common_cmd sh "$wiz_script" --reset --state-file "$wiz_state" --compose-dir "$TM_COMPOSE_DIR" "$@"
            ;;
        raw)
            run_common_cmd sh "$wiz_script" --state-file "$wiz_state" --compose-dir "$TM_COMPOSE_DIR" "$@"
            ;;
    esac
}

cmd_offsite() {
    sub="status"
    if [ $# -gt 0 ]; then
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli offsite [status|config|upload|retention] [options]\n'
                printf '  Uses rclone copy only (never sync/--delete). Remote retention is hint-only.\n'
                return 0
                ;;
            status|config|upload|retention)
                sub="$1"; shift
                ;;
            -*)
                sub="raw"
                ;;
            *)
                printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2
                return 1
                ;;
        esac
    fi
    off_script="$(require_script offsite-backup.sh)"
    off_rclone_conf="${TM_CONFIG_DIR}/rclone.conf"
    off_status_file="${TM_CONFIG_DIR}/offsite-status.json"
    case "$sub" in
        status)
            run_common_cmd sh "$off_script" --status --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --rclone-conf "$off_rclone_conf" --status-file "$off_status_file" "$@"
            ;;
        config)
            run_common_cmd sh "$off_script" --config-show --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --rclone-conf "$off_rclone_conf" "$@"
            ;;
        upload)
            if [ "$TM_DRY_RUN" -eq 1 ]; then
                run_common_cmd sh "$off_script" --upload --dry-run --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --rclone-conf "$off_rclone_conf" --status-file "$off_status_file" "$@"
            else
                run_common_cmd sh "$off_script" --upload --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --rclone-conf "$off_rclone_conf" --status-file "$off_status_file" "$@"
            fi
            ;;
        retention)
            run_common_cmd sh "$off_script" --retention-hint --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" "$@"
            ;;
        raw)
            run_common_cmd sh "$off_script" --config "$TM_CONFIG_FILE" --backup-dir "$TM_DATA_DIR" --rclone-conf "$off_rclone_conf" --status-file "$off_status_file" "$@"
            ;;
    esac
}

# 工具自更新：默认只查；apply 必须多重确认（输 YES），绝不静默更新。
# --interactive（菜单15）：先查，查到新版可直接确认安装，名实相符。
TM_SELF_UPDATE_INSTALLED=0
cmd_self_update() {
    mode="check"
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli self-update [--check | --apply | --interactive]\n'
                printf '  Check/update TeslaMate Manager itself (manual confirm required).\n'
                return 0 ;;
            --check) mode="check"; shift ;;
            --apply) mode="apply"; shift ;;
            --interactive) mode="interactive"; shift ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    script="$(require_script self-update.sh)" || return 1
    if [ "$mode" = "check" ]; then
        if run_common_cmd sh "$script" --check --platform cli --current-version "$TM_CLI_VERSION"; then
            return 0
        else
            return $?
        fi
    fi
    if [ "$mode" = "interactive" ]; then
        if [ "$TM_DRY_RUN" = "1" ]; then
            run_common_cmd sh "$script" --check --platform cli --current-version "$TM_CLI_VERSION"
            return 0
        fi
        if _su_out="$(run_common_cmd sh "$script" --check --json --platform cli --current-version "$TM_CLI_VERSION")"; then
            _su_rc=0
        else
            _su_rc=$?
        fi
        _su_msg="$(printf '%s' "$_su_out" | sed -n 's/.*"message"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        _su_err="$(printf '%s' "$_su_out" | sed -n 's/.*"error"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        _su_latest="$(printf '%s' "$_su_out" | sed -n 's/.*"latest_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        if [ "$_su_rc" -ne 0 ]; then
            if [ -n "$_su_err" ]; then
                printf '[ERROR] %s\n' "$_su_err" >&2
            elif [ -n "$_su_out" ]; then
                printf '%s\n' "$_su_out" >&2
            fi
            return "$_su_rc"
        fi
        if [ -n "$_su_msg" ]; then
            printf '%s\n' "$_su_msg"
        elif [ -n "$_su_out" ]; then
            printf '%s\n' "$_su_out"
        fi
        case "$_su_out" in
            *'"update_available":true'*) : ;;
            *) return 0 ;;
        esac
        if [ "$TM_LANG" = "en" ]; then
            printf 'Install tool update %s now? Config and old files are backed up first; checksum must pass.\n' "${_su_latest:-}"
        else
            printf '现在安装工具新版 %s 吗？安装前会自动备份配置与旧文件，校验码对不上绝不装。\n' "${_su_latest:-}"
        fi
        confirm_destructive "YES" "" || return 1
    else
        confirm_destructive "YES" "" || return 1
    fi
    if run_common_cmd sh "$script" --apply --confirm YES --platform cli --current-version "$TM_CLI_VERSION"; then
        TM_SELF_UPDATE_INSTALLED=1
        if [ "$TM_LANG" = "en" ]; then
            printf '[OK] Tool updated. Please restart tm-cli to use the new version.\n'
        else
            printf '[OK] 工具已更新，请重新运行 tm-cli 使用新版。\n'
        fi
        if [ "$mode" = "interactive" ]; then
            # 回菜单后由菜单退出，避免继续用已被覆盖的旧 tm-cli 代码
            return 0
        fi
        # 直接 apply：装完即退出，不再读已被覆盖的 tm-cli.sh 后半段
        exit 0
    else
        return $?
    fi
}

render_menu() {
    printf '\n==================================================\n'
    printf '  %s (v%s)\n' "$(t cli.app.title)" "$TM_CLI_VERSION"
    printf '  %s\n' "$(t cli.app.subtitle)"
    printf '==================================================\n'
    printf '%s\n' "$(t cli.menu.title)"
    printf '  1) %s\n' "$(t cli.menu.opt_status)"
    printf '  2) %s\n' "$(t cli.menu.opt_backup)"
    printf '  3) %s\n' "$(t cli.menu.opt_restore)"
    printf '  4) %s\n' "$(t cli.menu.opt_export)"
    printf '  5) %s\n' "$(t cli.menu.opt_import)"
    printf '  6) %s\n' "$(t cli.menu.opt_ports)"
    printf '  7) %s\n' "$(t cli.menu.opt_password)"
    printf '  8) %s\n' "$(t cli.menu.opt_upgrade)"
    printf '  9) %s\n' "$(t cli.menu.opt_dashboards)"
    printf ' 10) %s\n' "$(t cli.menu.opt_diag)"
    printf ' 11) %s\n' "$(t cli.menu.opt_config)"
    printf ' 12) %s\n' "$(t cli.menu.opt_lang)"
    printf ' 13) %s\n' "$(t cli.menu.opt_wizard)"
    printf ' 14) %s\n' "$(t cli.menu.opt_offsite)"
    printf ' 15) %s\n' "$(t cli.menu.opt_selfupdate)"
    printf '  0) %s\n' "$(t cli.menu.exit)"
    printf -- '--------------------------------------------------\n'
}

cmd_menu() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                printf 'Usage: tm-cli menu [--lang zh|en] [--dry-run]\n'
                return 0
                ;;
            -n|--dry-run) TM_DRY_RUN=1; shift ;;
            *) printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$1" >&2; return 1 ;;
        esac
    done
    while :; do
        render_menu
        printf '%s' "$(t cli.menu.prompt)"
        if ! IFS= read -r choice; then
            printf '\n%s\n' "$(t cli.menu.bye)"
            return 0
        fi
        choice="$(printf '%s' "$choice" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        case "$choice" in
            0)
                printf '%s\n' "$(t cli.menu.bye)"
                return 0
                ;;
            1) cmd_status || true ;;
            2) cmd_backup run || true ;;
            3) cmd_restore --help ;;
            4) cmd_export || true ;;
            5) cmd_import --help ;;
            6) cmd_ports get || true ;;
            7) cmd_password || true ;;
            8) cmd_upgrade --check || true ;;
            9) cmd_dashboards apply-zh || true ;;
            10) cmd_diag || true ;;
            11) cmd_config ;;
            12)
                if [ "$TM_LANG" = "zh" ]; then
                    TM_LANG="en"
                else
                    TM_LANG="zh"
                fi
                printf '[OK] %s: %s\n' "$(t cli.menu.lang_switched)" "$TM_LANG"
                ;;
            13) cmd_wizard status || true ;;
            14) cmd_offsite status || true ;;
            15)
                TM_SELF_UPDATE_INSTALLED=0
                cmd_self_update --interactive || true
                if [ "$TM_SELF_UPDATE_INSTALLED" -eq 1 ]; then
                    # tm-cli.sh 已被新版覆盖，退出菜单请用户重开，不继续跑旧代码
                    return 0
                fi
                ;;
            *)
                printf '[WARN] %s: %s\n' "$(t cli.menu.invalid)" "$choice" >&2
                ;;
        esac
    done
}

# 解析全局选项
TM_LANG_EXPLICIT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --lang)
            [ $# -ge 2 ] || { printf '[ERROR] Missing value for --lang\n' >&2; exit 1; }
            case "$2" in
                zh|en) TM_LANG="$2"; TM_LANG_EXPLICIT="1" ;;
                *) printf '[ERROR] Unsupported language (zh|en): %s\n' "$2" >&2; exit 1 ;;
            esac
            shift 2
            ;;
        --install-dir)
            [ $# -ge 2 ] || { printf '[ERROR] Missing value for --install-dir\n' >&2; exit 1; }
            TM_INSTALL_DIR="$2"; shift 2
            ;;
        --common-dir)
            [ $# -ge 2 ] || { printf '[ERROR] Missing value for --common-dir\n' >&2; exit 1; }
            TM_COMMON_DIR="$2"; shift 2
            ;;
        --data-dir|--backup-dir)
            [ $# -ge 2 ] || { printf '[ERROR] Missing value for %s\n' "$1" >&2; exit 1; }
            TM_DATA_DIR="$2"; shift 2
            ;;
        --compose-dir)
            [ $# -ge 2 ] || { printf '[ERROR] Missing value for --compose-dir\n' >&2; exit 1; }
            TM_COMPOSE_DIR="$2"; shift 2
            ;;
        --config)
            [ $# -ge 2 ] || { printf '[ERROR] Missing value for --config\n' >&2; exit 1; }
            TM_CONFIG_FILE="$2"; shift 2
            ;;
        --i18n-backend)
            [ $# -ge 2 ] || { printf '[ERROR] Missing value for --i18n-backend\n' >&2; exit 1; }
            TM_I18N_BACKEND="$2"; shift 2
            ;;
        -n|--dry-run)
            TM_DRY_RUN=1; shift
            ;;
        -h|--help)
            load_env_defaults
            print_global_help
            exit 0
            ;;
        --version|version)
            printf 'tm-cli %s\n' "$TM_CLI_VERSION"
            exit 0
            ;;
        --)
            shift
            break
            ;;
        -*)
            printf '[ERROR] Unknown global option: %s\n' "$1" >&2
            exit 1
            ;;
        *)
            break
            ;;
    esac
done

load_env_defaults
validate_safe_path "$TM_INSTALL_DIR"
validate_safe_path "$TM_COMMON_DIR"
validate_safe_path "$TM_DATA_DIR"
validate_safe_path "$TM_CONFIG_DIR"
validate_safe_path "$TM_CONFIG_FILE"
validate_safe_path "$TM_COMPOSE_DIR"

SUBCMD="${1:-menu}"
[ $# -gt 0 ] && shift

case "$SUBCMD" in
    status) cmd_status "$@" ;;
    backup) cmd_backup "$@" ;;
    restore) cmd_restore "$@" ;;
    export) cmd_export "$@" ;;
    import) cmd_import "$@" ;;
    ports) cmd_ports "$@" ;;
    password) cmd_password "$@" ;;
    upgrade) cmd_upgrade "$@" ;;
    dashboards) cmd_dashboards "$@" ;;
    diag) cmd_diag "$@" ;;
    wizard) cmd_wizard "$@" ;;
    offsite) cmd_offsite "$@" ;;
    self-update) cmd_self_update "$@" ;;
    config) cmd_config "$@" ;;
    menu) cmd_menu "$@" ;;
    help) print_global_help ;;
    version) printf 'tm-cli %s\n' "$TM_CLI_VERSION" ;;
    *)
        printf '[ERROR] %s: %s\n' "$(t cli.msg.unknown_cmd)" "$SUBCMD" >&2
        print_global_help >&2
        exit 1
        ;;
esac
