#!/bin/sh
# OpenWrt / iStoreOS TeslaMate 插件双模安装器（在线 Release 包 + 离线本地包/源码覆盖回滚）
# 原则：
# 1. 不重装现有 TeslaMate 容器，不动任何 Docker 数据卷
# 2. 插件代码与用户数据/配置分离：重装与卸载绝不删除 /etc/config/teslamate、/etc/teslamate-onekey、备份目录与 Docker 卷
# 3. 在线模式强制下载并校验 SHA256SUMS.txt（对齐 CI 构建 Release，校验不符或格式/架构不符直接拒绝安装）
# 4. 仅在 --generate-env 模式下生成全新部署用 .env（随机密钥 + 600 权限）

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "${SCRIPT_DIR}/.." 2>/dev/null && pwd || printf '%s' "$SCRIPT_DIR")"

# ==============================================================================
# 可配置变量（支持通过环境变量或 CLI 参数覆盖）
# ==============================================================================
# 默认 GitHub Release 仓库与路径（支持通过环境变量或 CLI 参数覆盖）
TM_REPO="${TM_REPO:-louissslx/teslamate-manager}"
TM_RELEASE_TAG="${TM_RELEASE_TAG:-latest}"
TM_RELEASE_BASE_URL="${TM_RELEASE_BASE_URL:-}"
TM_SHA256SUMS_URL="${TM_SHA256SUMS_URL:-}"
TM_PKG_URL="${TM_PKG_URL:-}"
TM_PKG_FILENAME="${TM_PKG_FILENAME:-}"
TM_PKG_NAME="${TM_PKG_NAME:-luci-app-teslamate}"
TM_EXPECTED_ARCH="${TM_EXPECTED_ARCH:-all}"
TM_PKG_MGR="${TM_PKG_MGR:-auto}"
TM_SHA256SUMS_SCRIPT="${TM_SHA256SUMS_SCRIPT:-}"

# 测试/根目录前缀（真机留空）
ROOTFS="${TM_ROOTFS:-}"
ROOTFS="${ROOTFS%/}"
TM_ALLOW_NONROOT="${TM_ALLOW_NONROOT:-0}"

INSTALL_ROOT="${TM_INSTALL_ROOT:-${ROOTFS}/usr/share/teslamate-onekey}"
CONFIG_DIR="${TM_CONFIG_DIR:-${ROOTFS}/etc/teslamate-onekey}"
BACKUP_DIR="${TM_BACKUP_DIR:-${ROOTFS}/var/backups/teslamate-onekey}"

ACTION="install"
MODE=""
OFFLINE_PKG=""
OFFLINE_SHA256SUMS=""
SOURCE_DIR=""
GEN_ENV_DIR=""
UNINSTALL_YES=0
UNINSTALL_TOKEN=""

TMP_WORK_DIR=""
cleanup() {
    if [ -n "${TMP_WORK_DIR:-}" ] && [ -d "$TMP_WORK_DIR" ]; then
        rm -rf "$TMP_WORK_DIR" 2>/dev/null || true
    fi
}
trap cleanup EXIT

log_step() {
    printf '[STEP] %s\n' "$1"
}

log_info() {
    printf '[INFO] %s\n' "$1"
}

log_warn() {
    printf '[WARN] %s\n' "$1" >&2
}

log_ok() {
    printf '[OK] %s\n' "$1"
}

die() {
    printf '[ERROR] %s\n' "$1" >&2
    exit 1
}

usage() {
    cat <<'EOF'
用法: install.sh [选项]

安装模式（双模）:
  --mode online              在线模式：自动检测 opkg/apk，从 Release 下载对应 .ipk/.apk
                             与 SHA256SUMS.txt 强制校验（不符拒绝），校核架构 all 后安装并自检
  --online                   --mode online 的简写
  --mode offline             离线模式：配合 --pkg 安装本地包，或配合 --source-dir / 当前源码目录
                             覆盖安装（保留现有覆盖安装能力，便于快速回滚）
  --offline                  --mode offline 的简写
  （不传 --mode 时：若当前脚本旁存在源码目录则默认 offline 源码覆盖安装，否则自动走 online）

在线模式选项（亦可用环境变量 TM_REPO / TM_RELEASE_TAG / TM_RELEASE_BASE_URL 覆盖）:
  --repo <owner/repo>        指定 GitHub 仓库（默认 louissslx/teslamate-manager）
  --tag <latest|vX.Y.Z>      指定 Release 标签（默认 latest）
  --release-url <url>        直接指定 Release 基础 URL（支持 https:// / http:// / file://）
  --pkg-filename <name>      指定包文件名（默认从 SHA256SUMS.txt 按格式自动匹配）
  --pkg-mgr <auto|opkg|apk>  指定或覆盖包管理器检测结果（默认 auto）

离线模式选项:
  --pkg <file>               离线安装本地 .ipk 或 .apk 包文件
  --sha256sums <file>        离线包配套 SHA256SUMS.txt（如指定或同目录存在则强制校验）
  --source-dir <dir>         离线源码目录（需含 common/ 与 istoreos/luci-app-teslamate/）

维护与卸载选项:
  --uninstall                干净卸载插件与 /usr/share/teslamate-onekey（需多重确认；
                             绝不删 /etc/config/teslamate、/etc/teslamate-onekey、备份与 Docker 卷）
  --yes                      配合 --confirm-token UNINSTALL 用于非交互二次确认卸载
  --confirm-token <token>    卸载二次确认口令（必须为 UNINSTALL）
  --generate-env <目标目录>  为全新部署生成随机密钥版 .env（600 权限，已存在则拒绝覆盖）
  -h, --help                 显示帮助
EOF
}

require_root() {
    if [ "$TM_ALLOW_NONROOT" = "1" ]; then
        return 0
    fi
    [ "$(id -u)" -eq 0 ] || die "请以 root 身份在 OpenWrt / iStoreOS 上运行 install.sh"
}

make_tmp_dir() {
    if [ -z "$TMP_WORK_DIR" ]; then
        TMP_WORK_DIR="$(mktemp -d 2>/dev/null || mktemp -d -t teslamate-install.XXXXXX)"
    fi
}

# ==============================================================================
# 包管理器检测、依赖检查与 SHA256 校验（对齐 CI 构建 scripts/sha256sums.sh）
# ==============================================================================
PKG_MGR=""
PKG_FMT=""

