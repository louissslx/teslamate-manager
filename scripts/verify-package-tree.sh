#!/bin/sh
# 轻量包内容与权限断言脚本（供 打包模块 staging / CI 构建 CI 解包断言 / CLI 打包 CLI tar.gz 共同核对）
# 用法:
#   sh scripts/verify-package-tree.sh --root <dir> [选项]
# 选项:
#   --root <dir>              待校验的 staging 或解包根目录（必填）
#   --manifest <file>         清单文件路径（默认同目录 package-manifest.tsv）
#   --scope <all|luci|common> 校验范围（默认 all；CLI 打包 可用 common）
#   --strip-prefix <prefix>   从清单 pkg_path 剥离的前缀（如 CLI 打包 用 /usr/share/teslamate-onekey）
#   --mode-map <file>         可选：外部权限映射表（每行 mode<TAB>rel_path），用于无 POSIX 权限位的宿主模拟
#   --conffiles <file>        可选：待核对的 conffiles 文件（每行一个路径）
#   --allow-extra             允许存在清单外非敏感文件（默认严格模式：多余文件报错）
#   -h, --help                显示帮助

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR=""
MANIFEST="${SCRIPT_DIR}/package-manifest.tsv"
SCOPE="all"
STRIP_PREFIX=""
MODE_MAP=""
CONFFILES_FILE=""
STRICT_EXTRA=1

usage() {
    sed -n '2,13p' "$0"
}

die() {
    printf '[FAIL] %s\n' "$1" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --root) [ $# -ge 2 ] || die "缺少 --root 参数"; ROOT_DIR="$2"; shift 2 ;;
        --manifest) [ $# -ge 2 ] || die "缺少 --manifest 参数"; MANIFEST="$2"; shift 2 ;;
        --scope) [ $# -ge 2 ] || die "缺少 --scope 参数"; SCOPE="$2"; shift 2 ;;
        --strip-prefix) [ $# -ge 2 ] || die "缺少 --strip-prefix 参数"; STRIP_PREFIX="$2"; shift 2 ;;
        --mode-map) [ $# -ge 2 ] || die "缺少 --mode-map 参数"; MODE_MAP="$2"; shift 2 ;;
        --conffiles) [ $# -ge 2 ] || die "缺少 --conffiles 参数"; CONFFILES_FILE="$2"; shift 2 ;;
        --allow-extra) STRICT_EXTRA=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "不支持的参数: $1" ;;
    esac
done

[ -n "$ROOT_DIR" ] || die "必须指定 --root <dir>"
[ -d "$ROOT_DIR" ] || die "目标目录不存在: $ROOT_DIR"
[ -f "$MANIFEST" ] || die "清单文件不存在: $MANIFEST"

get_perm() {
    target="$1"
    rel="$2"
    if [ -n "$MODE_MAP" ]; then
        awk -F '\t' -v p="$rel" '$2 == p { print $1; found=1; exit } END { if (!found) print "?" }' "$MODE_MAP"
        return 0
    fi
    p="$(stat -c '%a' "$target" 2>/dev/null || true)"
    if [ -n "$p" ]; then
        printf '%s' "$p"
        return 0
    fi
    p="$(stat -f '%Lp' "$target" 2>/dev/null || true)"
    [ -n "$p" ] && printf '%s' "$p" || printf '?'
}

