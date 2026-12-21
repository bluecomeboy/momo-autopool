#!/bin/sh
# 部署后验证：接口注册、cron、状态源、页面与面板胶囊。只读。
#   sh verify.sh [env.conf 路径] [--bootstrap]
# bootstrap：全新路由首次部署，rpcd/面板/首次采样可能尚未就绪，相关项降 WARN。
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"   # 统一默认参数；env.conf 随后覆盖
CONF=${1:-"$ROOT/config/env.conf"}
BOOTSTRAP=0
for _a in "$@"; do [ "$_a" = "--bootstrap" ] && BOOTSTRAP=1; done
[ -f "$CONF" ] && . "$CONF"
# DEPLOY_BOOTSTRAP 为统一命名，MOMO_BOOTSTRAP 为旧别名；source 后再判定。
[ "${DEPLOY_BOOTSTRAP:-0}" = 1 ] && BOOTSTRAP=1
[ "${MOMO_BOOTSTRAP:-0}" = 1 ] && BOOTSTRAP=1
BASE=${BASE:-/etc/momo/auto}
UI=${UI:-/etc/momo/ui}
STATUS_JSON=${STATUS_JSON:-$UI/status.json}
RPCD_UC=${RPCD_UC:-/usr/share/rpcd/ucode/momo.rebuild}
RPCD_ACL=${RPCD_ACL:-/usr/share/rpcd/acl.d/momo-status.json}
LUCI_MENU=${LUCI_MENU:-/usr/share/luci/menu.d/luci-app-momo-status.json}
LUCI_VIEW=${LUCI_VIEW:-/www/luci-static/resources/view/momo/status.js}
STATUS_URL=${STATUS_URL:-/cgi-bin/luci/admin/services/momo/status}
STATUS_PATH=$(luci_menu_key "$STATUS_URL")
PY=${PY:-python3}
CRONTAB=${CRONTAB:-/etc/crontabs/root}