detect_pkg_mgr() {
    req_mgr="$TM_PKG_MGR"
    case "$req_mgr" in
        opkg)
            command -v opkg >/dev/null 2>&1 || die "已指定 --pkg-mgr opkg，但系统未找到 opkg 命令"
            PKG_MGR="opkg"
            PKG_FMT="ipk"
            ;;
        apk)
            command -v apk >/dev/null 2>&1 || die "已指定 --pkg-mgr apk，但系统未找到 apk 命令"
            PKG_MGR="apk"
            PKG_FMT="apk"
            ;;
        auto)
            if command -v apk >/dev/null 2>&1 && { [ -d "${ROOTFS}/lib/apk" ] || [ -d "${ROOTFS}/etc/apk" ] || ! command -v opkg >/dev/null 2>&1; }; then
                PKG_MGR="apk"
                PKG_FMT="apk"
            elif command -v opkg >/dev/null 2>&1; then
                PKG_MGR="opkg"
                PKG_FMT="ipk"
            else
                die "未检测到 opkg 或 apk 包管理器（OpenWrt 24.10 请确认 opkg，25.12+ 请确认 apk；如需源码回滚请使用 --mode offline --source-dir <目录>）"
            fi
            ;;
        *)
            die "不支持的 --pkg-mgr 取值: $req_mgr（仅支持 auto / opkg / apk）"
            ;;
    esac
    log_info "检测到包管理器: ${PKG_MGR}（目标包格式: .${PKG_FMT}，期望架构: ${TM_EXPECTED_ARCH}）"
}

check_dependencies() {
    need_download="$1"
    missing_hard=""
    missing_pkgs=""

    for cmd in curl openssl tar; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing_hard="${missing_hard} ${cmd}"
            case "$cmd" in
                curl) missing_pkgs="${missing_pkgs} curl ca-bundle" ;;
                openssl) missing_pkgs="${missing_pkgs} openssl-util" ;;
                tar) missing_pkgs="${missing_pkgs} tar" ;;
            esac
        fi
    done

    if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1 && ! command -v openssl >/dev/null 2>&1; then
        missing_hard="${missing_hard} sha256sum/openssl"
    fi

    if [ -n "$missing_hard" ]; then
        printf '[ERROR] 缺少必需依赖命令:%s\n' "$missing_hard" >&2
        if [ "$PKG_MGR" = "apk" ]; then
            printf '[ERROR] 请先安装依赖: apk update && apk add%s\n' "$missing_pkgs" >&2
        elif [ "$PKG_MGR" = "opkg" ]; then
            printf '[ERROR] 请先安装依赖: opkg update && opkg install%s\n' "$missing_pkgs" >&2
        else
            printf '[ERROR] 请先通过系统包管理器安装缺失依赖:%s\n' "$missing_pkgs" >&2
        fi
        exit 1
    fi

    # 在线模式下若 URL 为 http/https，curl 已在上方检查；此处额外做大件软提示（不阻塞）
    soft_missing=""
    for opt_cmd in docker python3 rclone; do
        if ! command -v "$opt_cmd" >/dev/null 2>&1; then
            soft_missing="${soft_missing} ${opt_cmd}"
        fi
    done
    if [ -n "$soft_missing" ]; then
        log_warn "未检测到可选组件:${soft_missing}（不阻断插件安装，按需在系统侧安装）"
    fi

    if [ "$need_download" = "1" ]; then
        log_ok "必需依赖检查通过（curl / openssl / tar / sha256 工具齐全）"
    else
        log_ok "必需依赖检查通过（curl / openssl / tar 齐全）"
    fi
}

sha256_of() {
    target="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$target" | awk '{ print $1 }'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$target" | awk '{ print $1 }'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$target" | awk '{ print $NF }'
    else
        die "缺少 sha256 计算工具（需 sha256sum / shasum / openssl）"
    fi
}

find_sha256sums_script() {
    if [ -n "$TM_SHA256SUMS_SCRIPT" ] && [ -f "$TM_SHA256SUMS_SCRIPT" ]; then
        printf '%s' "$TM_SHA256SUMS_SCRIPT"
        return 0
    fi
    if [ -f "${REPO_ROOT}/scripts/sha256sums.sh" ]; then
        printf '%s' "${REPO_ROOT}/scripts/sha256sums.sh"
        return 0
    fi
    printf ''
}

