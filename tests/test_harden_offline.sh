#!/bin/sh
# =============================================================================
# 插件层加固的离线测试（桩化 hijack.ut / uci / nft / utpl / init，不碰真实系统）
#   sh tests/test_harden_offline.sh
# 覆盖：
#   1. 首次加固：dport 53 -> { 53, 853 }，生成备份
#   2. 幂等：再次执行不重复改写、不产生新备份
#   3. fd 上限写入 UCI（桩记录调用）
#   4. 关闭开关（HARDEN_DOT_HIJACK=0 / DEPLOY_HARDEN 语义）时不改文件
#   5. 模板结构不匹配时安全跳过（不破坏文件）
# =============================================================================
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(TMPDIR=/tmp mktemp -d)
PASS=0; FAIL=0
ok(){  printf '  [PASS] %-40s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
bad(){ printf '  [FAIL] %-40s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }

STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/base"
# utpl 桩：把模板原样输出（把 utpl 模板标记去掉即可，测试只关心 dport 串）
cat > "$STUB/utpl" <<'EOF'
#!/bin/sh
# $2 = file (utpl -S file)
f=${2:-${1:-}}
[ -f "$f" ] && sed -e '/{%/d' -e '/%}/d' "$f"
EOF
# uci 桩：记录 set/commit；get 回放回写入的值（模拟真实 uci 的幂等判定）
cat > "$STUB/uci" <<EOF
#!/bin/sh
echo "\$*" >> "$TMP/uci.calls"
if [ "\$1" = "-q" ] && [ "\$2" = "get" ]; then
    key=\$3
    val=\$(sed -n "s/^set \$key=//p" "$TMP/uci.state" 2>/dev/null | tail -1)
    [ -n "\$val" ] && { echo "\$val"; exit 0; }
    exit 1
fi
[ "\$1" = "set" ] && echo "\$*" >> "$TMP/uci.state"
exit 0
EOF
# nft 桩：记录所有调用；"list table inet momo" 按状态文件回放当前规则，
# 使 reload_hijack 的幂等判定（hijack_active）可被测试。delete 清空状态。
cat > "$STUB/nft" <<EOF
#!/bin/sh
echo "\$*" >> "$TMP/nft.calls"
case "\$*" in
  "list table inet momo")
    [ -f "$TMP/nft.state" ] && cat "$TMP/nft.state"
    ;;
  "delete table inet momo")
    rm -f "$TMP/nft.state"
    ;;
  -f\ -)
    # 从 stdin 读取 utpl 渲染的规则，存为当前状态
    cat > "$TMP/nft.state"
    ;;
esac
exit 0
EOF
# init 桩：status/stop/start 全成功
cat > "$STUB/initd" <<'EOF'
#!/bin/sh
exit 0
EOF
for f in utpl uci nft initd; do chmod 755 "$STUB/$f"; done
PATH="$STUB:$PATH"; export PATH

# 模板桩：含 lan_dns_hijack 的 th dport 53 规则
TPL="$TMP/hijack.ut"
cat > "$TPL" <<'EOF'
table inet momo {
	chain lan_dns_hijack {
		meta nfproto @dns_hijack_nfproto meta l4proto { tcp, udp } th dport 53 counter redirect to :1053 #
	}
}
EOF
# 测试配置：全部路径指向桩
CONF="$TMP/env.conf"
cat > "$CONF" <<EOF
BASE=$TMP/base
INIT=$STUB/initd
HARDEN_DOT_HIJACK=1
HARDEN_NOFILE=16384
HARDEN_HIJACK_UT=$TPL
HARDEN_SAFE_RESTART=1
EOF
# 关闭安全重启以加快测试（避免桩 sleep），用 env 覆盖
HARDEN_SAFE_RESTART=0; export HARDEN_SAFE_RESTART

printf '=== harden offline tests ===\n'

# 1) 首次加固
sh "$ROOT/bin/harden_momo.sh" "$CONF" > "$TMP/h1.out" 2>&1
r1=$?
[ "$r1" -eq 0 ] && ok "harden first run rc=0" "rc=$r1" \
                 || { bad "harden first run rc=0" "rc=$r1"; tail -8 "$TMP/h1.out"; }
grep -q 'dport { 53, 853 }' "$TPL" && ok "dport 53 -> {53,853}" "patched" \
    || bad "dport 53 -> {53,853}" "not patched"
nbak=$(find "$TMP" -name 'hijack.ut.bak-*' 2>/dev/null | wc -l)
[ "$nbak" -ge 1 ] && ok "backup created" "$nbak file(s)" \
                   || bad "backup created" "none"
grep -q 'rlimit_nofile_soft=16384' "$TMP/uci.calls" 2>/dev/null && ok "nofile written to UCI" "soft=16384" \
    || bad "nofile written to UCI" "not recorded"

