#!/bin/sh
# =============================================================================
# 配置检查：在「依赖探测」之前校验 config/env.conf 本身。只读、可离线运行。
#   sh bin/check_config.sh [env.conf 路径]
# 检查项：语法可加载、必填项非空、占位符残留、数值/端口范围、URL 合法性、
#         别名一致性、派生路径归属、策略 JSON 合法性。
# 输出 PASS/WARN/FAIL，存在 FAIL 时退出码 1（部署编排据此中止）。
# =============================================================================
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"
CONF=${1:-${MOMO_ENV_CONF:-$ROOT/config/env.conf}}
if [ ! -f "$CONF" ]; then
    echo "!! env.conf 不存在：$CONF"
    echo "   先从模板生成： cp config/env.conf.example config/env.conf"
    exit 2
fi

PASS=0; WARN=0; FAIL=0
ok(){  printf '  [PASS] %-32s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
wn(){  printf '  [WARN] %-32s %s\n' "$1" "$2"; WARN=$((WARN+1)); }
bad(){ printf '  [FAIL] %-32s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }
is_uint(){ case "$1" in ''|*[!0-9]*) return 1;; esac; return 0; }
is_port(){ is_uint "$1" && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }
need(){  # 必填变量非空
    eval "_v=\${$1:-}"
    [ -n "$_v" ] && ok "required:$1" "$_v" || bad "required:$1" "empty"
}
no_token(){  # 值里不得残留 __XXX__ 模板占位符
    eval "_v=\${$1:-}"
    case "$_v" in
        *__*__*) bad "no-token:$1" "$_v" ;;
        *) ok "no-token:$1" "clean" ;;
    esac
}

echo "=== momo-autopool config check ($CONF) ==="

# 1) shell 语法必须可加载
if sh -n "$CONF" 2>/dev/null; then ok "shell syntax" "ok"; else bad "shell syntax" "see sh -n"; fi
# shellcheck disable=SC1090
. "$CONF" || { echo "!! source env.conf 失败"; exit 2; }
ok "conf loadable" "$CONF"

echo "--- required fields ---"
for v in BASE SUBDIR PROFILE UI SCRIPTS GUARD INIT CRONTAB PY API_HOST API_PORT MIXED_PORT STATUS_URL; do
    need "$v"
done

echo "--- template tokens ---"
for v in BASE SUBDIR PROFILE UI GUARD INIT CRONTAB STATUS_JSON POLICY RPCD_UC RPCD_ACL LUCI_MENU LUCI_VIEW STATUS_URL; do
    no_token "$v"
done

echo "--- numeric / ports ---"
for v in API_PORT MIXED_PORT DNS_PORT REDIRECT_PORT; do
    eval "_val=\${$v:-}"
    is_port "$_val" && ok "port:$v" "$_val" || bad "port:$v" "'$_val'"
done
# 四个服务端口必须互不相同：重复会导致 check_ports 放行但服务争抢同一端口而启动失败
_dup=""
_seen=""
dup_found=0
for v in API_PORT MIXED_PORT DNS_PORT REDIRECT_PORT; do
    eval "_val=\${$v:-}"
    is_port "$_val" || continue
    case " $_seen " in
        *" $_val "*) bad "port:unique ($v)" "$_val duplicated"; dup_found=1 ;;
        *) _seen="$_seen $_val" ;;
    esac
done
[ "$dup_found" -eq 0 ] && ok "port:unique" "4 distinct ports"
for v in MEM_MIN_KB MIN_POOL RETRIES RETRY_SLEEP REVIVE_EVERY YT_MIN_SPEED YT_MIN_KEEP HIST_MAX STATUS_CRON_MIN; do
    eval "_val=\${$v:-}"
    is_uint "$_val" && [ "$_val" -gt 0 ] && ok "uint:$v" "$_val" || bad "uint:$v" "'$_val'"
done
if [ -z "${GUARD_CRON_MIN:-}" ]; then
    ok "uint:GUARD_CRON_MIN" "empty (沿用插件原 cron)"