# 严格校核 SHA256SUMS.txt 整体格式/防路径穿越/防重复，并筛选出目标包条目
# 输出：将选中文件名写入 stdout，将单行校验记录写入 out_selected_file
validate_sums_and_select_pkg() {
    sums_file="$1"
    expected_fmt="$2"
    want_filename="$3"
    out_selected="$4"

    [ -f "$sums_file" ] || die "SHA256SUMS 文件不存在: $sums_file"
    [ -s "$sums_file" ] || die "SHA256SUMS 文件为空: $sums_file"

    make_tmp_dir
    seen_file="${TMP_WORK_DIR}/sums_seen.txt"
    : > "$seen_file"
    : > "$out_selected"

    total=0
    match_count=0
    matched_name=""

    while IFS= read -r raw_line || [ -n "$raw_line" ]; do
        line="$(printf '%s' "$raw_line" | tr -d '\r')"
        case "$line" in
            "") continue ;;
        esac
        if ! printf '%s\n' "$line" | grep -Eq '^[0-9a-f]{64}  [^/\\]+$'; then
            die "SHA256SUMS 行格式非法（拒绝安装）: $line"
        fi
        fname="$(printf '%s\n' "$line" | cut -c67-)"
        case "$fname" in
            *..*|/*|*\\*)
                die "SHA256SUMS 含非法路径（疑似路径穿越，拒绝安装）: $fname"
                ;;
        esac
        if grep -Fqx -- "$fname" "$seen_file"; then
            die "SHA256SUMS 存在重复条目（拒绝安装）: $fname"
        fi
        printf '%s\n' "$fname" >> "$seen_file"
        total=$((total + 1))

        if [ -n "$want_filename" ]; then
            if [ "$fname" = "$want_filename" ]; then
                printf '%s\n' "$line" > "$out_selected"
                matched_name="$fname"
                match_count=$((match_count + 1))
            fi
        else
            case "$fname" in
                "${TM_PKG_NAME}_"*".${expected_fmt}"|"${TM_PKG_NAME}-"*".${expected_fmt}")
                    printf '%s\n' "$line" > "$out_selected"
                    matched_name="$fname"
                    match_count=$((match_count + 1))
                    ;;
            esac
        fi
    done < "$sums_file"

    [ "$total" -gt 0 ] || die "SHA256SUMS 无有效校验条目"
    if [ "$match_count" -eq 0 ]; then
        if [ -n "$want_filename" ]; then
            die "SHA256SUMS 中未找到目标包条目: $want_filename"
        else
            die "SHA256SUMS 中未找到匹配 ${TM_PKG_NAME}[_-]*.${expected_fmt} 的包条目（下划线/连字符均可）"
        fi
    fi
    if [ "$match_count" -gt 1 ]; then
        die "SHA256SUMS 中存在多个 .${expected_fmt} 候选包，请通过 --pkg-filename 显式指定"
    fi

    printf '%s' "$matched_name"
}

verify_file_against_selected_sum() {
    selected_sum_file="$1"
    pkg_dir="$2"

    sha_script="$(find_sha256sums_script)"
    if [ -n "$sha_script" ]; then
        log_info "使用 ${sha_script} 执行强制 SHA256 校验..."
        if ! sh "$sha_script" verify "$selected_sum_file" "$pkg_dir"; then
            die "SHA256 校验未通过，已拒绝安装"
        fi
        return 0
    fi

    # 独立单文件运行时的内置等价校验（规则与 scripts/sha256sums.sh 完全一致）
    log_info "使用内置校验器执行强制 SHA256 校验..."
    line="$(head -n 1 "$selected_sum_file")"
    expected="$(printf '%s\n' "$line" | cut -c1-64)"
    fname="$(printf '%s\n' "$line" | cut -c67-)"
    full="${pkg_dir}/${fname}"
    [ -f "$full" ] || die "待校验包文件不存在: $full"
    [ -s "$full" ] || die "待校验包文件为空: $full"
    actual="$(sha256_of "$full")"
    if [ "$actual" != "$expected" ]; then
        die "SHA256 校验和不匹配，已拒绝安装: ${fname} (期望=${expected} 实际=${actual})"
    fi
    log_ok "SHA256 校验通过: ${fname}"
}

download_file() {
    url="$1"
    dest="$2"

    [ -n "$url" ] || die "下载地址为空"
    case "$url" in
        file://*)
            local_src="${url#file://}"
            [ -f "$local_src" ] || die "本地 file:// 源文件不存在: $local_src"
            cp "$local_src" "$dest"
            ;;
        https://*|http://*)
            if ! curl -fsSL --connect-timeout 15 --max-time 120 -o "$dest" "$url"; then
                die "下载失败: $url"
            fi
            ;;
        *)
            die "不支持的下载协议（仅允许 https:// / http:// / file://）: $url"
            ;;
    esac

    [ -s "$dest" ] || die "下载结果为空文件: $url"
}

# ==============================================================================
# 包格式、路径穿越与 Architecture: all 强制核对
# ==============================================================================
check_archive_members_safe() {
    list_file="$1"
    while IFS= read -r member || [ -n "$member" ]; do
        [ -n "$member" ] || continue
        case "$member" in
            /*|*../*|*/..|..|*"\\"* )
                die "包归档含非法路径（疑似路径穿越，拒绝安装）: $member"
                ;;
        esac
    done < "$list_file"
}

verify_package_file() {
    pkg_path="$1"
    expected_fmt="$2"

    [ -f "$pkg_path" ] || die "包文件不存在: $pkg_path"
    [ -s "$pkg_path" ] || die "包文件为空: $pkg_path"

    pkg_base="$(basename -- "$pkg_path")"
    case "$pkg_base" in
        *..*|*/*|*\\*)
            die "非法包文件名: $pkg_base"
            ;;
    esac

    case "$pkg_base" in
        *."${expected_fmt}") ;;
        *)
            die "包格式与系统包管理器不匹配：当前 ${PKG_MGR} 仅接受 .${expected_fmt}，实际文件: ${pkg_base}"
            ;;
    esac

    make_tmp_dir
    inspect_dir="${TMP_WORK_DIR}/inspect"
    rm -rf "$inspect_dir"
    mkdir -p "$inspect_dir"
    members_file="${inspect_dir}/members.txt"

    actual_arch=""
    if [ "$expected_fmt" = "ipk" ]; then
        if tar -tzf "$pkg_path" > "$members_file" 2>/dev/null; then
            check_archive_members_safe "$members_file"
            tar -xzf "$pkg_path" -C "$inspect_dir"
        elif command -v ar >/dev/null 2>&1 && ar t "$pkg_path" > "$members_file" 2>/dev/null; then
            check_archive_members_safe "$members_file"
            (cd "$inspect_dir" && ar x "$pkg_path")
        else
            die "无效的 .ipk 归档格式（既非 tar.gz 也非 ar 归档，拒绝安装）: $pkg_base"
        fi

        ctrl_tar=""
        for cand in "${inspect_dir}/control.tar.gz" "${inspect_dir}/./control.tar.gz"; do
            [ -f "$cand" ] && { ctrl_tar="$cand"; break; }
        done
        [ -n "$ctrl_tar" ] || die ".ipk 缺少 control.tar.gz（拒绝安装）: $pkg_base"

        mkdir -p "${inspect_dir}/ctrl"
        tar -tzf "$ctrl_tar" > "${inspect_dir}/ctrl_members.txt" 2>/dev/null || die "无法读取 control.tar.gz: $pkg_base"
        check_archive_members_safe "${inspect_dir}/ctrl_members.txt"
        tar -xzf "$ctrl_tar" -C "${inspect_dir}/ctrl"

        ctrl_file=""
        for cand in "${inspect_dir}/ctrl/control" "${inspect_dir}/ctrl/./control"; do
            [ -f "$cand" ] && { ctrl_file="$cand"; break; }
        done
        [ -f "$ctrl_file" ] || die ".ipk 缺少 control 元数据（拒绝安装）: $pkg_base"
        actual_arch="$(sed -n 's/^Architecture:[[:space:]]*//p' "$ctrl_file" | head -n 1 | tr -d '\r[:space:]')"
    else
        # .apk（优先兼容 tar.gz / APKv2 归档；OpenWrt 25.12 APKv3 优先使用 apk adbdump 解析 arch，
        # 无法解析时尝试 apk add --simulate --allow-untrusted 预检并降级告警，依赖 SHA256SUMS 与 apk add 自身校验）
        apk_arch_degraded=0
        if tar -tzf "$pkg_path" > "$members_file" 2>/dev/null; then
            check_archive_members_safe "$members_file"
            tar -xzf "$pkg_path" -C "$inspect_dir"
            if [ -f "${inspect_dir}/.PKGINFO" ]; then
                actual_arch="$(sed -n 's/^arch[[:space:]]*=[[:space:]]*//p' "${inspect_dir}/.PKGINFO" | head -n 1 | tr -d '\r[:space:]')"
            elif [ -f "${inspect_dir}/control" ]; then
                actual_arch="$(sed -n 's/^Architecture:[[:space:]]*//p' "${inspect_dir}/control" | head -n 1 | tr -d '\r[:space:]')"
            fi
        elif command -v apk >/dev/null 2>&1; then
            actual_arch="$(apk adbdump "$pkg_path" 2>/dev/null | sed -n 's/^[[:space:]]*arch[[:space:]]*:[[:space:]]*//p' | head -n 1 | tr -d '\r"'"'"'[:space:]' || true)"
            if [ -z "$actual_arch" ]; then
                actual_arch="$(apk info --allow-untrusted -a "$pkg_path" 2>/dev/null | sed -n 's/^[[:space:]]*arch[[:space:]]*[=:][[:space:]]*//p' | head -n 1 | tr -d '\r"'"'"'[:space:]' || true)"
            fi
            if [ -z "$actual_arch" ]; then
                apk_arch_degraded=1
                if apk add --simulate --allow-untrusted "$pkg_path" >/dev/null 2>&1; then
                    log_warn "无法从 .apk 元数据直接解析架构字段，已通过 apk add --simulate --allow-untrusted 预检；将继续依赖 SHA256SUMS 与 apk add 自身校验: ${pkg_base}"
                else
                    log_warn "无法从 .apk 元数据解析架构字段，且 apk --simulate 预检未通过（可能因离线/缺少索引）；将降级依赖 SHA256SUMS 与后续 apk add 自身校验: ${pkg_base}"
                fi
            fi
        else
            die "无效的 .apk 包格式（非 tar.gz 且当前环境无 apk 命令，拒绝安装）: $pkg_base"
        fi
    fi

    if [ "$expected_fmt" = "ipk" ]; then
        if [ -z "$actual_arch" ]; then
            die "无法从包元数据读取架构字段（拒绝安装）: $pkg_base"
        fi
        if [ "$actual_arch" != "$TM_EXPECTED_ARCH" ]; then
            die "包架构不匹配（拒绝安装）：期望 ${TM_EXPECTED_ARCH}，实际 ${actual_arch} (${pkg_base})"
        fi
        log_ok "包格式与架构核对通过: ${pkg_base}（.${expected_fmt} / arch=${actual_arch}）"
    else
        if [ -n "$actual_arch" ]; then
            arch_matched=0
            if [ "$actual_arch" = "$TM_EXPECTED_ARCH" ]; then
                arch_matched=1
            elif [ "$TM_EXPECTED_ARCH" = "all" ] && [ "$actual_arch" = "noarch" ]; then
                arch_matched=1
            fi
            if [ "$arch_matched" -ne 1 ]; then
                die "包架构不匹配（拒绝安装）：期望 ${TM_EXPECTED_ARCH}，实际 ${actual_arch} (${pkg_base})"
            fi
            log_ok "包格式与架构核对通过: ${pkg_base}（.${expected_fmt} / arch=${actual_arch}）"
        else
            if [ "${apk_arch_degraded:-0}" -ne 1 ]; then
                log_warn "未从 .apk 归档元数据读取到架构字段，降级依赖 SHA256SUMS 与后续 apk add 自身校验: ${pkg_base}"
            fi
            log_ok "包格式预检通过（架构字段降级交由 apk add 校验）: ${pkg_base}（.${expected_fmt}）"
        fi
    fi
}

