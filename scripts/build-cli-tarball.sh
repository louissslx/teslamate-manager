#!/bin/sh
# 通用 NAS CLI 发布包组包与内容断言脚本
# 产出：teslamate-onekey-cli-<ver>.tar.gz（及可选 SHA256SUMS.txt）
# 契约：
#   1. 严格从 scripts/package-manifest.tsv（scope=common）白名单取文件，绝不打入内部报告/密钥/LuCI 文件
#   2. 包结构：teslamate-onekey-cli-<ver>/{tm-cli,VERSION,common/...}
#   3. 强制 POSIX 权限位（脚本/tm-cli=755，JSON/模板/VERSION=644）
#   4. 组包后自动解包并用 scripts/verify-package-tree.sh（scope=common）+ 黑名单/路径穿越断言复验
#
# 用法：
#   sh scripts/build-cli-tarball.sh [--version <ver>] [--out-dir <dir>] [--verify-only <tar.gz>]

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
MANIFEST="${SCRIPT_DIR}/package-manifest.tsv"
VERIFY_TREE="${SCRIPT_DIR}/verify-package-tree.sh"
MAKEFILE_PATH="${REPO_ROOT}/istoreos/luci-app-teslamate/Makefile"
SHA_SCRIPT="${SCRIPT_DIR}/sha256sums.sh"

VERSION=""
OUT_DIR="${REPO_ROOT}/dist"
VERIFY_ONLY=""

usage() {
    sed -n '2,12p' "$0"
}

