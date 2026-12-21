#!/bin/sh
# =============================================================================
# 一键部署编排的离线冒烟测试（不依赖路由、不触碰系统路径）
#   sh tests/test_deploy_offline.sh
# 覆盖：
#   1. check_config 对合法配置通过、对坏端口拒绝
#   2. deploy.sh 帮助可用
#   3. deploy.sh 在依赖探测 FAIL 时中止（非路由环境必然 FAIL）
#   4. 中止后部署互斥标志被清理（trap 生效）
#   5. 重复执行结果一致（幂等/可重复）
# 说明：路由上的 flock 在本地缺失，用临时 shim 代替;所有路径重定向到临时目录。
# =============================================================================
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# 用 POSIX 风格 /tmp，避免 Windows 临时路径中的 'C:' 破坏 PATH 的 ':' 分隔
TMP=$(TMPDIR=/tmp mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"

PASS=0; FAIL=0
ok(){  printf '  [PASS] %-38s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
bad(){ printf '  [FAIL] %-38s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }

# flock shim：本地只需"抢锁成功"语义
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/flock"; chmod 755 "$TMP/bin/flock"
PATH="$TMP/bin:$PATH"; export PATH
# 部署并发锁也重定向到临时目录，避免污染系统 /tmp
DEPLOY_ONCE_LOCK="$TMP/deploy.once.lock"; export DEPLOY_ONCE_LOCK
CRONTAB="$TMP/crontab"; export CRONTAB
printf '*/2 * * * * /etc/momo/scripts/guard.sh\n' > "$CRONTAB"

# 合法配置：把 /etc/momo 全部重定向到临时目录，锁也重定向
GOOD="$TMP/env.conf"
sed "s#/etc/momo#$TMP/momo#g; s#/tmp/\.momo_deploy_lock#$TMP/deploy.lock#g" \
    "$ROOT/config/env.conf.example" > "$GOOD"
# 关键：LuCI/rpcd 视图路径不在 /etc/momo 下，sed 覆盖不到。若不重定向，
# 在真路由上跑本测试时 install.sh 会把渲染后的 status.js 写到线上 /www，
# 且把 __STATUS_JSON__ 渲染成 $TMP/... 路径 → 状态页 NotFoundError。
# 这些键在 env.conf 中以 MOMO_ 前缀定义，source 时会覆盖同名导出变量，故在此追加覆盖。
mkdir -p "$TMP/momo/www" "$TMP/momo/rpcd" "$TMP/momo/menu.d"
cat >> "$GOOD" <<EOF
MOMO_LUCI_VIEW=$TMP/momo/www/status.js
MOMO_RPCD_UC=$TMP/momo/rpcd/momo.rebuild
MOMO_RPCD_ACL=$TMP/momo/rpcd/momo-status.json
MOMO_LUCI_MENU=$TMP/momo/menu.d/luci-app-momo-status.json
LUCI_VIEW=\$MOMO_LUCI_VIEW
RPCD_UC=\$MOMO_RPCD_UC
RPCD_ACL=\$MOMO_RPCD_ACL
LUCI_MENU=\$MOMO_LUCI_MENU
EOF

printf '=== deploy offline smoke tests ===\n'

# 1) 配置检查：合法 / 坏端口
sh "$ROOT/bin/check_config.sh" "$GOOD" > "$TMP/cc.out" 2>&1
[ $? -eq 0 ] && ok "check_config good conf" "$(grep -o 'FAIL=0' "$TMP/cc.out" | tail -1)" \
               || { bad "check_config good conf" "$(tail -3 "$TMP/cc.out")"; }
BAD="$TMP/env.bad.conf"
sed 's/^MOMO_API_PORT=9090/MOMO_API_PORT=99999/' "$GOOD" > "$BAD"
sh "$ROOT/bin/check_config.sh" "$BAD" > "$TMP/cb.out" 2>&1
[ $? -ne 0 ] && ok "check_config rejects bad port" "rc!=0" \
               || bad "check_config rejects bad port" "accepted 99999"
# 端口冲突：把 MIXED_PORT 改成与 API 相同，必须拒绝
DUP="$TMP/env.dup.conf"
sed 's/^MOMO_MIXED_PORT=7891/MOMO_MIXED_PORT=9090/' "$GOOD" > "$DUP"
sh "$ROOT/bin/check_config.sh" "$DUP" > "$TMP/cdup.out" 2>&1
[ $? -ne 0 ] && grep -q 'port:unique' "$TMP/cdup.out" \
    && ok "check_config rejects duplicate port" "port:unique FAIL" \
    || bad "check_config rejects duplicate port" "accepted duplicate"

# 2) 帮助
sh "$ROOT/bin/deploy.sh" --help > "$TMP/help.out" 2>&1
[ $? -eq 0 ] && grep -q '用法：sh bin/deploy.sh' "$TMP/help.out" \
    && ok "deploy --help" "rc=0 + usage" || bad "deploy --help" "unexpected"

# 3) 依赖探测 FAIL 时中止（非路由环境）
sh "$ROOT/bin/deploy.sh" --conf "$GOOD" > "$TMP/d1.out" 2>&1
rc1=$?
[ "$rc1" -eq 1 ] && ok "deploy aborts on preflight FAIL" "rc=1" \
                  || bad "deploy aborts on preflight FAIL" "rc=$rc1"
grep -q '部署失败于阶段' "$TMP/d1.out" && ok "deploy failure diagnostic" "stage shown" \
    || bad "deploy failure diagnostic" "no stage marker"

# 4) 互斥标志被清理
[ ! -e "$TMP/deploy.lock" ] && ok "deploy lock cleaned on fail" "removed" \
                            || bad "deploy lock cleaned on fail" "left behind"

# 5) 重复执行一致（幂等）
sh "$ROOT/bin/deploy.sh" --conf "$GOOD" > "$TMP/d2.out" 2>&1
rc2=$?
[ "$rc2" -eq "$rc1" ] && ok "deploy repeatable" "rc=$rc1 == $rc2" \
                      || bad "deploy repeatable" "rc=$rc1 != $rc2"
[ ! -e "$TMP/deploy.lock" ] && ok "lock cleaned after repeat" "removed" \
                            || bad "lock cleaned after repeat" "left behind"

# 6) 日志落盘（BASE 被重定向到 $TMP/momo/auto）
nlog=$(find "$TMP/momo/auto/logs" -name 'deploy-*.log' 2>/dev/null | wc -l)
[ "$nlog" -ge 2 ] && ok "deploy log written" "$nlog files" \
                  || bad "deploy log written" "$nlog files"

# --- 建桩：模拟 --install-deps 已装好致命依赖（sing-box/init/uci/ubus/rpcd 等）---
STUB="$TMP/stub"; mkdir -p "$STUB"
for c in uci ubus opkg ip ucode crontab rpcd sing-box setsid logread; do printf '#!/bin/sh\nexit 0\n' > "$STUB/$c"; chmod 755 "$STUB/$c"; done
# crontab 桩：-l 输出当前文件，写操作落回 $CRONTAB，便于验证 guard 行是否保留
cat > "$STUB/crontab" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ]; then
    [ -f "$CRONTAB" ] && cat "$CRONTAB"
    exit 0
elif [ -n "$1" ]; then
    cat "$1" > "$CRONTAB"
    exit 0
fi
cat > "$CRONTAB"
EOF
chmod 755 "$STUB/crontab"
# uci get 返回空 secret（模拟全新路由未配置），ubus list 返回 0
printf '#!/bin/sh\nexit 0\n' > "$STUB/uci"; chmod 755 "$STUB/uci"
PATH="$STUB:$PATH"; export PATH
# 致命文件路径也用桩：sing-box 二进制、momo init、uci config
mkdir -p "$TMP/momo/stub"
printf '#!/bin/sh\nexit 0\n' > "$TMP/momo/stub/sing-box"; chmod 755 "$TMP/momo/stub/sing-box"
printf '#!/bin/sh\nexit 0\n' > "$TMP/momo/stub/initd"; chmod 755 "$TMP/momo/stub/initd"
touch "$TMP/momo/stub/config-momo"
# 生成一份“致命项齐全、setup 项缺失”的配置：覆盖 sing-box/init/uci secret key 指向桩
BOOT="$TMP/env.boot.conf"
cp "$GOOD" "$BOOT"
cat >> "$BOOT" <<EOF
SINGBOX_BIN=$TMP/momo/stub/sing-box
INIT=$TMP/momo/stub/initd
CRONTAB=$TMP/crontab
EOF
# secret key 文件路径用 UCI_CONF 环境变量覆盖为桩，避免触碰系统目录
UCI_CONF="$TMP/momo/stub/config-momo"; export UCI_CONF

# 7) bootstrap 分级：致命项齐全但无订阅/secret，常规 preflight FAIL、bootstrap PASS
sh "$ROOT/bin/preflight.sh" "$BOOT" > "$TMP/pf.normal.out" 2>&1
pfn=$?
sh "$ROOT/bin/preflight.sh" "$BOOT" --bootstrap > "$TMP/pf.boot.out" 2>&1
pfb=$?
[ "$pfn" -ne 0 ] && ok "preflight normal rejects unset setup" "rc=$pfn" \
                  || bad "preflight normal rejects unset setup" "rc=$pfn (expected FAIL)"
[ "$pfb" -eq 0 ] && ok "preflight bootstrap passes with deps" "rc=$pfb" \
                  || { bad "preflight bootstrap passes with deps" "rc=$pfb (expected 0)"; tail -6 "$TMP/pf.boot.out"; }
grep -q '\[WARN\].*bootstrap: deferred' "$TMP/pf.boot.out" \
    && ok "bootstrap degrades setup items to WARN" "WARN present" \
    || bad "bootstrap degrades setup items to WARN" "no deferred WARN"

# 8) bootstrap 模式部署全流程：致命依赖齐全、setup 未就绪时应走完 install/verify 并退出 0
sh "$ROOT/bin/deploy.sh" --conf "$BOOT" --bootstrap > "$TMP/d3.out" 2>&1
rc3=$?
[ "$rc3" -eq 0 ] && ok "deploy --bootstrap completes" "rc=0" \
                  || { bad "deploy --bootstrap completes" "rc=$rc3"; tail -8 "$TMP/d3.out"; }
grep -q 'DEPLOY OK' "$TMP/d3.out" && ok "bootstrap deploy reports OK" "marker found" \
    || bad "bootstrap deploy reports OK" "no marker"
grep -q 'bootstrap 模式跳过' "$TMP/d3.out" && ok "bootstrap skips healthcheck" "skipped" \
                  || bad "bootstrap skips healthcheck" "not skipped"

# 8b/8c) 临时路径门禁：渲染产物路径必须等于本次配置值（离线测试配置也指向临时目录）。
# 与 bin/verify.sh 同逻辑；防止 MOMO_LUCI_VIEW/RPCD_ACL 未重定向时把临时路径写进线上。
EXPECT_SJ="$TMP/momo/ui/status.json"
VIEW_SJ=$(grep -o "fs.read('[^']*')" "$TMP/momo/www/status.js" 2>/dev/null | head -1 | sed "s/^fs.read('//; s/')$//")
[ "$VIEW_SJ" = "$EXPECT_SJ" ] && ok "bootstrap rendered view == conf" "$EXPECT_SJ" \
                              || bad "bootstrap rendered view == conf" "view=${VIEW_SJ:-<missing>} conf=$EXPECT_SJ"
ACL_SJ=$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(next(iter(d["luci-app-momo"]["read"]["file"])))' \
    "$TMP/momo/rpcd/momo-status.json" 2>/dev/null || true)
[ "$ACL_SJ" = "$EXPECT_SJ" ] && ok "bootstrap rendered acl == conf" "$EXPECT_SJ" \
                             || bad "bootstrap rendered acl == conf" "acl=${ACL_SJ:-<missing>} conf=$EXPECT_SJ"

# 9) 部署不得删掉 guard.sh 自愈 cron（状态页"cron 未配"回归）
ng=$(grep -c -F '/etc/momo/scripts/guard.sh' "$CRONTAB" 2>/dev/null || echo 0)
[ "$ng" -eq 1 ] && ok "guard cron preserved once" "1 line" \
                || bad "guard cron preserved once" "count=$ng"
grep -q -F "$TMP/momo/auto/status.py" "$CRONTAB" 2>/dev/null \
    && ok "status cron registered" "present" || bad "status cron registered" "missing"

# 10) 统一命名：env.conf 中用 MOMO_DEPLOY_BOOTSTRAP 也能触发 bootstrap（无需 --bootstrap）
BOOTENV="$TMP/env.bootenv.conf"
cp "$BOOT" "$BOOTENV"
cat >> "$BOOTENV" <<EOF
MOMO_DEPLOY_BOOTSTRAP=1
DEPLOY_BOOTSTRAP=\$MOMO_DEPLOY_BOOTSTRAP
EOF
sh "$ROOT/bin/preflight.sh" "$BOOTENV" > "$TMP/pf.envboot.out" 2>&1
pfe=$?
[ "$pfe" -eq 0 ] && ok "bootstrap via MOMO_DEPLOY_BOOTSTRAP" "rc=0" \
                  || { bad "bootstrap via MOMO_DEPLOY_BOOTSTRAP" "rc=$pfe"; tail -4 "$TMP/pf.envboot.out"; }
grep -q '\[WARN\].*bootstrap: deferred' "$TMP/pf.envboot.out" \
    && ok "env bootstrap degrades setup items" "WARN present" \
    || bad "env bootstrap degrades setup items" "no deferred WARN"

# 11) 依赖冲突：opkg install 报冲突时给出明确信息并非零退出
CONFBIN="$TMP/conflictbin"; mkdir -p "$CONFBIN"
cat > "$CONFBIN/opkg" <<'EOF'
#!/bin/sh
case "$1" in
    list-installed) exit 0 ;;
    update) exit 0 ;;
    install) echo "pkg conflicts with another version" >&2; exit 1 ;;