# ==============================================================================
# 包安装、缓存刷新与 verify-install.sh 自检
# ==============================================================================
reload_luci_and_rpcd() {
    rm -rf "${ROOTFS}/tmp/luci-indexcache" "${ROOTFS}/tmp/luci-indexcache."* "${ROOTFS}/tmp/luci-modulecache"/* "${ROOTFS}/tmp/luci-modulecache."* 2>/dev/null || true
    if [ -z "$ROOTFS" ] && [ -x /etc/init.d/rpcd ]; then
        /etc/init.d/rpcd restart || true
    fi
}

run_post_install_verify() {
    log_step "执行安装后自检 verify-install.sh..."
    verify_script=""
    if [ -f "${INSTALL_ROOT}/istoreos/verify-install.sh" ]; then
        verify_script="${INSTALL_ROOT}/istoreos/verify-install.sh"
    elif [ -f "${SCRIPT_DIR}/verify-install.sh" ]; then
        verify_script="${SCRIPT_DIR}/verify-install.sh"
    else
        die "未找到 verify-install.sh，无法完成安装后自检"
    fi

    if ! TM_ROOTFS="$ROOTFS" ONEKEY_CONFIG_DIR="$CONFIG_DIR" sh "$verify_script" </dev/null; then
        die "安装后自检 verify-install.sh 未通过，请按上方提示修复后重试"
    fi
    log_ok "安装后自检 verify-install.sh 全部通过"
}

install_pkg_with_mgr() {
    pkg_path="$1"

    log_step "调用 ${PKG_MGR} 安装插件包: $(basename -- "$pkg_path")"
    if [ "$PKG_MGR" = "opkg" ]; then
        opkg install --force-reinstall "$pkg_path" || die "opkg 安装失败: $pkg_path"
    else
        apk add --allow-untrusted "$pkg_path" || die "apk 安装失败: $pkg_path"
    fi

    mkdir -p "$CONFIG_DIR" "$BACKUP_DIR"
    chmod 700 "$CONFIG_DIR" "$BACKUP_DIR"

    reload_luci_and_rpcd
    run_post_install_verify

    printf '\n[OK] 安装完成！（包管理器: %s）\n' "$PKG_MGR"
    printf '  1. 打开 OpenWrt / iStoreOS「服务 -> TeslaMate」即是新版页面（页面地址带构建号，不用强制刷新）。\n'
    printf '  2. 本次安装未改动任何现有 Docker 容器、数据卷或已有用户配置。\n'
}

# ==============================================================================
# 模式一：在线模式（从 Release 下载对应格式包 + SHA256SUMS 强制校验）
# ==============================================================================
resolve_release_base_url() {
    if [ -n "$TM_RELEASE_BASE_URL" ]; then
        printf '%s' "${TM_RELEASE_BASE_URL%/}"
        return 0
    fi
    if [ "$TM_RELEASE_TAG" = "latest" ]; then
        printf 'https://github.com/%s/releases/latest/download' "$TM_REPO"
    else
        printf 'https://github.com/%s/releases/download/%s' "$TM_REPO" "$TM_RELEASE_TAG"
    fi
}

do_install_online() {
    umask 022
    log_step "启动在线安装模式（仓库: ${TM_REPO}，标签: ${TM_RELEASE_TAG}）"
    require_root
    detect_pkg_mgr
    check_dependencies 1

    base_url="$(resolve_release_base_url)"
    sums_url="${TM_SHA256SUMS_URL:-${base_url}/SHA256SUMS.txt}"

    make_tmp_dir
    dl_dir="${TMP_WORK_DIR}/download"
    mkdir -p "$dl_dir"
    sums_local="${dl_dir}/SHA256SUMS.txt"
    selected_sum="${TMP_WORK_DIR}/selected.sha256"

    log_step "下载 SHA256SUMS.txt: ${sums_url}"
    download_file "$sums_url" "$sums_local"
    log_ok "已下载 SHA256SUMS.txt"

    log_step "解析并校核 SHA256SUMS.txt，匹配 .${PKG_FMT} 安装包..."
    pkg_filename="$(validate_sums_and_select_pkg "$sums_local" "$PKG_FMT" "$TM_PKG_FILENAME" "$selected_sum")"
    log_info "已锁定目标安装包: ${pkg_filename}"

    pkg_url="${TM_PKG_URL:-${base_url}/${pkg_filename}}"
    pkg_local="${dl_dir}/${pkg_filename}"

    log_step "下载安装包: ${pkg_url}"
    download_file "$pkg_url" "$pkg_local"
    log_ok "已下载安装包: ${pkg_filename}"

    log_step "执行强制 SHA256 校验（不符直接拒绝安装）..."
    verify_file_against_selected_sum "$selected_sum" "$dl_dir"

    log_step "核对包格式与架构（${TM_EXPECTED_ARCH}）..."
    verify_package_file "$pkg_local" "$PKG_FMT"

    install_pkg_with_mgr "$pkg_local"
}

# ==============================================================================
# 模式二-A：离线本地包安装（.ipk / .apk）
# ==============================================================================
do_install_offline_pkg() {
    umask 022
    log_step "启动离线本地包安装模式: ${OFFLINE_PKG}"
    require_root
    detect_pkg_mgr
    check_dependencies 0

    [ -f "$OFFLINE_PKG" ] || die "本地包文件不存在: $OFFLINE_PKG"

    pkg_dir="$(CDPATH= cd -- "$(dirname -- "$OFFLINE_PKG")" && pwd)"
    pkg_base="$(basename -- "$OFFLINE_PKG")"

    # 若显式指定 --sha256sums 或同目录存在 SHA256SUMS.txt，则强制校验
    sums_path="$OFFLINE_SHA256SUMS"
    if [ -z "$sums_path" ] && [ -f "${pkg_dir}/SHA256SUMS.txt" ]; then
        sums_path="${pkg_dir}/SHA256SUMS.txt"
        log_info "检测到同目录 SHA256SUMS.txt，自动执行强制校验: ${sums_path}"
    fi
    if [ -n "$sums_path" ]; then
        make_tmp_dir
        selected_sum="${TMP_WORK_DIR}/selected.sha256"
        log_step "校核离线包 SHA256SUMS: ${sums_path}"
        validate_sums_and_select_pkg "$sums_path" "$PKG_FMT" "$pkg_base" "$selected_sum" >/dev/null
        verify_file_against_selected_sum "$selected_sum" "$pkg_dir"
    else
        log_warn "未提供 SHA256SUMS.txt，跳过离线包哈希比对（建议配合 --sha256sums 使用）"
    fi

    log_step "核对离线包格式与架构（${TM_EXPECTED_ARCH}）..."
    verify_package_file "$OFFLINE_PKG" "$PKG_FMT"

    install_pkg_with_mgr "$OFFLINE_PKG"
}

# ==============================================================================
# 模式二-B：离线源码目录覆盖安装（保留现有能力作回滚，同步 打包模块 新增模板）
# ==============================================================================
do_install_offline_source() {
    # 固定 umask，避免宿主机 umask 077 时新建目录 700 导致 uhttpd 403
    umask 022
    log_step "启动离线源码覆盖安装模式（回滚/直装）"
    require_root
    check_dependencies 0

    src_root="${SOURCE_DIR:-$REPO_ROOT}"
    luci_src="${src_root}/istoreos/luci-app-teslamate"
    common_src="${src_root}/common"
    verify_src="${src_root}/istoreos/verify-install.sh"

    [ -d "$luci_src" ] || die "未找到 LuCI 源码目录: $luci_src"
    [ -d "$common_src" ] || die "未找到 common 脚本目录: $common_src"
    [ -f "$verify_src" ] || die "未找到自检脚本: $verify_src"

    log_step "安装维护脚本与只读模板到 ${INSTALL_ROOT}/common ..."
    mkdir -p "${INSTALL_ROOT}/common/zh-pack" "${INSTALL_ROOT}/common/locales" "${INSTALL_ROOT}/istoreos"

    for s in \
        lib.sh task-runner.sh backup.sh backup-manage.sh restore.sh \
        check-update.sh fakeip-check.sh grafana-password.sh token-status.sh \
        upgrade.sh rollback.sh cn-dashboards.sh bundle.sh port-change.sh \
        diag-bundle.sh docker-disk.sh alert-engine.sh alert-hook.sh tm-cli.sh \
        registry-check.sh wizard.sh offsite-backup.sh self-update.sh; do
        cp "${common_src}/${s}" "${INSTALL_ROOT}/common/${s}"
    done
    cp "${verify_src}" "${INSTALL_ROOT}/istoreos/verify-install.sh"
    cp "${common_src}/zh-pack/apply-zh.sh" "${INSTALL_ROOT}/common/zh-pack/apply-zh.sh"
    cp "${common_src}/zh-pack/zh_map.json" "${INSTALL_ROOT}/common/zh-pack/zh_map.json"
    # uid_map.json 如宿主机已导出过本机映射则保留，否则复制默认模板
    if [ ! -f "${INSTALL_ROOT}/common/zh-pack/uid_map.json" ]; then
        cp "${common_src}/zh-pack/uid_map.json" "${INSTALL_ROOT}/common/zh-pack/uid_map.json"
    fi
    cp "${common_src}/locales/zh.json" "${INSTALL_ROOT}/common/locales/zh.json"
    cp "${common_src}/locales/en.json" "${INSTALL_ROOT}/common/locales/en.json"
    cp "${common_src}/locales/check-locales.sh" "${INSTALL_ROOT}/common/locales/check-locales.sh"
    # 打包模块 新增入包的只读模板同步落位（644，绝不覆盖用户 compose 目录）
    cp "${common_src}/docker-compose.yml" "${INSTALL_ROOT}/common/docker-compose.yml"
    cp "${common_src}/.env.example" "${INSTALL_ROOT}/common/.env.example"
    # registries.conf 如宿主机已自定义则保留，否则复制默认模板
    if [ ! -f "${INSTALL_ROOT}/common/registries.conf" ]; then
        cp "${common_src}/registries.conf" "${INSTALL_ROOT}/common/registries.conf"
    fi

    chmod 755 "${INSTALL_ROOT}" "${INSTALL_ROOT}/common" "${INSTALL_ROOT}/istoreos" \
        "${INSTALL_ROOT}/common/zh-pack" "${INSTALL_ROOT}/common/locales"
    chmod 644 \
        "${INSTALL_ROOT}/common/zh-pack/zh_map.json" \
        "${INSTALL_ROOT}/common/zh-pack/uid_map.json" \
        "${INSTALL_ROOT}/common/locales/zh.json" \
        "${INSTALL_ROOT}/common/locales/en.json" \
        "${INSTALL_ROOT}/common/docker-compose.yml" \
        "${INSTALL_ROOT}/common/.env.example" \
        "${INSTALL_ROOT}/common/registries.conf"
    chmod 755 \
        "${INSTALL_ROOT}/common/lib.sh" \
        "${INSTALL_ROOT}/common/task-runner.sh" \
        "${INSTALL_ROOT}/common/backup.sh" \
        "${INSTALL_ROOT}/common/backup-manage.sh" \
        "${INSTALL_ROOT}/common/restore.sh" \
        "${INSTALL_ROOT}/common/check-update.sh" \
        "${INSTALL_ROOT}/common/fakeip-check.sh" \
        "${INSTALL_ROOT}/common/grafana-password.sh" \
        "${INSTALL_ROOT}/common/token-status.sh" \
        "${INSTALL_ROOT}/common/upgrade.sh" \
        "${INSTALL_ROOT}/common/rollback.sh" \
        "${INSTALL_ROOT}/common/cn-dashboards.sh" \
        "${INSTALL_ROOT}/common/bundle.sh" \
        "${INSTALL_ROOT}/common/port-change.sh" \
        "${INSTALL_ROOT}/common/diag-bundle.sh" \
        "${INSTALL_ROOT}/common/docker-disk.sh" \
        "${INSTALL_ROOT}/common/alert-engine.sh" \
        "${INSTALL_ROOT}/common/alert-hook.sh" \
        "${INSTALL_ROOT}/common/tm-cli.sh" \
        "${INSTALL_ROOT}/common/registry-check.sh" \
        "${INSTALL_ROOT}/common/wizard.sh" \
        "${INSTALL_ROOT}/common/offsite-backup.sh" \
        "${INSTALL_ROOT}/common/self-update.sh" \
        "${INSTALL_ROOT}/istoreos/verify-install.sh" \
        "${INSTALL_ROOT}/common/zh-pack/apply-zh.sh" \
        "${INSTALL_ROOT}/common/locales/check-locales.sh"

    log_step "安装 LuCI 插件文件（RPCD + CGI + Menu + ACL + View + Locales）..."
    mkdir -p \
        "${ROOTFS}/usr/libexec/rpcd" \
        "${ROOTFS}/usr/share/luci/menu.d" \
        "${ROOTFS}/usr/share/rpcd/acl.d" \
        "${ROOTFS}/www/luci-static/resources/view/teslamate/locales" \
        "${ROOTFS}/www/cgi-bin" \
        "${ROOTFS}/etc/config"

    cp "${luci_src}/root/usr/libexec/rpcd/luci.teslamate" "${ROOTFS}/usr/libexec/rpcd/luci.teslamate"
    chmod 755 "${ROOTFS}/usr/libexec/rpcd/luci.teslamate"
    cp "${luci_src}/root/www/cgi-bin/teslamate-transfer" "${ROOTFS}/www/cgi-bin/teslamate-transfer"
    chmod 755 "${ROOTFS}/www/cgi-bin/teslamate-transfer"

    cp "${luci_src}/root/usr/share/rpcd/acl.d/luci-app-teslamate.json" "${ROOTFS}/usr/share/rpcd/acl.d/luci-app-teslamate.json"
    # 缓存失效：view 文件名与 menu 路径带页面构建号，浏览器从未缓存过新 URL，
    # 更新后直接打开即新版，不用强制刷新。构建号取 common/lib.sh TM_PAGE_BUILD。
    page_build="$(sed -n 's/^TM_PAGE_BUILD="\([^"]*\)".*/\1/p' "${common_src}/lib.sh" | head -1)"
    # 构建号只许 [A-Za-z0-9_-]：LuCI require 把类名里的 . 换成 /，带点会拼错 URL 白屏，
    # 非法构建号直接拒绝安装，不许降级成固定名掩盖问题
    case "$page_build" in
        ""|*[!A-Za-z0-9_-]*)
            die "页面构建号非法（只许字母/数字/连字符/下划线，禁止带点）: '${page_build}'，请核对 common/lib.sh TM_PAGE_BUILD"
            ;;
    esac
    js_build="$(sed -n "s/.*TM_PAGE_BUILD_JS = '\([^']*\)'.*/\1/p" "${luci_src}/htdocs/luci-static/resources/view/teslamate/overview-v012.js" | head -1)"
    if [ "$js_build" != "$page_build" ]; then
        die "页面构建号不一致：lib.sh=${page_build}，前端 JS=${js_build:-未知}，同步后再装（不一致会让旧页面提示条永远刷不掉）"
    fi
    view_name="overview-${page_build}"
    rm -f "${ROOTFS}/www/luci-static/resources/view/teslamate"/overview*.js
    cp "${luci_src}/htdocs/luci-static/resources/view/teslamate/overview-v012.js" "${ROOTFS}/www/luci-static/resources/view/teslamate/${view_name}.js"
    sed "s#teslamate/overview-[A-Za-z0-9._-]*#teslamate/${view_name}#" \
        "${luci_src}/root/usr/share/luci/menu.d/luci-app-teslamate.json" \
        > "${ROOTFS}/usr/share/luci/menu.d/luci-app-teslamate.json"
    # 同步双语唯一真源 common/locales/{zh,en}.json 到 LuCI 静态目录供前端 fetch 加载
    cp "${common_src}/locales/zh.json" "${ROOTFS}/www/luci-static/resources/view/teslamate/locales/zh.json"
    cp "${common_src}/locales/en.json" "${ROOTFS}/www/luci-static/resources/view/teslamate/locales/en.json"

    # LuCI 静态文件与 menu/acl 必须 644，否则 uhttpd 返回 403
    chmod 644 \
        "${ROOTFS}/usr/share/luci/menu.d/luci-app-teslamate.json" \
        "${ROOTFS}/usr/share/rpcd/acl.d/luci-app-teslamate.json" \
        "${ROOTFS}/www/luci-static/resources/view/teslamate/${view_name}.js" \
        "${ROOTFS}/www/luci-static/resources/view/teslamate/locales/zh.json" \
        "${ROOTFS}/www/luci-static/resources/view/teslamate/locales/en.json"
    chmod 755 \
        "${ROOTFS}/www/luci-static/resources/view/teslamate" \
        "${ROOTFS}/www/luci-static/resources/view/teslamate/locales" \
        "${ROOTFS}/usr/share/luci/menu.d" \
        "${ROOTFS}/usr/share/rpcd/acl.d" \
        "${ROOTFS}/usr/libexec/rpcd"

    # 用户配置与密钥目录分离：已存在则绝不覆盖
    if [ ! -f "${ROOTFS}/etc/config/teslamate" ]; then
        cp "${luci_src}/root/etc/config/teslamate" "${ROOTFS}/etc/config/teslamate"
        chmod 644 "${ROOTFS}/etc/config/teslamate"
        log_info "已初始化默认 UCI 配置: ${ROOTFS}/etc/config/teslamate"
    else
        log_info "检测到已有 ${ROOTFS}/etc/config/teslamate，保持不变"
    fi
    chmod 644 "${ROOTFS}/etc/config/teslamate"

    mkdir -p "$CONFIG_DIR" "$BACKUP_DIR"
    chmod 700 "$CONFIG_DIR" "$BACKUP_DIR"

    reload_luci_and_rpcd
    run_post_install_verify

    printf '\n[OK] 离线源码安装完成！\n'
    printf '  1. 打开 OpenWrt / iStoreOS「服务 -> TeslaMate」即是新版页面（页面地址带构建号，不用强制刷新）。\n'
    printf '  2. 如需启用仪表盘汉化，请在 %s/grafana.env (chmod 600) 中写入 GRAFANA_URL 和 GRAFANA_TOKEN。\n' "$CONFIG_DIR"
    printf '  3. 本次安装未改动任何现有 Docker 容器或数据卷。\n'
}

