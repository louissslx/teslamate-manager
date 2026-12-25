#!/bin/sh
# OpenWrt 双格式包（.ipk / .apk）解包内容与权限断言脚本（供 CI 构建 CI 与本地假包测试复用）
# 用法:
#   sh scripts/verify-package-archive.sh --archive <pkg.ipk|pkg.apk> [选项]
# 选项:
#   --archive <file>      待校验的 .ipk 或 .apk 包路径（必填）
#   --manifest <file>     清单路径（默认同目录 package-manifest.tsv）
#   --expected-arch <val> 期望架构（默认 all）
#   --mode-map <file>     可选：透传给 verify-package-tree.sh（仅用于无 POSIX 权限位的宿主模拟）
#   -h, --help            显示帮助

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ARCHIVE=""
MANIFEST="${SCRIPT_DIR}/package-manifest.tsv"
EXPECTED_ARCH="all"
MODE_MAP=""

die() {
    printf '[FAIL] %s\n' "$1" >&2
    exit 1
}

usage() {
    sed -n '2,9p' "$0"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --archive) [ $# -ge 2 ] || die "缺少 --archive 参数"; ARCHIVE="$2"; shift 2 ;;
        --manifest) [ $# -ge 2 ] || die "缺少 --manifest 参数"; MANIFEST="$2"; shift 2 ;;
        --expected-arch) [ $# -ge 2 ] || die "缺少 --expected-arch 参数"; EXPECTED_ARCH="$2"; shift 2 ;;
        --mode-map) [ $# -ge 2 ] || die "缺少 --mode-map 参数"; MODE_MAP="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "不支持的参数: $1" ;;
    esac
done

[ -n "$ARCHIVE" ] || die "必须指定 --archive <file>"
[ -f "$ARCHIVE" ] || die "包文件不存在: $ARCHIVE"
[ -s "$ARCHIVE" ] || die "包文件为空: $ARCHIVE"
[ -f "$MANIFEST" ] || die "清单文件不存在: $MANIFEST"

check_tar_safe() {
    tar_file="$1"
    tar_flags="$2"
    entries="$(tar "$tar_flags" "$tar_file" 2>/dev/null)" || die "无法读取归档成员: $tar_file"
    unsafe="$(printf '%s\n' "$entries" | awk '
        /(^|\/)\.\.(\/|$)/ { print; next }
        /^\// { print; next }
    ')"
    if [ -n "$unsafe" ]; then
        printf '[FAIL] 归档包含不安全路径（路径穿越/绝对路径）:\n%s\n' "$unsafe" >&2
        exit 1
    fi
}

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

OUTER_DIR="${WORK_DIR}/outer"
CTRL_DIR="${WORK_DIR}/ctrl"
DATA_DIR="${WORK_DIR}/data"
mkdir -p "$OUTER_DIR" "$CTRL_DIR" "$DATA_DIR"

CONFFILES_ARG=""
ARCH_FOUND=""

case "$ARCHIVE" in
    *.ipk)
        # OpenWrt .ipk 常见为 tar.gz（或标准 Debian ar）封装 control.tar.* 与 data.tar.*
        if tar -tzf "$ARCHIVE" >/dev/null 2>&1; then
            check_tar_safe "$ARCHIVE" "-tzf"
            tar -xzf "$ARCHIVE" -C "$OUTER_DIR"
        elif command -v ar >/dev/null 2>&1; then
            (cd "$OUTER_DIR" && ar x "$ARCHIVE") || die "无法解包 ar 格式 ipk: $ARCHIVE"
        else
            die "无法识别 .ipk 格式（非 tar.gz 且无 ar 命令）: $ARCHIVE"
        fi

        ctrl_tar="$(find "$OUTER_DIR" -maxdepth 1 -name 'control.tar*' | head -n 1)"
        data_tar="$(find "$OUTER_DIR" -maxdepth 1 -name 'data.tar*' | head -n 1)"
        [ -n "$ctrl_tar" ] || die ".ipk 缺少 control.tar.*"
        [ -n "$data_tar" ] || die ".ipk 缺少 data.tar.*"

        check_tar_safe "$ctrl_tar" "-tf"
        check_tar_safe "$data_tar" "-tf"
        tar -xf "$ctrl_tar" -C "$CTRL_DIR"
        tar -xpf "$data_tar" -C "$DATA_DIR"

        if [ -f "${CTRL_DIR}/control" ]; then
            ARCH_FOUND="$(awk -F':[[:space:]]*' '$1 == "Architecture" { print $2; exit }' "${CTRL_DIR}/control" | tr -d '\r')"
        fi
        if [ -f "${CTRL_DIR}/conffiles" ]; then
            CONFFILES_ARG="${CTRL_DIR}/conffiles"
        fi
        ;;
    *.apk)
        # OpenWrt 25.12 使用 APKv3；CI 若装有 apk 可直接 inspect/extract，本地假包使用 tar.gz (.PKGINFO + 数据文件)
        if tar -tzf "$ARCHIVE" >/dev/null 2>&1; then
            check_tar_safe "$ARCHIVE" "-tzf"
            tar -xzpf "$ARCHIVE" -C "$DATA_DIR"
            if [ -f "${DATA_DIR}/.PKGINFO" ]; then
                ARCH_FOUND="$(awk -F' = ' '$1 == "arch" { print $2; exit }' "${DATA_DIR}/.PKGINFO" | tr -d '\r')"
                rm -f "${DATA_DIR}/.PKGINFO"
            fi
            if [ -f "${DATA_DIR}/.SIGN.RSA" ] || [ -f "${DATA_DIR}/.SIGN.ECDSA" ]; then
                printf '[WARN] 检测到 APK 签名段（CI 构建 口径为免签名）\n' >&2
            fi
            # 清理 APK 控制元数据（豁免清单），避免触发严格多余文件检查
            rm -f "${DATA_DIR}/.PKGINFO" "${DATA_DIR}/.conffiles" \
                "${DATA_DIR}/.pre-install" "${DATA_DIR}/.post-install" \
                "${DATA_DIR}/.pre-upgrade" "${DATA_DIR}/.post-upgrade" \
                "${DATA_DIR}/.pre-deinstall" "${DATA_DIR}/.post-deinstall" \
                "${DATA_DIR}/.trigger" "${DATA_DIR}"/.SIGN.*
        elif APK_BIN="$(command -v apk || ls /builder/staging_dir/host/bin/apk* 2>/dev/null | head -n 1)" && [ -n "$APK_BIN" ]; then
            # APKv3 真实包路径（仅在 OpenWrt 25.12 SDK / apk 容器中执行）
            ARCH_FOUND="$("$APK_BIN" info -e --allow-untrusted "$ARCHIVE" >/dev/null 2>&1 && "$APK_BIN" --allow-untrusted info -a "$ARCHIVE" 2>/dev/null | awk '/architecture/ { print $NF; exit }' || true)"
            "$APK_BIN" extract --allow-untrusted --destination "$DATA_DIR" "$ARCHIVE" || die "apk extract 解包失败: $ARCHIVE"
            rm -f "${DATA_DIR}/.PKGINFO" "${DATA_DIR}/.conffiles" \
                "${DATA_DIR}/.pre-install" "${DATA_DIR}/.post-install" \
                "${DATA_DIR}/.pre-upgrade" "${DATA_DIR}/.post-upgrade" \
                "${DATA_DIR}/.pre-deinstall" "${DATA_DIR}/.post-deinstall" \
                "${DATA_DIR}/.trigger" "${DATA_DIR}"/.SIGN.*
        else
            die "无法解包 .apk 格式（非 tar.gz 且环境无 apk 命令）: $ARCHIVE"
        fi
        ;;
    *)
        die "不支持的包扩展名（仅支持 .ipk / .apk）: $ARCHIVE"
        ;;
