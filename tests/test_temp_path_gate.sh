#!/bin/sh
# =============================================================================
# 发布门禁：临时路径残留检测
#
# 背景：路由上跑旧版离线测试时，env.conf 的 MOMO_LUCI_VIEW 等路径未被重定向，
#       install.sh 把 mktemp 临时目录渲染进线上 status.js → 状态页 NotFoundError。
# 本门禁从源头拦截同类回归：
#   1) 将被渲染的源文件/模板/配置不得含 mktemp 临时目录字面量
#   2) 离线部署测试必须把四个非 /etc/momo 路径重定向到临时目录
#   3) install.sh 必须渲染全部四个接口文件（漏一个就可能留下旧产物）
#   4) verify.sh 必须含"渲染路径一致性"断言（否则装后无法自证）
#   5) 用 example 配置实际渲染一次，断言产物路径 == 配置路径，且不含临时目录
#
# 用法：sh tests/test_temp_path_gate.sh   （无需路由；在仓库根执行亦可）
# 退出码：0=干净；1=发现问题
# =============================================================================
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
TMP=$(TMPDIR=/tmp mktemp -d)
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok(){  printf '  [PASS] %-42s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
bad(){ printf '  [FAIL] %-42s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }

echo "=== temp path release gate ==="

# 1) 部署源（会进入渲染/安装的文件）不得写死 mktemp 临时目录。
#    测试脚本本身合法使用 mktemp，且 docs 描述故障现象，故只扫描部署源。
SRC_HITS=$(grep -nE '/tmp/tmp[^/[:space:]"'"'"']*/' \
    bin/*.sh core/*.sh core/*.py ui/*.js ui/*.json ui/*.rebuild \
    lib/*.sh lib/*.py scripts/*.sh config/* 2>/dev/null || true)
[ -z "$SRC_HITS" ] && ok "no hardcoded temp dir in deploy sources" "clean" \
                   || bad "no hardcoded temp dir in deploy sources" \
                          "$(printf '%s' "$SRC_HITS" | head -3)"

# 2) 离线部署测试必须重定向四个不在 /etc/momo 下的接口路径。
DT=tests/test_deploy_offline.sh
MISSING=""
for key in MOMO_LUCI_VIEW MOMO_RPCD_UC MOMO_RPCD_ACL MOMO_LUCI_MENU; do
    grep -q "^$key=\$TMP/" "$DT" || MISSING="$MISSING $key"
done
[ -z "$MISSING" ] && ok "deploy test isolates 4 interface paths" "all overridden to TMP" \
                   || bad "deploy test isolates 4 interface paths" "missing:$MISSING"
if grep -q 'MOMO_LUCI_VIEW=\$TMP/momo/www/status.js' "$DT" \
   && grep -qF 'LUCI_VIEW=\$MOMO_LUCI_VIEW' "$DT"; then
    ok "deploy test env.conf aliases in sync" "MOMO_* -> plain"
else
    bad "deploy test env.conf aliases in sync" "alias lines missing"
fi

# 3) install.sh 必须渲染全部四个接口模板。
INST=bin/install.sh
MISSING=""
for tpl in momo.rebuild momo-status-acl.json momo-status-menu.json luci_status.js; do
    grep -q "render \"\$ROOT/ui/$tpl\"" "$INST" || MISSING="$MISSING $tpl"
done
[ -z "$MISSING" ] && ok "install.sh renders all 4 interfaces" "ucode+acl+menu+view" \
                   || bad "install.sh renders all 4 interfaces" "missing:$MISSING"

# 4) verify.sh 必须有装后渲染路径一致性断言。
VER=bin/verify.sh
grep -q 'rendered status path' "$VER" && grep -q 'rendered acl path' "$VER" \
    && ok "verify.sh has rendered path assertions" "view+acl vs config" \
    || bad "verify.sh has rendered path assertions" "assertions missing"

# 5) 用 example 配置实际渲染一次，验证产物路径 == 配置路径。
#    （复刻 install.sh 的 render，输入用 example 的生产路径。）
CONF=config/env.conf.example
BASE=$(sed -n 's/^MOMO_BASE=//p' "$CONF" | head -1 | cut -d'#' -f1 | tr -d ' ')
SJ=$(sed -n 's/^MOMO_STATUS_JSON=//p' "$CONF" | head -1 | cut -d'#' -f1 | tr -d ' ')
SP=admin/services/momo/status
[ -n "$BASE" ] && [ -n "$SJ" ] \
    && ok "example config has base+status paths" "BASE=$BASE SJ=$SJ" \
    || bad "example config has base+status paths" "missing value"
render(){
    sed -e "s#__BASE__#$BASE#g" -e "s#__STATUS_JSON__#$SJ#g" -e "s#__STATUS_PATH__#$SP#g" "$1" > "$2"
}
render ui/luci_status.js "$TMP/status.js"
render ui/momo-status-acl.json "$TMP/acl.json"
render ui/momo-status-menu.json "$TMP/menu.json"
render ui/momo.rebuild "$TMP/rebuild.uc"

VIEW_SJ=$(grep -o "fs.read('[^']*')" "$TMP/status.js" | head -1 | sed "s/^fs.read('//; s/')$//")
[ "$VIEW_SJ" = "$SJ" ] && ok "rendered view status path == config" "$SJ" \
                       || bad "rendered view status path == config" "view=$VIEW_SJ conf=$SJ"
ACL_SJ=$(sed -n 's/^ *"\([^"]*\)": \["read"\]$/\1/p' "$TMP/acl.json" | head -1)
[ "$ACL_SJ" = "$SJ" ] && ok "rendered acl path == config" "$SJ" \
                      || bad "rendered acl path == config" "acl=$ACL_SJ conf=$SJ"
grep -q "^[[:space:]]*\"$SP\":" "$TMP/menu.json" \
    && ok "rendered menu key is relative" "$SP" \
    || bad "rendered menu key is relative" "unexpected key"

# 6) 渲染产物不得含 mktemp 临时目录字面量。
R_HITS=$(grep -nE '/tmp/tmp[^/[:space:]"'"'"']*/' "$TMP"/*.js "$TMP"/*.json "$TMP"/*.uc 2>/dev/null || true)
[ -z "$R_HITS" ] && ok "rendered outputs have no temp dir" "clean" \
                  || bad "rendered outputs have no temp dir" "$(printf '%s' "$R_HITS" | head -3)"

# 7) 负向自测：把临时路径写进 status.js 副本，一致性断言必须判为不一致。
POISON="$TMP/poisoned-status.js"
sed "s#$SJ#/tmp/tmp.POISON/momo/ui/status.json#" "$TMP/status.js" > "$POISON"
POISON_SJ=$(grep -o "fs.read('[^']*')" "$POISON" | head -1 | sed "s/^fs.read('//; s/')$//")
[ "$POISON_SJ" != "$SJ" ] && ok "poisoned view would FAIL verify" "$POISON_SJ != $SJ" \
                          || bad "poisoned view would FAIL verify" "not detected"

printf '%s\n' "--- summary: PASS=$PASS FAIL=$FAIL ---"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