is_forbidden_path() {
    rel="$1"
    base="$(basename -- "$rel")"
    # 排除真实 .env（仅允许 .env.example）
    case "$base" in
        .env.example) ;;
        *.env|.env|.env.*) return 0 ;;
    esac
    # 排除运行态敏感配置、内部报告与私钥/包产物
    case "$base" in
        rclone.conf|webhook.conf|webhook.json|alert.conf|alert.json|alert-state.json|backup-status.json|cn-dashboards-state.json)
            return 0 ;;
        *.md|*report*|*REPORT*|*报告*|*HANDOFF*|*.key|*.pem|*.crt|*.p12|*.ipk|*.apk)
            return 0 ;;
    esac
    case "$rel" in
        etc/teslamate-onekey/*|var/backups/teslamate-onekey/*)
            return 0 ;;
    esac
    return 1
}

FAIL=0
CHECKED=0
EXPECTED_LIST="$(mktemp)"
EXPECTED_CONFFILES="$(mktemp)"
trap 'rm -f "$EXPECTED_LIST" "$EXPECTED_CONFFILES"' EXIT

# 1. 逐条核对清单：路径存在、非空、无路径穿越、权限位匹配
while IFS='	' read -r m_scope m_mode m_src m_pkg m_conf; do
    case "$m_scope" in
        ""|\#*) continue ;;
    esac
    if [ "$SCOPE" != "all" ] && [ "$m_scope" != "$SCOPE" ]; then
        continue
    fi
    case "$m_pkg" in
        *..*)
            printf '[FAIL] 清单路径含路径穿越: %s\n' "$m_pkg" >&2
            FAIL=1
            continue
            ;;
    esac

    eff_pkg="$m_pkg"
    if [ -n "$STRIP_PREFIX" ]; then
        case "$eff_pkg" in
            "${STRIP_PREFIX}"*) eff_pkg="${eff_pkg#"${STRIP_PREFIX}"}" ;;
        esac
    fi
    rel="${eff_pkg#/}"
    printf '%s\n' "$rel" >> "$EXPECTED_LIST"
    if [ "$m_conf" = "yes" ]; then
        printf '%s\n' "$m_pkg" >> "$EXPECTED_CONFFILES"
    fi

    full="${ROOT_DIR}/${rel}"
    CHECKED=$((CHECKED + 1))
    if [ ! -f "$full" ]; then
        printf '[FAIL] 缺失文件: /%s\n' "$rel" >&2
        FAIL=1
        continue
    fi
    if [ ! -s "$full" ]; then
        printf '[FAIL] 文件为空: /%s\n' "$rel" >&2
        FAIL=1
        continue
    fi
    actual="$(get_perm "$full" "$rel")"
    if [ "$actual" != "$m_mode" ]; then
        printf '[FAIL] 权限不符: /%s 实际=%s 期望=%s\n' "$rel" "$actual" "$m_mode" >&2
        FAIL=1
    fi
done < "$MANIFEST"

if [ "$CHECKED" -eq 0 ]; then
    die "清单未匹配到任何条目（scope=${SCOPE}）"
fi

# 2. 扫描目标树：禁止敏感文件/内部报告；严格模式下禁止清单外多余文件
FOUND_FILES="$(mktemp)"
trap 'rm -f "$EXPECTED_LIST" "$EXPECTED_CONFFILES" "$FOUND_FILES"' EXIT
(cd "$ROOT_DIR" && find . -type f | sed 's|^\./||' | sort) > "$FOUND_FILES"

while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    # APK/IPK 控制元数据豁免（包管理器生成，非载荷文件）
    case "$rel" in
        .PKGINFO|.conffiles|.pre-install|.post-install|.pre-upgrade|.post-upgrade|.pre-deinstall|.post-deinstall|.trigger|.SIGN.*|.apk|CONTROL/*|control|conffiles|postinst|prerm|postrm|preinst|lib/apk/packages/luci-app-teslamate.list|lib/apk/packages/luci-app-teslamate.conffiles|lib/apk/packages/luci-app-teslamate.conffiles_static|lib/apk/packages/luci-app-teslamate.alternatives|lib/apk/packages/luci-app-teslamate.rusers|lib/upgrade/keep.d/luci-app-teslamate)
            continue ;;
    esac
    if is_forbidden_path "$rel"; then
        printf '[FAIL] 命中禁止入包文件（敏感/报告/产物）: /%s\n' "$rel" >&2
        FAIL=1
        continue
    fi
    if [ "$STRICT_EXTRA" -eq 1 ]; then
        if ! grep -Fqx -- "$rel" "$EXPECTED_LIST"; then
            printf '[FAIL] 发现清单外多余文件: /%s\n' "$rel" >&2
            FAIL=1
        fi
    fi
done < "$FOUND_FILES"

# 3. 可选：核对 conffiles 列表
if [ -n "$CONFFILES_FILE" ]; then
    [ -f "$CONFFILES_FILE" ] || die "conffiles 文件不存在: $CONFFILES_FILE"
    exp_sorted="$(mktemp)"
    act_sorted="$(mktemp)"
    trap 'rm -f "$EXPECTED_LIST" "$EXPECTED_CONFFILES" "$FOUND_FILES" "$exp_sorted" "$act_sorted"' EXIT
    sort -u "$EXPECTED_CONFFILES" > "$exp_sorted"
    sed '/^[[:space:]]*$/d' "$CONFFILES_FILE" | sort -u > "$act_sorted"
    if ! diff -u "$exp_sorted" "$act_sorted" >/dev/null 2>&1; then
        printf '[FAIL] conffiles 与清单不一致\n' >&2
        diff -u "$exp_sorted" "$act_sorted" >&2 || true
        FAIL=1
    fi
fi

# 4. 页面构建号断言（LuCI 包才有 view JS；CLI 包只有 common，跳过）：
# lib.sh TM_PAGE_BUILD 与前端 TM_PAGE_BUILD_JS 必须一致，且只许 [A-Za-z0-9_-]——
# LuCI require 把类名里的 . 换成 /，带点构建号拼错 URL 白屏，不一致则旧页提示刷不掉。
_pkg_lib="${ROOT_DIR}/usr/share/teslamate-onekey/common/lib.sh"
_pkg_js="${ROOT_DIR}/www/luci-static/resources/view/teslamate/overview-v012.js"
if [ -f "$_pkg_js" ] && [ -f "$_pkg_lib" ]; then
    _lib_build="$(sed -n 's/^TM_PAGE_BUILD="\([^"]*\)".*/\1/p' "$_pkg_lib" | head -n 1)"
    _js_build="$(sed -n "s/.*TM_PAGE_BUILD_JS = '\([^']*\)'.*/\1/p" "$_pkg_js" | head -n 1)"
    case "$_lib_build" in
        ""|*[!A-Za-z0-9_-]*)
            printf '[FAIL] 页面构建号非法: %s（只许字母/数字/连字符/下划线，禁止带点）\n' "${_lib_build:-<空>}" >&2
            FAIL=1
            ;;
    esac
    if [ "$_lib_build" != "$_js_build" ]; then
        printf '[FAIL] 页面构建号不一致: lib.sh=%s 前端=%s\n' "${_lib_build:-<空>}" "${_js_build:-<空>}" >&2
        FAIL=1
    fi
fi

if [ "$FAIL" -ne 0 ]; then
    printf '[FAIL] 包内容断言未通过（已检 %s 项）\n' "$CHECKED" >&2
    exit 1
fi

printf '[OK] 包内容断言全部通过（scope=%s, 文件数=%s, 无敏感/报告/多余文件）\n' "$SCOPE" "$CHECKED"
exit 0