# ==============================================================================
# 干净卸载（多重确认 + 严格安全护栏，绝不删用户配置/备份/Docker卷）
# ==============================================================================
guard_install_root_for_uninstall() {
    case "$INSTALL_ROOT" in
        ""|"/"|"$ROOTFS"|"${ROOTFS}/"|"${ROOTFS}/etc"|"${ROOTFS}/etc/"*|"${ROOTFS}/var"|"${ROOTFS}/var/"*|*..*|"$CONFIG_DIR"|"$BACKUP_DIR")
            die "安全拦截：拒绝删除受保护或异常目录: ${INSTALL_ROOT}"
            ;;
        */usr/share/teslamate-onekey)
            ;;
        *)
            die "安全拦截：INSTALL_ROOT 必须为 .../usr/share/teslamate-onekey，拒绝删除: ${INSTALL_ROOT}"
            ;;
    esac
}

confirm_uninstall() {
    printf '\n================ 卸载影响与保留清单 ================\n'
    printf '[将删除] LuCI 插件文件（RPCD / CGI / Menu / ACL / View / 前端 locales）\n'
    printf '[将删除] %s（维护脚本与只读模板）\n' "$INSTALL_ROOT"
    printf '[必保留] %s/etc/config/teslamate（UCI 用户配置）\n' "$ROOTFS"
    printf '[必保留] %s（密钥/webhook/rclone/状态文件）\n' "$CONFIG_DIR"
    printf '[必保留] %s（备份目录）\n' "$BACKUP_DIR"
    printf '[必保留] 所有 Docker 容器、compose 目录与 Docker 数据卷\n'
    printf '====================================================\n\n'

    if [ "$UNINSTALL_YES" -eq 1 ] && [ "$UNINSTALL_TOKEN" = "UNINSTALL" ]; then
        log_info "已收到显式双重非交互确认（--yes + --confirm-token UNINSTALL），继续卸载..."
        return 0
    fi
    if [ "$UNINSTALL_YES" -eq 1 ] && [ "$UNINSTALL_TOKEN" != "UNINSTALL" ]; then
        die "破坏性操作需要双重确认：单独 --yes 不可跳过，必须同时传入 --confirm-token UNINSTALL"
    fi

    printf '确认第 1/2 步：输入 yes 继续卸载插件（不会删用户配置/备份/Docker卷）: '
    if ! IFS= read -r ans1; then
        die "已取消卸载（未收到第 1 步确认输入）"
    fi
    ans1="$(printf '%s' "$ans1" | tr -d '\r')"
    [ "$ans1" = "yes" ] || die "已取消卸载（第 1 步需输入 yes）"

    printf '确认第 2/2 步：输入 UNINSTALL 执行卸载: '
    if ! IFS= read -r ans2; then
        die "已取消卸载（未收到第 2 步确认输入）"
    fi
    ans2="$(printf '%s' "$ans2" | tr -d '\r')"
    [ "$ans2" = "UNINSTALL" ] || die "已取消卸载（第 2 步需输入 UNINSTALL）"
}

