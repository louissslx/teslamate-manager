#!/bin/sh
# 免签名 SHA256SUMS.txt 生成与校验脚本（供 CI 构建 CI 与本地自检复用）
# 用法:
#   sh scripts/sha256sums.sh generate <dir> <out_file>
#   sh scripts/sha256sums.sh verify <sums_file> <dir>
# 规则:
#   - 仅收集 <dir> 顶层的 *.ipk / *.apk / *.tar.gz 文件（排序稳定，输出格式 "<sha256>  <basename>"）
#   - 校验时严格拒绝：空清单、格式非法、路径穿越(..)、绝对路径、文件缺失、哈希不符、重复条目

set -eu

die() {
    printf '[FAIL] %s\n' "$1" >&2
    exit 1
}

usage() {
    sed -n '2,8p' "$0"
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

cmd="${1:-}"
case "$cmd" in
    -h|--help|"")
        usage
        [ -n "$cmd" ] && exit 0 || exit 1
        ;;
    generate)
        [ $# -eq 3 ] || die "用法: $0 generate <dir> <out_file>"
        target_dir="$2"
        out_file="$3"
        [ -d "$target_dir" ] || die "目录不存在: $target_dir"

        tmp_list="$(mktemp)"
        tmp_out="$(mktemp)"
        trap 'rm -f "$tmp_list" "$tmp_out"' EXIT

        (
            cd "$target_dir"
            for f in *.ipk *.apk *.tar.gz; do
                [ -f "$f" ] || continue
                printf '%s\n' "$f"
            done | sort
        ) > "$tmp_list"

        if [ ! -s "$tmp_list" ]; then
            die "目录中未找到任何 .ipk / .apk / .tar.gz 文件: $target_dir"
        fi

        while IFS= read -r fname; do
            [ -n "$fname" ] || continue
            case "$fname" in
                *..*|*/*|*\\*) die "非法文件名（疑似路径穿越）: $fname" ;;
            esac
            full="${target_dir}/${fname}"
            [ -s "$full" ] || die "包文件为空: $fname"
            digest="$(sha256_of "$full")"
            printf '%s  %s\n' "$digest" "$fname" >> "$tmp_out"
        done < "$tmp_list"

        out_dir="$(dirname -- "$out_file")"
        [ -d "$out_dir" ] || mkdir -p "$out_dir"
        cp "$tmp_out" "$out_file"
        chmod 644 "$out_file" 2>/dev/null || true
        count="$(wc -l < "$out_file" | tr -d '[:space:]')"
        printf '[OK] SHA256SUMS 生成完成（%s 项）: %s\n' "$count" "$out_file"
        ;;
    verify)
        [ $# -eq 3 ] || die "用法: $0 verify <sums_file> <dir>"
        sums_file="$2"
        target_dir="$3"
        [ -f "$sums_file" ] || die "校验文件不存在: $sums_file"
        [ -d "$target_dir" ] || die "目录不存在: $target_dir"

        seen_file="$(mktemp)"
        trap 'rm -f "$seen_file"' EXIT

        count=0
        fail=0
        while IFS= read -r line || [ -n "$line" ]; do
            # 跳过纯空行
            case "$line" in
                "") continue ;;
            esac
            # 严格校验格式：64 位小写十六进制 + 两个空格 + 文件名
            if ! printf '%s\n' "$line" | grep -Eq '^[0-9a-f]{64}  [^/\\]+$'; then
                printf '[FAIL] SHA256SUMS 行格式非法: %s\n' "$line" >&2
                fail=1
                continue
            fi
            expected="$(printf '%s\n' "$line" | cut -c1-64)"
            fname="$(printf '%s\n' "$line" | cut -c67-)"
            case "$fname" in
                *..*|/*|*\\*)
                    printf '[FAIL] SHA256SUMS 含非法路径: %s\n' "$fname" >&2
                    fail=1
                    continue
                    ;;
            esac
            if grep -Fqx -- "$fname" "$seen_file"; then
                printf '[FAIL] SHA256SUMS 存在重复条目: %s\n' "$fname" >&2
                fail=1
                continue
            fi
            printf '%s\n' "$fname" >> "$seen_file"

            full="${target_dir}/${fname}"
            if [ ! -f "$full" ]; then
                printf '[FAIL] 缺失待校验文件: %s\n' "$fname" >&2
                fail=1
                continue
            fi
            if [ ! -s "$full" ]; then
                printf '[FAIL] 待校验文件为空: %s\n' "$fname" >&2
                fail=1
                continue
            fi
            actual="$(sha256_of "$full")"
            if [ "$actual" != "$expected" ]; then
                printf '[FAIL] 校验和不匹配: %s (期望=%s 实际=%s)\n' "$fname" "$expected" "$actual" >&2
                fail=1
                continue
            fi
            count=$((count + 1))
        done < "$sums_file"

        if [ "$fail" -ne 0 ]; then
            die "SHA256SUMS 校验未通过"
        fi
        if [ "$count" -eq 0 ]; then
            die "SHA256SUMS 为空，无有效条目"
        fi
        printf '[OK] SHA256SUMS 校验通过（%s 项）\n' "$count"
        ;;
    *)
        die "不支持的子命令: $cmd（仅支持 generate / verify）"
        ;;
esac