esac
exit 0
EOF
chmod 755 "$CONFBIN/opkg"
PATH="$CONFBIN:$PATH" sh "$ROOT/bin/deploy.sh" --conf "$GOOD" --install-deps > "$TMP/dep_conflict.out" 2>&1
dpc=$?
[ "$dpc" -ne 0 ] && ok "dep conflict -> non-zero exit" "rc=$dpc" \
                  || bad "dep conflict -> non-zero exit" "rc=0"
grep -q '依赖冲突' "$TMP/dep_conflict.out" && ok "dep conflict clear message" "hint shown" \
    || bad "dep conflict clear message" "no hint"

# 12) 服务启动失败：init start 非零 + status 始终非 running -> 部署失败且信息清晰
FAILINIT="$TMP/momo/stub/initd_fail"
cat > "$FAILINIT" <<'EOF'
#!/bin/sh
case "$1" in
    status) exit 1 ;;
    start) echo "simulated start failure" >&2; exit 1 ;;
esac
exit 0
EOF
chmod 755 "$FAILINIT"
BOOTFAIL="$TMP/env.bootfail.conf"
sed "s#^INIT=$TMP/momo/stub/initd\$#INIT=$FAILINIT#" "$BOOT" > "$BOOTFAIL"
sh "$ROOT/bin/deploy.sh" --conf "$BOOTFAIL" --bootstrap > "$TMP/svc_fail.out" 2>&1
svc=$?
[ "$svc" -ne 0 ] && ok "service start fail -> non-zero exit" "rc=$svc" \
                  || bad "service start fail -> non-zero exit" "rc=0"
grep -q '服务启动失败' "$TMP/svc_fail.out" && ok "service start fail clear message" "stage shown" \
    || bad "service start fail clear message" "no stage marker"

printf '%s\n' "--- summary: PASS=$PASS FAIL=$FAIL ---"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