do_uninstall() {
    require_root
    guard_install_root_for_uninstall
    confirm_uninstall

    log_step "检查并卸载系统包（若通过 opkg/apk 安装）..."
    if command -v opkg >/dev/null 2>&1; then
        if opkg list-installed 2>/dev/null | grep -Eq "^${TM_PKG_NAME}[[:space:]]"; then
            opkg remove "$TM_PKG_NAME" || log_warn "opkg remove ${TM_PKG_NAME} 返回非零，继续清理残留插件文件"
        fi
    fi
    if command -v apk >/dev/null 2>&1; then
        if apk info -e "$TM_PKG_NAME" >/dev/null 2>&1; then
            apk del "$TM_PKG_NAME" || log_warn "apk del ${TM_PKG_NAME} 返回非零，继续清理残留插件文件"
        fi
    fi

    log_step "清理 LuCI 插件文件与 ${INSTALL_ROOT}..."
    rm -f "${ROOTFS}/usr/libexec/rpcd/luci.teslamate"
    rm -f "${ROOTFS}/www/cgi-bin/teslamate-transfer"
    rm -f "${ROOTFS}/usr/share/luci/menu.d/luci-app-teslamate.json"
    rm -f "${ROOTFS}/usr/share/rpcd/acl.d/luci-app-teslamate.json"
    rm -f "${ROOTFS}/www/luci-static/resources/view/teslamate"/overview*.js
    rm -f "${ROOTFS}/www/luci-static/resources/view/teslamate/locales/zh.json" \
          "${ROOTFS}/www/luci-static/resources/view/teslamate/locales/en.json"
    rmdir "${ROOTFS}/www/luci-static/resources/view/teslamate/locales" 2>/dev/null || true
    rmdir "${ROOTFS}/www/luci-static/resources/view/teslamate" 2>/dev/null || true
    rm -rf "${INSTALL_ROOT}"

    reload_luci_and_rpcd

    log_ok "已干净卸载插件与 ${INSTALL_ROOT}。"
    log_info "已保留：${ROOTFS}/etc/config/teslamate、${CONFIG_DIR}、${BACKUP_DIR} 以及全部 Docker 容器与数据卷。"
}

