#!/bin/sh
# locales 键集合一致性、前端引用完整性与回退链校验脚本
# 唯一真源：common/locales/zh.json 与 common/locales/en.json（不做 po->lmo）
#
# 键命名规范（供 备份模块/安全模块/告警引擎 后续子批统一遵循）：
# - 顶层命名空间严格为 ui 与 dashboards（dashboards 供 apply-zh.sh 使用）
# - ui 命名空间内统一采用三段点分：domain.section.key（正则 ^[a-z0-9_]+\.[a-z0-9_]+\.[a-z0-9_]+$）
# - 后续新增文案按域归口：
#     ui.*      通用界面、语言切换、任务轮询、日志/诊断/设置/指引等公共文案
#     backup.*  备份、定时、保留策略、星标锁定、验真、升级前快照（备份模块 专属域）
#     health.*  容器状态、令牌、Fake-IP、600 权限巡检、Docker 清理、排障摘要（安全模块 专属域）
#     alert.*   告警红点、webhook 配置、冷却与恢复通知（告警引擎 专属域）
#   （存量既有模块前缀如 overview.*/tabs.*/containers.* 等保留兼容，不破坏既有键）
#
# 校验项：
# 1. zh.json 与 en.json 为合法 JSON，顶层命名空间严格为 ui 与 dashboards
# 2. ui 键名符合三段点分规范，且中英文值均为非空字符串
# 3. zh.json 与 en.json 在 ui、dashboards 两个命名空间下键集合完全一致
# 4. 扫描 overview-v012.js 中全部 t('...')/t("...") 调用，缺键直接报错（exit 1）
# 5. 回退链逻辑自测：current_lang -> zh -> 安全占位文案（绝不暴露原始键名）

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ZH_FILE="${SCRIPT_DIR}/zh.json"
EN_FILE="${SCRIPT_DIR}/en.json"

OVERVIEW_JS="${1:-}"
if [ -z "$OVERVIEW_JS" ]; then
    if [ -f "${SCRIPT_DIR}/../../istoreos/luci-app-teslamate/htdocs/luci-static/resources/view/teslamate/overview-v012.js" ]; then
        # 源码树布局
        OVERVIEW_JS="${SCRIPT_DIR}/../../istoreos/luci-app-teslamate/htdocs/luci-static/resources/view/teslamate/overview-v012.js"
    else
        # 装机布局：view 文件已改名为 overview-<构建号>.js（缓存失效），
        # 相对 common/locales 上溯到根再进 www；写死 overview-v012.js 会找不到、
        # 静默跳过前端引用扫描还报 OK。NAS CLI 包没有 view 文件，找不到时明说跳过。
        for cand in "${SCRIPT_DIR}/../../../../../www/luci-static/resources/view/teslamate"/overview*.js \
                    /www/luci-static/resources/view/teslamate/overview*.js; do
            if [ -f "$cand" ]; then
                OVERVIEW_JS="$cand"
                break
            fi
        done
    fi
fi
if [ -z "$OVERVIEW_JS" ] || [ ! -f "$OVERVIEW_JS" ]; then
    printf '[WARN] 未找到 overview*.js，前端 t() 引用扫描跳过（NAS CLI 包无 LuCI 页面时属正常）\n' >&2
    OVERVIEW_JS=""
fi

PY=""
for cand in python3 python; do
    if command -v "$cand" >/dev/null 2>&1 && "$cand" --version >/dev/null 2>&1; then
        PY="$cand"
        break
    fi
done
if [ -z "$PY" ]; then
    printf '[ERROR] 未找到可用的 python3 / python，无法执行 locales 校验\n' >&2
    exit 1
fi

"$PY" - "$ZH_FILE" "$EN_FILE" "$OVERVIEW_JS" <<'PYEOF'
import json
import os
import re
import sys

zh_path, en_path, overview_path = sys.argv[1], sys.argv[2], sys.argv[3]

with open(zh_path, "r", encoding="utf-8") as f:
    zh = json.load(f)
with open(en_path, "r", encoding="utf-8") as f:
    en = json.load(f)