# 2) 幂等：再次执行不重复改写
grep -c 'dport { 53, 853 }' "$TPL" > "$TMP/c1"
# 首次运行后 nft 状态应已含 853（reload 生效）
grep -q 'dport { 53, 853 }' "$TMP/nft.state" 2>/dev/null && ok "nft state has 853 after first run" "active" \
    || bad "nft state has 853 after first run" "missing"
nbdel1=$(grep -c 'delete table inet momo' "$TMP/nft.calls" 2>/dev/null || echo 0)
sh "$ROOT/bin/harden_momo.sh" "$CONF" > "$TMP/h2.out" 2>&1
r2=$?
[ "$r2" -eq 0 ] && ok "harden second run rc=0" "rc=$r2" \
                 || bad "harden second run rc=0" "rc=$r2"
grep -q 'already present, skip' "$TMP/h2.out" && ok "idempotent: skip existing rule" "skipped" \
    || bad "idempotent: skip existing rule" "re-applied"
grep -q 'nft hijack already active, skip reload' "$TMP/h2.out" && ok "idempotent: no nft table rebuild" "skip reload" \
    || bad "idempotent: no nft table rebuild" "rebuilt again"
nbdel2=$(grep -c 'delete table inet momo' "$TMP/nft.calls" 2>/dev/null || echo 0)
[ "$nbdel2" -eq "$nbdel1" ] && ok "idempotent: no delete table call" "$nbdel2 == $nbdel1" \
    || bad "idempotent: no delete table call" "$nbdel2 != $nbdel1"
nbak2=$(find "$TMP" -name 'hijack.ut.bak-*' 2>/dev/null | wc -l)
[ "$nbak2" -eq "$nbak" ] && ok "idempotent: no new backup" "$nbak2 == $nbak" \
                   || bad "idempotent: no new backup" "$nbak2 != $nbak"

# 2b) 运行规则缺失时（模板已加固但 nft 表丢失）仍重建，避免幂等过度导致加固丢失
rm -f "$TMP/nft.state"
nbdel_before=$(grep -c 'delete table inet momo' "$TMP/nft.calls" 2>/dev/null || echo 0)
sh "$ROOT/bin/harden_momo.sh" "$CONF" > "$TMP/h2b.out" 2>&1
r2b=$?
[ "$r2b" -eq 0 ] && ok "rebuild when nft rule missing rc=0" "rc=$r2b" \
                 || bad "rebuild when nft rule missing rc=0" "rc=$r2b"
grep -q 'nft hijack table reloaded' "$TMP/h2b.out" && ok "rebuild when nft rule missing" "reloaded" \
    || bad "rebuild when nft rule missing" "did not reload"
nbdel_after=$(grep -c 'delete table inet momo' "$TMP/nft.calls" 2>/dev/null || echo 0)
[ "$nbdel_after" -gt "$nbdel_before" ] && ok "nft table rebuilt on missing rule" "$nbdel_before -> $nbdel_after" \
    || bad "nft table rebuilt on missing rule" "no delete call"
grep -q 'dport { 53, 853 }' "$TMP/nft.state" 2>/dev/null && ok "rule restored after rebuild" "active" \
    || bad "rule restored after rebuild" "missing"

# 3) 关闭 dot 加固时不改文件
TPL2="$TMP/hijack2.ut"; cp "$TPL" "$TPL2"
# 先还原成未加固状态
sed -i 's/dport { 53, 853 }/dport 53/' "$TPL2"
CONF2="$TMP/env2.conf"; sed "s#$TPL#$TPL2#" "$CONF" > "$CONF2"
printf 'HARDEN_DOT_HIJACK=0\n' >> "$CONF2"
sh "$ROOT/bin/harden_momo.sh" "$CONF2" > "$TMP/h3.out" 2>&1
grep -q 'DOT hijack disabled' "$TMP/h3.out" && ok "disabled flag skips dot patch" "skipped" \
    || bad "disabled flag skips dot patch" "patched anyway"
grep -q 'dport { 53, 853 }' "$TPL2" && bad "disabled leaves file untouched" "was patched" \
    || ok "disabled leaves file untouched" "unchanged"

# 4) 模板结构不匹配时安全跳过
TPL3="$TMP/hijack3.ut"; printf 'table inet x { chain y { } }\n' > "$TPL3"
CONF3="$TMP/env3.conf"; sed "s#$TPL#$TPL3#" "$CONF" > "$CONF3"
sh "$ROOT/bin/harden_momo.sh" "$CONF3" > "$TMP/h4.out" 2>&1
r4=$?
[ "$r4" -eq 0 ] && grep -q 'template\|pattern' "$TMP/h4.out" && ok "unknown template safe skip" "rc=0 + warn" \
    || { bad "unknown template safe skip" "rc=$r4"; tail -5 "$TMP/h4.out"; }

printf '%s\n' "--- summary: PASS=$PASS FAIL=$FAIL ---"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