esac

# OpenWrt 25.12 SDK 对 PKGARCH=all 可能产出 arch=noarch，与 istoreos/install.sh 同口径放行
if [ -n "$ARCH_FOUND" ] && [ "$ARCH_FOUND" != "$EXPECTED_ARCH" ]; then
    if [ "$EXPECTED_ARCH" != "all" ] || [ "$ARCH_FOUND" != "noarch" ]; then
        die "包架构不符: 实际=${ARCH_FOUND} 期望=${EXPECTED_ARCH}"
    fi
fi
if [ -z "$ARCH_FOUND" ]; then
    printf '[WARN] 未从控制段读取到架构字段（请确保文件名/构建变量为 PKGARCH=%s）\n' "$EXPECTED_ARCH" >&2
fi

# 复用 打包模块 契约脚本做全量文件、权限、敏感信息与多余文件断言
set -- sh "${SCRIPT_DIR}/verify-package-tree.sh" --root "$DATA_DIR" --manifest "$MANIFEST" --scope all
if [ -n "$CONFFILES_ARG" ]; then
    set -- "$@" --conffiles "$CONFFILES_ARG"
fi
if [ -n "$MODE_MAP" ]; then
    set -- "$@" --mode-map "$MODE_MAP"
fi
"$@"

# 显式二次确认 CI 构建 关键入口文件存在（与 verify-package-tree.sh 双保险）
for key_path in \
    "www/luci-static/resources/view/teslamate/overview-v012.js" \
    "www/luci-static/resources/view/teslamate/locales/zh.json" \
    "www/luci-static/resources/view/teslamate/locales/en.json" \
    "usr/libexec/rpcd/luci.teslamate" \
    "usr/share/teslamate-onekey/common/lib.sh" \
    "usr/share/teslamate-onekey/common/locales/zh.json" \
    "usr/share/teslamate-onekey/common/locales/en.json"; do
    [ -f "${DATA_DIR}/${key_path}" ] || die "关键文件缺失: /${key_path}"
done

printf '[OK] 包归档校验通过: %s (arch=%s)\n' "$(basename -- "$ARCHIVE")" "${ARCH_FOUND:-unknown}"
exit 0