elif is_uint "$GUARD_CRON_MIN" && [ "$GUARD_CRON_MIN" -ge 1 ] && [ "$GUARD_CRON_MIN" -le 59 ]; then
    ok "uint:GUARD_CRON_MIN" "$GUARD_CRON_MIN"
else
    bad "uint:GUARD_CRON_MIN" "'$GUARD_CRON_MIN' (需空或 1-59)"
fi

echo "--- deploy flags (0/1) ---"
for v in DEPLOY_INSTALL_DEPS DEPLOY_BOOTSTRAP DEPLOY_SKIP_VERIFY DEPLOY_REBUILD \
         DEPLOY_ROLLBACK_ON_FAIL DEPLOY_FORCE DEPLOY_PORT_CHECK DEPLOY_HARDEN \
         HARDEN_DOT_HIJACK HARDEN_SAFE_RESTART; do
    eval "_val=\${$v:-}"
    case "$_val" in 0|1) ok "flag:$v" "$_val";; *) bad "flag:$v" "'$_val' (需 0 或 1)";; esac
done
eval "_nf=\${HARDEN_NOFILE:-}"
is_uint "$_nf" && [ "$_nf" -ge 1024 ] && ok "uint:HARDEN_NOFILE" "$_nf" \
    || bad "uint:HARDEN_NOFILE" "'$_nf' (需 >=1024)"
need HARDEN_HIJACK_UT

echo "--- URLs ---"
case "${URLTEST_URL:-}" in http://*|https://*) ok "URLTEST_URL" "$URLTEST_URL";; *) bad "URLTEST_URL" "'${URLTEST_URL:-}'";; esac
case "${YT_STREAM_URL:-}" in http://*|https://*) ok "YT_STREAM_URL" "$YT_STREAM_URL";; *) bad "YT_STREAM_URL" "'${YT_STREAM_URL:-}'";; esac
case "${PROBE_URLS:-}" in *http%3A*|http://*|https://*) ok "PROBE_URLS" "encoded/plain ok";; *) wn "PROBE_URLS" "unexpected format";; esac

echo "--- alias consistency ---"
for pair in "BASE:MOMO_BASE" "SUBDIR:MOMO_SUBDIR" "UI:MOMO_UI" "GUARD:MOMO_GUARD" \
            "API_PORT:MOMO_API_PORT" "STATUS_JSON:MOMO_STATUS_JSON" "PY:MOMO_PYTHON"; do
    short=${pair%%:*}; long=${pair#*:}
    eval "_s=\${$short:-}"; eval "_l=\${$long:-}"
    if [ -n "$_l" ] && [ "$_s" = "$_l" ]; then ok "alias:$short" "=$long";
    elif [ -z "$_l" ]; then wn "alias:$short" "$long 未定义（仅用短名）";
    else bad "alias:$short" "'$_s' != $long '$_l'"; fi
done

echo "--- derived path ownership (warn only) ---"
case "$STATUS_JSON" in "$UI"/*) ok "STATUS_JSON in UI" "$STATUS_JSON";; *) wn "STATUS_JSON in UI" "$STATUS_JSON";; esac
case "$POLICY" in "$BASE"/*) ok "POLICY in BASE" "$POLICY";; *) wn "POLICY in BASE" "$POLICY";; esac
case "$GUARD" in "$SCRIPTS"/*) ok "GUARD in SCRIPTS" "$GUARD";; *) wn "GUARD in SCRIPTS" "$GUARD";; esac

echo "--- policy json ---"
POL_EX="$ROOT/config/pool_policy.json.example"
if [ -f "$POL_EX" ] && command -v "$PY" >/dev/null 2>&1; then
    "$PY" -c "import json,sys;json.load(open(sys.argv[1],encoding='utf-8'))" "$POL_EX" \
        && ok "policy json" "valid" || bad "policy json" "parse error"
else
    wn "policy json" "skipped (python or file missing)"
fi

echo "--- summary: PASS=$PASS WARN=$WARN FAIL=$FAIL ---"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