die() {
    printf '[FAIL] %s\n' "$1" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version) [ $# -ge 2 ] || die "缺少 --version 参数"; VERSION="$2"; shift 2 ;;
        --out-dir) [ $# -ge 2 ] || die "缺少 --out-dir 参数"; OUT_DIR="$2"; shift 2 ;;
        --verify-only) [ $# -ge 2 ] || die "缺少 --verify-only 参数"; VERIFY_ONLY="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "不支持的参数: $1" ;;
    esac
done

# 解析默认版本号（与 Makefile PKG_VERSION 保持一致）
if [ -z "$VERSION" ] && [ -f "$MAKEFILE_PATH" ]; then
    VERSION="$(awk -F ':=' '/^PKG_VERSION:=/{gsub(/[[:space:]]|\r/, "", $2); print $2; exit}' "$MAKEFILE_PATH" 2>/dev/null || true)"
fi
[ -n "$VERSION" ] || VERSION="0.1.2"

# 版本对账：Makefile PKG_VERSION / lib.sh TM_TOOL_VERSION（运行时单一来源）/
# 本脚本兜底版本三处必须一致，改版漏改任何一处直接报错，不打包错版。
LIB_VERSION="$(sed -n 's/^TM_TOOL_VERSION="\([^"]*\)".*/\1/p' "${REPO_ROOT}/common/lib.sh" 2>/dev/null | head -n 1)"
MAKE_VERSION=""
if [ -f "$MAKEFILE_PATH" ]; then
    MAKE_VERSION="$(awk -F ':=' '/^PKG_VERSION:=/{gsub(/[[:space:]]|\r/, "", $2); print $2; exit}' "$MAKEFILE_PATH" 2>/dev/null || true)"
fi
if [ -n "$LIB_VERSION" ] && [ -n "$MAKE_VERSION" ] && [ "$LIB_VERSION" != "$MAKE_VERSION" ]; then
    die "版本号不一致：lib.sh TM_TOOL_VERSION=${LIB_VERSION}，Makefile PKG_VERSION=${MAKE_VERSION}，请同步后再打包"
fi
if [ -n "$LIB_VERSION" ] && [ "$VERSION" != "$LIB_VERSION" ]; then
    die "版本号不一致：打包版本=${VERSION}，lib.sh TM_TOOL_VERSION=${LIB_VERSION}，请同步后再打包"
fi

case "$VERSION" in
    *[!/A-Za-z0-9._-]*|*..*|*/*)
        die "非法版本号: $VERSION"
        ;;
esac

[ -f "$MANIFEST" ] || die "缺少清单文件: $MANIFEST"
[ -f "$VERIFY_TREE" ] || die "缺少树断言脚本: $VERIFY_TREE"

find_python() {
    for cand in python3 python; do
        if command -v "$cand" >/dev/null 2>&1 && "$cand" --version >/dev/null 2>&1; then
            printf '%s' "$cand"
            return 0
        fi
    done
    return 1
}

# 验证已有 tar.gz 的内容、权限位、无路径穿越、无内部文档/密钥/LuCI 文件
verify_tarball() {
    tar_path="$1"
    [ -f "$tar_path" ] || die "待校验 tar.gz 不存在: $tar_path"

    tmp_verify="$(mktemp -d)"
    trap 'rm -rf "$tmp_verify"' EXIT

    py="$(find_python || true)"
    if [ -n "$py" ]; then
        "$py" - "$tar_path" "$MANIFEST" "$tmp_verify" <<'PYEOF'
import os
import re
import sys
import tarfile

tar_path, manifest_path, extract_dir = sys.argv[1], sys.argv[2], sys.argv[3]

expected_common = {}
with open(manifest_path, "r", encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) < 5:
            continue
        scope, mode, src_rel, pkg_path, _ = parts[:5]
        if scope != "common":
            continue
        rel = pkg_path.replace("/usr/share/teslamate-onekey/", "", 1).lstrip("/")
        expected_common[rel] = mode

forbidden_re = re.compile(
    r"(^|/)(\.env($|\.(?!example$))|.*\.env$|rclone\.conf$|webhook\.(conf|json)$|alert\.(conf|json)$|"
    r"alert-state\.json$|backup-status\.json$|.*\.md$|.*报告.*|.*HANDOFF.*|.*\.(key|pem|crt|p12|ipk|apk)$|"
    r"istoreos/|etc/teslamate-onekey/|var/backups/teslamate-onekey/)",
    re.IGNORECASE,
)

errors = []
seen_files = {}
top_dirs = set()

with tarfile.open(tar_path, "r:gz") as tf:
    for m in tf.getmembers():
        name = m.name.lstrip("./")
        if not name:
            continue
        if name.startswith("/") or ".." in name.split("/"):
            errors.append(f"路径穿越或绝对路径成员: {m.name}")
            continue
        top_dirs.add(name.split("/")[0])
        if m.isdir():
            continue
        if not m.isfile():
            errors.append(f"禁止非常规文件（符号链接/设备等）: {m.name}")
            continue
        if forbidden_re.search(name):
            errors.append(f"命中禁止入包文件（内部文档/密钥/LuCI）: {name}")
            continue
        parts = name.split("/", 1)
        if len(parts) != 2:
            errors.append(f"顶层散落文件（必须位于包根目录内）: {name}")
            continue
        sub = parts[1]
        seen_files[sub] = format(m.mode & 0o777, "o")

if len(top_dirs) != 1:
    errors.append(f"包顶层目录必须唯一，当前: {sorted(top_dirs)}")

# 检查顶层必需入口与白名单
allowed_top_files = {"tm-cli": "755", "VERSION": "644"}
all_expected = dict(allowed_top_files)
all_expected.update(expected_common)

for rel, exp_mode in sorted(all_expected.items()):
    if rel not in seen_files:
        errors.append(f"缺失文件: {rel}")
    elif seen_files[rel] != exp_mode:
        errors.append(f"权限不符: {rel} 实际={seen_files[rel]} 期望={exp_mode}")

for rel in sorted(seen_files):
    if rel not in all_expected:
        errors.append(f"发现清单外多余文件: {rel}")

if errors:
    for e in errors:
        print(f"[FAIL] {e}", file=sys.stderr)
    sys.exit(1)

# 同时落盘并生成 mode-map 交由 verify-package-tree.sh 复验 common/ 子树
mode_map = os.path.join(extract_dir, "common.modes")
common_root = os.path.join(extract_dir, "common_tree")
os.makedirs(common_root, exist_ok=True)
with tarfile.open(tar_path, "r:gz") as tf, open(mode_map, "w", encoding="utf-8") as mf:
    for m in tf.getmembers():
        if not m.isfile():
            continue
        parts = m.name.lstrip("./").split("/", 1)
        if len(parts) != 2 or not parts[1].startswith("common/"):
            continue
        rel_in_common = parts[1][len("common/"):]
        dst = os.path.join(common_root, rel_in_common)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        with tf.extractfile(m) as src_f, open(dst, "wb") as dst_f:
            dst_f.write(src_f.read())
        mf.write(f"{format(m.mode & 0o777, 'o')}\t{rel_in_common}\n")

print(f"[OK] tar.gz 归档成员与权限断言通过（总文件数={len(seen_files)}, common={len(expected_common)}, 入口=tm-cli+VERSION）")
PYEOF
        sh "$VERIFY_TREE" \
            --root "${tmp_verify}/common_tree" \
            --manifest "$MANIFEST" \
            --scope common \
            --strip-prefix "/usr/share/teslamate-onekey/common" \
            --mode-map "${tmp_verify}/common.modes"
    else
        # 无 python3 时的纯 POSIX tar + verify-package-tree.sh 校验路径
        tar -tzf "$tar_path" | while IFS= read -r entry; do
            case "$entry" in
                /*|*../*|*/..|..) die "路径穿越或绝对路径成员: $entry" ;;
                *.md|*报告*|*HANDOFF*|*.key|*.pem|*.env|*/istoreos/*)
                    case "$(basename -- "$entry")" in
                        .env.example) ;;
                        *) die "命中禁止入包文件: $entry" ;;
                    esac
                    ;;
            esac
        done
        tar -xzf "$tar_path" -C "$tmp_verify"
        top_dir="$(find "$tmp_verify" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
        [ -n "$top_dir" ] || die "解包后未找到顶层目录"
        [ -f "${top_dir}/tm-cli" ] || die "缺少顶层入口: tm-cli"
        sh "$VERIFY_TREE" \
            --root "${top_dir}/common" \
            --manifest "$MANIFEST" \
            --scope common \
            --strip-prefix "/usr/share/teslamate-onekey/common"
    fi

    rm -rf "$tmp_verify"
    trap - EXIT
}

if [ -n "$VERIFY_ONLY" ]; then
    verify_tarball "$VERIFY_ONLY"
    exit 0
fi

mkdir -p "$OUT_DIR"
PKG_BASE="teslamate-onekey-cli-${VERSION}"
TAR_OUT="${OUT_DIR}/${PKG_BASE}.tar.gz"

py="$(find_python || true)"
if [ -n "$py" ]; then
    # 使用 python tarfile 严格写入 POSIX 755/644 权限位与确定性排序（兼容 Windows/Linux）
    "$py" - "$REPO_ROOT" "$MANIFEST" "$PKG_BASE" "$VERSION" "$TAR_OUT" <<'PYEOF'
import io
import os
import sys
import tarfile

repo_root, manifest_path, pkg_base, version, tar_out = sys.argv[1:6]

entries = []
with open(manifest_path, "r", encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) < 5:
            continue
        scope, mode_str, src_rel, pkg_path, _ = parts[:5]
        if scope != "common":
            continue
        rel_in_pkg = pkg_path.replace("/usr/share/teslamate-onekey/", "", 1).lstrip("/")
        entries.append((src_rel, rel_in_pkg, int(mode_str, 8)))

launcher_content = (
    "#!/bin/sh\n"
    "# TeslaMate OneKey NAS CLI launcher\n"
    'BASE_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"\n'
    'exec sh "${BASE_DIR}/common/tm-cli.sh" "$@"\n'
).encode("utf-8")

version_content = (version + "\n").encode("utf-8")

with tarfile.open(tar_out, "w:gz") as tf:
    # 顶层目录与入口脚本
    for name, data, mode in [
        (f"{pkg_base}/tm-cli", launcher_content, 0o755),
        (f"{pkg_base}/VERSION", version_content, 0o644),
    ]:
        ti = tarfile.TarInfo(name=name)
        ti.size = len(data)
        ti.mode = mode
        ti.uid = 0
        ti.gid = 0
        ti.uname = "root"
        ti.gname = "root"
        ti.mtime = 0
        tf.addfile(ti, io.BytesIO(data))

    for src_rel, rel_in_pkg, mode in sorted(entries, key=lambda x: x[1]):
        src_full = os.path.join(repo_root, *src_rel.split("/"))
        if not os.path.isfile(src_full):
            print(f"[FAIL] 缺失源文件: {src_full}", file=sys.stderr)
            sys.exit(1)
        data = open(src_full, "rb").read()
        ti = tarfile.TarInfo(name=f"{pkg_base}/{rel_in_pkg}")
        ti.size = len(data)
        ti.mode = mode
        ti.uid = 0
        ti.gid = 0
        ti.uname = "root"
        ti.gname = "root"
        ti.mtime = 0
        tf.addfile(ti, io.BytesIO(data))

print(f"[OK] 已生成 CLI 发布包: {tar_out} (common={len(entries)} 文件 + tm-cli + VERSION)")
PYEOF
else
    # 纯 POSIX sh + tar 兜底组包
    tmp_stage="$(mktemp -d)"
    trap 'rm -rf "$tmp_stage"' EXIT
    pkg_dir="${tmp_stage}/${PKG_BASE}"
    mkdir -p "${pkg_dir}/common/zh-pack" "${pkg_dir}/common/locales"

    cat > "${pkg_dir}/tm-cli" <<'EOF'
#!/bin/sh
# TeslaMate OneKey NAS CLI launcher
BASE_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
exec sh "${BASE_DIR}/common/tm-cli.sh" "$@"
EOF
    chmod 755 "${pkg_dir}/tm-cli"
    printf '%s\n' "$VERSION" > "${pkg_dir}/VERSION"
    chmod 644 "${pkg_dir}/VERSION"

    while IFS='	' read -r m_scope m_mode m_src m_pkg m_conf; do
        case "$m_scope" in
            ""|\#*) continue ;;
        esac
        [ "$m_scope" = "common" ] || continue
        rel="${m_pkg#/usr/share/teslamate-onekey/}"
        dst="${pkg_dir}/${rel}"
        mkdir -p "$(dirname "$dst")"
        cp "${REPO_ROOT}/${m_src}" "$dst"
        chmod "$m_mode" "$dst"
    done < "$MANIFEST"

    (cd "$tmp_stage" && tar -czf "$TAR_OUT" "$PKG_BASE")
    rm -rf "$tmp_stage"
    trap - EXIT
    printf '[OK] 已生成 CLI 发布包: %s\n' "$TAR_OUT"
fi

# 组包后立即执行内容与权限断言
verify_tarball "$TAR_OUT"

# 生成 SHA256SUMS.txt（复用 scripts/sha256sums.sh 位置子命令接口）
if [ -f "$SHA_SCRIPT" ]; then
    sh "$SHA_SCRIPT" generate "$OUT_DIR" "${OUT_DIR}/SHA256SUMS.txt"
fi

exit 0
