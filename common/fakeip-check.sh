#!/bin/sh
# TeslaMate 容器内 Fake-IP 与 HTTPS 连通性自检脚本
# 仅做只读探测并输出代理白名单指引，绝不修改任何代理配置。

set -eu

CONFIG_FILE="${ONEKEY_CONFIG:-/etc/teslamate-onekey/onekey.env}"
TESLAMATE_CONTAINER="${TESLAMATE_CONTAINER:-}"
JSON_OUTPUT=0
DOMAINS="auth.tesla.cn auth.tesla.com owner-api.teslamotors.com"

json_escape() {
    printf '%s' "$1" | tr '\000-\010\013\014\016-\037\177' ' ' | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g' | tr '\n' ' '
}

load_safe_env() {
    file="$1"
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
        esac
        key="${line%%=*}"
        val="${line#*=}"
        val="${val#\"}"
        val="${val%\"}"
        val="${val#\'}"
        val="${val%\'}"
        case "$key" in
            TESLAMATE_CONTAINER) [ -n "$val" ] && TESLAMATE_CONTAINER="$val" ;;
        esac
    done < "$file"
}

usage() {
    cat <<'EOF'
用法: fakeip-check.sh [选项]

说明:
  在 TeslaMate 容器内部解析 auth.tesla.cn、auth.tesla.com、owner-api.teslamotors.com，
  检测是否落入 Fake-IP 网段（198.18.0.0/15 或 28.0.0.0/8）并执行 HTTPS 连通性探测。
  本脚本只输出排查结论与代理白名单指引，绝不改动任何代理软件配置。

选项:
  --container <容器名>   指定 TeslaMate 容器名
  --config <路径>        指定配置文件路径
  --json                 以 JSON 格式输出
  -h, --help             显示帮助
EOF
}

detect_tm_container() {
    if [ -n "$TESLAMATE_CONTAINER" ]; then
        printf '%s' "$TESLAMATE_CONTAINER"
        return 0
    fi
    for cand in teslamate teslamate-teslamate-1 teslamate_teslamate_1; do
        docker inspect "$cand" >/dev/null 2>&1 && { printf '%s' "$cand"; return 0; }
    done
    docker ps --format '{{.Names}}\t{{.Image}}' 2>/dev/null | awk -F '\t' '$2 ~ /teslamate\/teslamate/ {print $1; exit}'
}

is_fakeip_ipv4() {
    ip="$1"
    case "$ip" in
        198.18.*|198.19.*|28.*)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# 在容器内部解析域名（依次尝试 getent、nslookup、Elixir/Erlang :inet）
resolve_in_container() {
    container="$1"
    host="$2"
    docker exec "$container" sh -c '
        h="$1"
        if command -v getent >/dev/null 2>&1; then
            getent ahostsv4 "$h" 2>/dev/null | awk "{print \$1}" | sort -u | tr "\n" "," | sed "s/,$//"
        elif command -v nslookup >/dev/null 2>&1; then
            nslookup "$h" 2>/dev/null | awk "/^Address/ && \$0 !~ /#53/ {print \$NF}" | grep -E "^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$" | sort -u | tr "\n" "," | sed "s/,$//"
        elif command -v erl >/dev/null 2>&1; then
            erl -noshell -eval "case inet:getaddrs(\"$h\", inet) of {ok, Addrs} -> io:format(\"~s\", [string:join([inet:ntoa(A) || A <- Addrs], \",\")]); _ -> ok end, halt()." 2>/dev/null
        else
            printf ""
        fi
    ' -- "$host" 2>/dev/null || true
}