PASS=0; FAIL=0; WARN=0
ok(){ printf '  [PASS] %-28s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
bad(){ printf '  [FAIL] %-28s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }
wn(){ printf '  [WARN] %-28s %s\n' "$1" "$2"; WARN=$((WARN+1)); }
# 可选/时序敏感项：bootstrap 下降 WARN，常规模式仍 FAIL
soft(){ if [ "$BOOTSTRAP" = 1 ]; then wn "$1" "$2 (bootstrap: deferred)"; else bad "$1" "$2"; fi; }

echo "=== momo-autopool verify $(date '+%F %T') ==="
# 核心文件：本项目安装产物，缺失即 FAIL
for f in "$BASE/gen.py" "$BASE/update_sub.sh" "$BASE/watch.sh" "$BASE/status.py" \
         "$BASE/adapt.sh" "$BASE/momoenv.py" "$BASE/env.conf" "$RPCD_UC" "$RPCD_ACL" \
         "$LUCI_MENU" "$LUCI_VIEW"; do
    [ -f "$f" ] && ok "file" "$f" || bad "file" "$f"
done
# yacd 面板文件：外部组件，bootstrap 下缺失降 WARN
for f in "$UI/index.html" "$UI/sw.js"; do
    [ -f "$f" ] && ok "file(yacd)" "$f" || soft "file(yacd)" "$f"
done
# token 必须已被渲染掉
bad_tokens=$(grep -rl '__BASE__\|__STATUS_JSON__\|__STATUS_PATH__' \
    "$RPCD_UC" "$RPCD_ACL" "$LUCI_MENU" "$LUCI_VIEW" 2>/dev/null || true)
[ -z "$bad_tokens" ] && ok "templates rendered" "no placeholders" || bad "templates rendered" "$bad_tokens"
# 临时路径门禁：渲染产物中的 STATUS_JSON 必须与当前配置一致。
# 根因：旧版离线测试未重定向 MOMO_LUCI_VIEW，把 mktemp 临时目录渲染进线上 status.js → NotFoundError。
# 这里不禁用 /tmp（离线测试合法使用临时目录），只断言"渲染值 == 配置值"：
#   线上被污染 → status.js 里的 /tmp/tmp.xxx ≠ /etc/momo/ui/status.json → FAIL；
#   离线测试（配置与产物同在临时目录）→ 一致 → PASS。
view_status=$(grep -o "fs.read('[^']*')" "$LUCI_VIEW" 2>/dev/null | head -1 | sed "s/^fs.read('//; s/')$//")
if [ -n "$view_status" ] && [ "$view_status" = "$STATUS_JSON" ]; then
    ok "rendered status path" "$STATUS_JSON"
else
    bad "rendered status path" "view=${view_status:-<missing>} / conf=$STATUS_JSON"
fi
acl_status=$("$PY" -c 'import json,sys;d=json.load(open(sys.argv[1]));print(next(iter(d["luci-app-momo"]["read"]["file"])))' \
    "$RPCD_ACL" 2>/dev/null || true)
if [ -n "$acl_status" ] && [ "$acl_status" = "$STATUS_JSON" ]; then
    ok "rendered acl path" "$STATUS_JSON"
else
    bad "rendered acl path" "acl=${acl_status:-<missing>} / conf=$STATUS_JSON"
fi
# ucode 语法
if command -v ucode >/dev/null 2>&1; then
    ucode -c "$RPCD_UC" >/dev/null 2>&1 && ok "ucode syntax" "ok" || bad "ucode syntax" "see ucode -c"
fi
# JSON 合法
"$PY" -c "import json,sys;[json.load(open(x)) for x in sys.argv[1:]]" "$RPCD_ACL" "$LUCI_MENU" \
    && ok "json valid" "acl+menu" || bad "json valid" "parse error"
# 菜单 key 必须是 LuCI 相对路径，否则菜单不显示（直接 URL 仍可打开）
"$PY" -c "import json,sys;d=json.load(open(sys.argv[1]));sys.exit(0 if sys.argv[2] in d else 1)" \
    "$LUCI_MENU" "$STATUS_PATH" \
    && ok "luci menu key" "$STATUS_PATH" || bad "luci menu key" "missing: $STATUS_PATH"
# rpcd 对象（bootstrap 下 rpcd 可能刚重启、尚未注册完）
ubus list momo.rebuild >/dev/null 2>&1 && ok "ubus object" "momo.rebuild" || soft "ubus object" "not registered"
# cron
grep -q -F "$BASE/status.py" "$CRONTAB" 2>/dev/null && ok "cron status" "registered" || soft "cron status" "missing"
grep -q -F "$GUARD" "$CRONTAB" 2>/dev/null && ok "cron guard" "registered" || bad "cron guard" "missing (self-heal stopped)"
# 状态源（bootstrap 下首次采样可能尚未写入）
if [ -f "$STATUS_JSON" ] && "$PY" -c "import json;json.load(open('$STATUS_JSON'))" 2>/dev/null; then ok "status.json" "valid"
else soft "status.json" "missing/invalid"; fi
# 面板胶囊（bootstrap 下可能未装 yacd）
grep -q 'momo-rebuild-chip' "$UI/index.html" 2>/dev/null && ok "yacd chip" "injected" || soft "yacd chip" "missing"
# guard 心跳补丁（bootstrap 下 guard.sh 可能未就绪）
grep -q 'momo_guard_heartbeat' "${GUARD:-/etc/momo/scripts/guard.sh}" 2>/dev/null && ok "guard heartbeat" "patched" || soft "guard heartbeat" "missing"
# LuCI 兼容自愈脚本：必须存在且用 EOF 追加补丁（否则压缩视图会陷入每 2 分钟回滚循环）
LUCICOMPAT=$(dirname "${GUARD:-/etc/momo/scripts/guard.sh}")/luci-compat.sh
if [ -f "$LUCICOMPAT" ]; then
    if grep -q 'compat appended at EOF' "$LUCICOMPAT" 2>/dev/null; then
        ok "luci compat self-heal" "EOF-append variant"
    else
        bad "luci compat self-heal" "old line-anchored variant (loop risk)"
    fi
else
    soft "luci compat self-heal" "missing"
fi
# 页面可达（若在本机验证）
curl -s -o /dev/null -m 3 -w '' "http://127.0.0.1$STATUS_URL" 2>/dev/null
printf '  [INFO] status page: http://<router>%s\n' "$STATUS_URL"

echo "--- summary: PASS=$PASS WARN=$WARN FAIL=$FAIL ---"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