expected_ns = {"ui", "dashboards"}
for name, doc in [("zh.json", zh), ("en.json", en)]:
    if not isinstance(doc, dict) or set(doc.keys()) != expected_ns:
        print(f"[FAIL] {name} 顶层命名空间必须严格为 {sorted(expected_ns)}，当前为 {sorted(doc.keys()) if isinstance(doc, dict) else type(doc)}", file=sys.stderr)
        sys.exit(1)
    for ns in expected_ns:
        if not isinstance(doc[ns], dict):
            print(f"[FAIL] {name}.{ns} 必须为 JSON 对象", file=sys.stderr)
            sys.exit(1)

ui_key_re = re.compile(r"^[a-z0-9_]+\.[a-z0-9_]+\.[a-z0-9_]+$")
bad_ui_keys = [k for k in zh["ui"].keys() if not ui_key_re.match(k)]
if bad_ui_keys:
    print(f"[FAIL] ui 命名空间存在不符合 domain.section.key 规范的键: {bad_ui_keys[:10]}", file=sys.stderr)
    sys.exit(1)

errors = 0
for ns in ("ui", "dashboards"):
    zh_keys = set(zh[ns].keys())
    en_keys = set(en[ns].keys())
    only_zh = sorted(zh_keys - en_keys)
    only_en = sorted(en_keys - zh_keys)
    if only_zh:
        print(f"[FAIL] {ns} 中仅 zh.json 存在的键 ({len(only_zh)}): {only_zh[:10]}", file=sys.stderr)
        errors += 1
    if only_en:
        print(f"[FAIL] {ns} 中仅 en.json 存在的键 ({len(only_en)}): {only_en[:10]}", file=sys.stderr)
        errors += 1
    for name, doc in [("zh.json", zh), ("en.json", en)]:
        empty_vals = [k for k, v in doc[ns].items() if not isinstance(v, str) or not v.strip()]
        if empty_vals:
            print(f"[FAIL] {name}.{ns} 存在空值或非字符串 ({len(empty_vals)}): {empty_vals[:10]}", file=sys.stderr)
            errors += 1

ref_count = 0
if overview_path and os.path.isfile(overview_path):
    with open(overview_path, "r", encoding="utf-8") as f:
        js_text = f.read()
    refs = sorted(set(re.findall(r"""(?<![A-Za-z0-9_$.])t\(\s*['"]([a-z0-9_]+\.[a-z0-9_]+\.[a-z0-9_]+)['"]""", js_text)))
    ref_count = len(refs)
    missing_zh = [k for k in refs if k not in zh["ui"]]
    missing_en = [k for k in refs if k not in en["ui"]]
    if missing_zh:
        print(f"[FAIL] overview-v012.js 引用但 zh.json 缺失的键 ({len(missing_zh)}): {missing_zh[:10]}", file=sys.stderr)
        errors += 1
    if missing_en:
        print(f"[FAIL] overview-v012.js 引用但 en.json 缺失的键 ({len(missing_en)}): {missing_en[:10]}", file=sys.stderr)
        errors += 1

if errors:
    sys.exit(1)

# 回退链自测：current_lang -> zh -> 安全占位文案（绝不暴露原始键名）
def translate(cur_doc, zh_doc, ns, key, lang="en"):
    val = cur_doc.get(ns, {}).get(key)
    if isinstance(val, str) and val.strip():
        return val
    zh_val = zh_doc.get(ns, {}).get(key)
    if isinstance(zh_val, str) and zh_val.strip():
        return zh_val
    return "Unavailable text" if lang == "en" else "文案暂缺"

sample_ui_key = next(iter(zh["ui"].keys()))
assert translate(en, zh, "ui", sample_ui_key, "en") == en["ui"][sample_ui_key]
assert translate({"ui": {sample_ui_key: ""}}, zh, "ui", sample_ui_key, "en") == zh["ui"][sample_ui_key]
missing_res = translate({"ui": {}}, {"ui": {}}, "ui", "missing.test.key", "en")
assert missing_res != "missing.test.key" and missing_res == "Unavailable text"
missing_res_zh = translate({"ui": {}}, {"ui": {}}, "ui", "missing.test.key", "zh")
assert missing_res_zh != "missing.test.key" and missing_res_zh == "文案暂缺"

print(f"[OK] locales 校验通过: ui={len(zh['ui'])} 键, dashboards={len(zh['dashboards'])} 键, overview-v012.js 引用={ref_count} 键, 回退链(current->zh->安全占位不露键名)自测通过")
PYEOF