# ==============================================================================
# 生成随机密钥 .env（保留既有功能）
# ==============================================================================
gen_random_hex() {
    bytes="$1"
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex "$bytes"
    elif [ -r /dev/urandom ]; then
        od -An -tx1 -N "$bytes" /dev/urandom | tr -d ' \n'
    else
        die "无法生成随机密钥：系统缺少 openssl 且 /dev/urandom 不可读"
    fi
}

generate_env_file() {
    target_dir="$1"
    case "$target_dir" in
        /www|/www/*|*/www|*/www/*)
            die "安全拦截：禁止在 Web 目录下生成 .env ($target_dir)"
            ;;
    esac
    mkdir -p "$target_dir"
    target_env="${target_dir}/.env"
    [ ! -e "$target_env" ] || die "目标文件已存在，拒绝覆盖: $target_env"

    env_tpl=""
    if [ -f "${REPO_ROOT}/common/.env.example" ]; then
        env_tpl="${REPO_ROOT}/common/.env.example"
    elif [ -f "${INSTALL_ROOT}/common/.env.example" ]; then
        env_tpl="${INSTALL_ROOT}/common/.env.example"
    else
        die "未找到 .env.example 模板"
    fi

    enc_key="$(gen_random_hex 32)"
    db_pass="$(gen_random_hex 24)"
    gf_pass="$(gen_random_hex 16)"

    umask 077
    sed \
        -e "s|^ENCRYPTION_KEY=.*|ENCRYPTION_KEY=${enc_key}|" \
        -e "s|^DATABASE_PASS=.*|DATABASE_PASS=${db_pass}|" \
        -e "s|^GF_SECURITY_ADMIN_PASSWORD=.*|GF_SECURITY_ADMIN_PASSWORD=${gf_pass}|" \
        "$env_tpl" > "$target_env"
    chmod 600 "$target_env"

    log_ok "已生成随机密钥配置: ${target_env} (权限 600)"
    printf '下一步：\n'
    printf '  1. 编辑 %s，将 LAN_IP 和 VIRTUAL_HOST 改为你的宿主机局域网 IP（切勿填 0.0.0.0）\n' "$target_env"
    printf '  2. 立刻将 ENCRYPTION_KEY 离线备份到安全位置！\n'
    printf '  3. 首次登录 Grafana 后确认密码安全并按需修改。\n'
}

# ==============================================================================
# 参数解析与分发
# ==============================================================================
while [ $# -gt 0 ]; do
    case "$1" in
        --mode)
            [ $# -ge 2 ] || die "缺少 --mode 参数（online / offline）"
            MODE="$2"
            shift 2
            ;;
        --online)
            MODE="online"
            shift
            ;;
        --offline)
            MODE="offline"
            shift
            ;;
        --pkg)
            [ $# -ge 2 ] || die "缺少 --pkg 文件路径参数"
            OFFLINE_PKG="$2"
            [ -n "$MODE" ] || MODE="offline"
            shift 2
            ;;
        --sha256sums)
            [ $# -ge 2 ] || die "缺少 --sha256sums 文件路径参数"
            OFFLINE_SHA256SUMS="$2"
            shift 2
            ;;
        --source-dir)
            [ $# -ge 2 ] || die "缺少 --source-dir 目录路径参数"
            SOURCE_DIR="$2"
            [ -n "$MODE" ] || MODE="offline"
            shift 2
            ;;
        --pkg-mgr)
            [ $# -ge 2 ] || die "缺少 --pkg-mgr 参数（auto / opkg / apk）"
            TM_PKG_MGR="$2"
            shift 2
            ;;
        --repo)
            [ $# -ge 2 ] || die "缺少 --repo 参数"
            TM_REPO="$2"
            shift 2
            ;;
        --tag)
            [ $# -ge 2 ] || die "缺少 --tag 参数"
            TM_RELEASE_TAG="$2"
            shift 2
            ;;
        --release-url)
            [ $# -ge 2 ] || die "缺少 --release-url 参数"
            TM_RELEASE_BASE_URL="$2"
            shift 2
            ;;
        --pkg-filename)
            [ $# -ge 2 ] || die "缺少 --pkg-filename 参数"
            TM_PKG_FILENAME="$2"
            shift 2
            ;;
        --uninstall)
            ACTION="uninstall"
            shift
            ;;
        --yes)
            UNINSTALL_YES=1
            shift
            ;;
        --confirm-token)
            [ $# -ge 2 ] || die "缺少 --confirm-token 参数"
            UNINSTALL_TOKEN="$2"
            shift 2
            ;;
        --generate-env)
            [ $# -ge 2 ] || die "缺少 --generate-env 目标目录参数"
            ACTION="generate_env"
            GEN_ENV_DIR="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "不支持的参数: $1（运行 --help 查看用法）"
            ;;
    esac
done

case "$ACTION" in
    uninstall)
        do_uninstall
        ;;
    generate_env)
        generate_env_file "$GEN_ENV_DIR"
        ;;
    install)
        if [ -z "$MODE" ]; then
            if [ -d "${SCRIPT_DIR}/luci-app-teslamate" ] && [ -d "${REPO_ROOT}/common" ]; then
                MODE="offline"
            else
                MODE="online"
            fi
        fi
        case "$MODE" in
            online)
                do_install_online
                ;;
            offline)
                if [ -n "$OFFLINE_PKG" ]; then
                    do_install_offline_pkg
                else
                    do_install_offline_source
                fi
                ;;
            *)
                die "不支持的 --mode 取值: $MODE（仅支持 online / offline）"
                ;;
        esac
        ;;
esac