# 在容器内部做 HTTPS 连通性探测（仅检查 TLS/HTTP 可达，不传凭据）
probe_https_in_container() {
    container="$1"
    host="$2"
    docker exec "$container" sh -c '
        h="$1"
        if command -v curl >/dev/null 2>&1; then
            code="$(curl -sS -o /dev/null -w "%{http_code}" --connect-timeout 6 --max-time 10 "https://${h}/" 2>/dev/null || echo "000")"
            if [ "$code" != "000" ] && [ -n "$code" ]; then
                printf "ok:%s" "$code"
            else
                printf "fail:timeout_or_tls"
            fi
        elif command -v wget >/dev/null 2>&1; then
            if wget -q --spider -T 8 "https://${h}/" 2>/dev/null; then
                printf "ok:reachable"
            else
                # wget 对 403/404 也返回非零，进一步检查是否建立连接
                out="$(wget --server-response --spider -T 8 "https://${h}/" 2>&1 || true)"
                if printf "%s" "$out" | grep -q "HTTP/"; then
                    printf "ok:http_response"
                else
                    printf "fail:timeout_or_tls"
                fi
            fi
        elif command -v erl >/dev/null 2>&1; then
            erl -noshell -eval "
                inets:start(), ssl:start(),
                case httpc:request(head, {\"https://$h/\", []}, [{timeout, 8000}, {connect_timeout, 6000}], []) of
                    {ok, {{_, Code, _}, _, _}} -> io:format(\"ok:~p\", [Code]);
                    {error, Reason} -> io:format(\"fail:~p\", [Reason])
                end,
                halt()." 2>/dev/null || printf "unknown:erl_error"
        else
            printf "unknown:no_probe_tool"
        fi
    ' -- "$host" 2>/dev/null || printf 'unknown:exec_failed'
}

load_safe_env "$CONFIG_FILE"

while [ $# -gt 0 ]; do
    case "$1" in
        --container)
            [ $# -ge 2 ] || { printf '[ERROR] 缺少 --container 参数\n' >&2; exit 2; }
            TESLAMATE_CONTAINER="$2"
            shift 2
            ;;
        --config)
            [ $# -ge 2 ] || { printf '[ERROR] 缺少 --config 参数\n' >&2; exit 2; }
            CONFIG_FILE="$2"
            load_safe_env "$CONFIG_FILE"
            shift 2
            ;;
        --json)
            JSON_OUTPUT=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            printf '[ERROR] 不支持的参数: %s\n' "$1" >&2
            exit 2
            ;;
    esac
done

checked_at="$(date '+%Y-%m-%d %H:%M:%S')"

if ! command -v docker >/dev/null 2>&1; then
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"error":"未找到 docker 命令","checked_at":"%s"}\n' "$checked_at"
    else
        printf '[ERROR] 未找到 docker 命令\n' >&2
    fi
    exit 1
fi

TESLAMATE_CONTAINER="$(detect_tm_container || true)"
if [ -z "$TESLAMATE_CONTAINER" ]; then
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"error":"未检测到运行中的 TeslaMate 容器","checked_at":"%s"}\n' "$checked_at"
    else
        printf '[ERROR] 未检测到运行中的 TeslaMate 容器，请用 --container 指定\n' >&2
    fi
    exit 1
fi

running="$(docker inspect -f '{{.State.Running}}' "$TESLAMATE_CONTAINER" 2>/dev/null || echo false)"
if [ "$running" != "true" ]; then
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        printf '{"ok":false,"error":"TeslaMate 容器 %s 未运行","checked_at":"%s"}\n' "$(json_escape "$TESLAMATE_CONTAINER")" "$checked_at"
    else
        printf '[ERROR] TeslaMate 容器 %s 未运行\n' "$TESLAMATE_CONTAINER" >&2
    fi
    exit 1
fi

any_hijacked=0
any_https_fail=0
json_items=""
text_report=""

for domain in $DOMAINS; do
    ips="$(resolve_in_container "$TESLAMATE_CONTAINER" "$domain")"
    [ -n "$ips" ] || ips="未知"

    hijacked="false"
    if [ "$ips" != "未知" ]; then
        old_ifs="$IFS"
        IFS=','
        for ip in $ips; do
            if is_fakeip_ipv4 "$ip"; then
                hijacked="true"
                any_hijacked=1
            fi
        done
        IFS="$old_ifs"
    else
        hijacked="unknown"
    fi

    https_res="$(probe_https_in_container "$TESLAMATE_CONTAINER" "$domain")"
    [ -n "$https_res" ] || https_res="unknown:empty"
    case "$https_res" in
        fail:*) any_https_fail=1 ;;
    esac

    item_json="$(printf '{"domain":"%s","ips":"%s","fakeip_hijacked":"%s","https_probe":"%s"}' \
        "$(json_escape "$domain")" \
        "$(json_escape "$ips")" \
        "$hijacked" \
        "$(json_escape "$https_res")")"
    if [ -z "$json_items" ]; then
        json_items="$item_json"
    else
        json_items="${json_items},${item_json}"
    fi

    status_label="正常"
    if [ "$hijacked" = "true" ]; then
        status_label="命中 Fake-IP 劫持"
    elif [ "$hijacked" = "unknown" ]; then
        status_label="解析未知"
    elif [ "${https_res#fail:}" != "$https_res" ]; then
        status_label="DNS 正常但 HTTPS 探测失败"
    fi

    text_report="${text_report}$(printf '  %-28s | IP: %-22s | HTTPS: %-18s | 结论: %s\n' "$domain" "$ips" "$https_res" "$status_label")\n"
done

guide_nikki="Nikki / OpenClash：在配置 -> DNS -> Fake-IP 过滤（dns.fake-ip-filter）中添加 +.tesla.cn、+.tesla.com、+.teslamotors.com，保存并重载核心（本脚本不会自动修改代理配置）。"
guide_passwall="PassWall：在规则管理 -> 直连列表（或 FakeDNS 过滤列表）中添加 tesla.cn、tesla.com、teslamotors.com，确保容器 DNS 解析返回真实 IP 而非 198.18.x.x / 28.x.x.x。"
nikki_yaml='# Nikki / Mihomo / OpenClash (dns.fake-ip-filter)\n- \"+.tesla.cn\"\n- \"+.tesla.com\"\n- \"+.teslamotors.com\"\n- \"auth.tesla.cn\"\n- \"auth.tesla.com\"\n- \"owner-api.teslamotors.com\"'
nikki_plain='+.tesla.cn\n+.tesla.com\n+.teslamotors.com\nauth.tesla.cn\nauth.tesla.com\nowner-api.teslamotors.com'

summary="容器内域名解析与 HTTPS 探测均正常，未检测到 Fake-IP 劫持。"
if [ "$any_hijacked" -eq 1 ]; then
    summary="检测到 Tesla 域名落入 Fake-IP 网段（198.18.0.0/15 或 28.0.0.0/8）！容器流量不走 TUN 时会导致登录/刷新超时，请按下方指引为代理添加白名单。"
elif [ "$any_https_fail" -eq 1 ]; then
    summary="未命中 Fake-IP，但部分域名 HTTPS 探测失败，请检查宿主机出口网络、防火墙或代理规则。"
fi

if [ "$JSON_OUTPUT" -eq 1 ]; then
    printf '{"ok":true,"checked_at":"%s","container":"%s","hijacked":%s,"summary":"%s","results":[%s],"guides":{"nikki_openclash":"%s","passwall":"%s"},"whitelist_snippets":{"nikki_yaml":"%s","nikki_plain":"%s","note":"仅提供白名单文本供一键复制，本工具不会擅自修改任何代理软件配置"}}\n' \
        "$checked_at" \
        "$(json_escape "$TESLAMATE_CONTAINER")" \
        "$([ "$any_hijacked" -eq 1 ] && echo true || echo false)" \
        "$(json_escape "$summary")" \
        "$json_items" \
        "$(json_escape "$guide_nikki")" \
        "$(json_escape "$guide_passwall")" \
        "$nikki_yaml" \
        "$nikki_plain"
else
    printf '=== TeslaMate 容器内 Fake-IP 与 HTTPS 自检 (%s) ===\n' "$checked_at"
    printf '目标容器: %s\n' "$TESLAMATE_CONTAINER"
    printf '%b' "$text_report"
    printf '\n[诊断结论] %s\n' "$summary"
    if [ "$any_hijacked" -eq 1 ] || [ "$any_https_fail" -eq 1 ]; then
        printf '\n[代理白名单指引（只提供建议，不改动任何代理配置）]\n'
        printf '1) %s\n' "$guide_nikki"
        printf '2) %s\n' "$guide_passwall"
        printf '详细步骤见仓库文档: docs/国内网络与代理避坑.md\n'
    fi
fi
