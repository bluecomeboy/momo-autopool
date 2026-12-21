#!/bin/sh
# =============================================================================
# 卸载 / 回滚 momo-autopool。两种模式：
#   sh uninstall.sh            # 卸载：删除本项目安装的文件，恢复 guard 原样
#   sh uninstall.sh --rollback # 回滚：从最近一次 install 的备份恢复所有文件
# 注意：不删除订阅缓存、池数据、日志、快照等业务数据。
# =============================================================================
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"   # 统一默认参数；env.conf 随后覆盖
CONF=${1:-"$ROOT/config/env.conf"}
[ -f "$CONF" ] && . "$CONF" || true
MODE=${1:-}
[ "$MODE" = "--rollback" ] && CONF="$ROOT/config/env.conf"

BASE=${BASE:-/etc/momo/auto}
UI=${UI:-/etc/momo/ui}
GUARD=${GUARD:-/etc/momo/scripts/guard.sh}
CRONTAB=${CRONTAB:-/etc/crontabs/root}
RPCD_UC=${RPCD_UC:-/usr/share/rpcd/ucode/momo.rebuild}
RPCD_ACL=${RPCD_ACL:-/usr/share/rpcd/acl.d/momo-status.json}
LUCI_MENU=${LUCI_MENU:-/usr/share/luci/menu.d/luci-app-momo-status.json}
LUCI_VIEW=${LUCI_VIEW:-/www/luci-static/resources/view/momo/status.js}

if [ "$MODE" = "--rollback" ]; then
    BK=$(ls -dt "$BASE"/status-ui-backup-* 2>/dev/null | head -1)
    [ -n "$BK" ] || { echo "!! 未找到备份目录"; exit 2; }
    echo "=== rollback from $BK"
    # 备份文件名是原路径把 / 换成 _，按已知清单逐一还原
    for pair in \
        "gen.py:$BASE/gen.py" "update_sub.sh:$BASE/update_sub.sh" \
        "watch.sh:$BASE/watch.sh" "doctor.sh:$BASE/doctor.sh" \
        "yt_real.py:$BASE/yt_real.py" "measure_step.sh:$BASE/measure_step.sh" \
        "measure.sh:$BASE/measure.sh" "measure_bw.py:$BASE/measure_bw.py" \
        "merge_pool.py:$BASE/merge_pool.py" "yamlmini.py:$BASE/yamlmini.py" \
        "pool_policy.json:$BASE/pool_policy.json" "status.py:$BASE/status.py" \
        "manual_build.sh:$BASE/manual_build.sh" "set_heartbeat.sh:$BASE/set_heartbeat.sh" \
        "set_policy.sh:$BASE/set_policy.sh" "adapt.sh:$BASE/adapt.sh" \
        "momoenv.py:$BASE/momoenv.py" "env.conf:$BASE/env.conf" \
        "index.html:$UI/index.html" "sw.js:$UI/sw.js"; do
        name=${pair%%:*}; dst=${pair#*:}
        src="$BK/$(echo "$dst" | tr '/' '_')"
        [ -f "$src" ] && cp -p "$src" "$dst" || true
    done
    echo "=== restored core files. rpcd/LuCI/crontab 需按 backup 目录手动核对。"
    /etc/init.d/rpcd restart >/dev/null 2>&1 || true
    exit 0
fi

echo "=== uninstall (data files retained)"
# 删除本项目安装到系统位置的文件
rm -f "$BASE/status.py" "$BASE/manual_build.sh" "$BASE/set_heartbeat.sh" "$BASE/set_policy.sh"
rm -f "$BASE/yacd_patch.py" "$BASE/patch_guard.py"
rm -f "$BASE/adapt.sh" "$BASE/momoenv.py"
rm -rf "$BASE/lib"
rm -f "$RPCD_UC" "$RPCD_ACL" "$LUCI_MENU" "$LUCI_VIEW"
# cron 去掉本项目行
tmp=/tmp/momo-uninstall-cron
crontab -l 2>/dev/null | grep -v -F "$BASE/status.py" > "$tmp" || : > "$tmp"
crontab "$tmp"; rm -f "$tmp"
# 还原 guard：去掉心跳行（若备份存在则用备份）
bk=$(ls -dt "$BASE"/status-ui-backup-* 2>/dev/null | head -1)
if [ -n "$bk" ] && [ -f "$bk/$(echo "$GUARD" | tr '/' '_')" ]; then
    cp -p "$bk/$(echo "$GUARD" | tr '/' '_')" "$GUARD"
else
    sed -i '/\.momo_guard_heartbeat/d' "$GUARD" 2>/dev/null || true
fi
/etc/init.d/rpcd restart >/dev/null 2>&1 || true
echo "=== done. 核心流水线脚本（gen.py 等）保留，如需还原请用 --rollback。"
