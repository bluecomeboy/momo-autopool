#!/bin/sh
# =============================================================================
# momo-autopool installer (idempotent, with timestamped backups + rollback).
# 在目标路由上运行：
#   cp -r momo-autopool-portable /etc/momo/autopool
#   cd /etc/momo/autopool
#   sh bin/preflight.sh
#   sh bin/install.sh
#
# 部署模型：源码整包保留在 PREFIX（默认 /etc/momo/autopool），脚本仍安装到
# momo 原有位置（BASE / UI / rpcd / LuCI），因此相对路径 ../lib/adapt.sh 与
# 源码树一致；MOMO_SRC_DIR 会被写入 env.conf 供 doctor 漂移检测使用。
# =============================================================================
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"   # 统一默认参数（唯一权威来源）；env.conf 随后覆盖
# 支持 MOMO_ENV_CONF 覆盖（与 preflight/verify 一致，便于自定义路径与自动化测试）
CONF="${MOMO_ENV_CONF:-$ROOT/config/env.conf}"
[ -f "$CONF" ] || { echo "!! 缺少 config/env.conf，请先从 env.conf.example 复制并修改"; exit 2; }
. "$CONF"

BASE=${BASE:-/etc/momo/auto}
SUBDIR=${SUBDIR:-/etc/momo/subscriptions}
UI=${UI:-/etc/momo/ui}
PROFILE=${PROFILE:-/etc/momo/profiles/momo-singbox.json}
STATUS_JSON=${STATUS_JSON:-$UI/status.json}
POOL_HIST=${POOL_HIST:-$UI/pool_history.jsonl}
SETTINGS=${SETTINGS:-$BASE/status_settings.json}
POLICY=${POLICY:-$BASE/pool_policy.json}
GUARD=${GUARD:-/etc/momo/scripts/guard.sh}
CRONTAB=${CRONTAB:-/etc/crontabs/root}
RPCD_UC=${RPCD_UC:-/usr/share/rpcd/ucode/momo.rebuild}
RPCD_ACL=${RPCD_ACL:-/usr/share/rpcd/acl.d/momo-status.json}
LUCI_MENU=${LUCI_MENU:-/usr/share/luci/menu.d/luci-app-momo-status.json}
LUCI_VIEW=${LUCI_VIEW:-/www/luci-static/resources/view/momo/status.js}
STATUS_URL=${STATUS_URL:-/cgi-bin/luci/admin/services/momo/status}
PY=${PY:-python3}
INIT=${INIT:-/etc/init.d/momo}

# STATUS_URL 是浏览器完整路径；menu.d 的 key 必须是去掉 /cgi-bin/luci/ 的
# 相对路径（共享函数定义在 config/defaults.sh）。
STATUS_PATH=$(luci_menu_key "$STATUS_URL")

TS=$(date +%Y%m%d-%H%M%S)
BK="$BASE/status-ui-backup-$TS"
mkdir -p "$BK"

echo "=== backup -> $BK"
for f in "$BASE/gen.py" "$BASE/update_sub.sh" "$BASE/watch.sh" "$BASE/doctor.sh" \
         "$BASE/yt_real.py" "$BASE/measure_step.sh" "$BASE/measure.sh" \
         "$BASE/measure_bw.py" "$BASE/merge_pool.py" "$BASE/yamlmini.py" \
         "$BASE/pool_policy.json" "$BASE/status.py" "$BASE/manual_build.sh" \
         "$BASE/set_heartbeat.sh" "$BASE/set_policy.sh" "$BASE/adapt.sh" \
         "$BASE/momoenv.py" "$BASE/env.conf" "$GUARD" "$UI/index.html" "$UI/sw.js" \
         "$RPCD_UC" "$RPCD_ACL" "$LUCI_MENU" "$LUCI_VIEW" "$CRONTAB"; do
    [ -e "$f" ] && cp -p "$f" "$BK/$(echo "$f" | tr '/' '_')" 2>/dev/null || true
done

# --- 0. 把适配层与 env.conf 写入 PREFIX（源码内已用相对路径引用）---
echo "=== adapt layer"
mkdir -p "$ROOT/lib" "$ROOT/config"
# 若 env.conf 尚未写入 MOMO_SRC_DIR，补一行（幂等）
grep -q '^MOMO_SRC_DIR=' "$CONF" || echo 'MOMO_SRC_DIR=' >> "$CONF"
grep -q '^SRC_DIR=' "$CONF" || echo "SRC_DIR=$ROOT" >> "$CONF"
# 用 sed 把已有行更新为当前 ROOT
sed -i "s#^MOMO_SRC_DIR=.*#MOMO_SRC_DIR=$ROOT#" "$CONF"
sed -i "s#^SRC_DIR=.*#SRC_DIR=$ROOT#" "$CONF"

# --- 1. 核心流水线 → BASE ---
echo "=== core pipeline -> $BASE"
mkdir -p "$BASE"
cp "$ROOT/core/gen.py" "$BASE/gen.py"
cp "$ROOT/core/update_sub.sh" "$BASE/update_sub.sh"; chmod 755 "$BASE/update_sub.sh"
cp "$ROOT/core/watch.sh" "$BASE/watch.sh"; chmod 755 "$BASE/watch.sh"
cp "$ROOT/core/doctor.sh" "$BASE/doctor.sh"; chmod 755 "$BASE/doctor.sh"
cp "$ROOT/core/yt_real.py" "$BASE/yt_real.py"; chmod 755 "$BASE/yt_real.py"
cp "$ROOT/core/measure_step.sh" "$BASE/measure_step.sh"; chmod 755 "$BASE/measure_step.sh"
cp "$ROOT/core/measure.sh" "$BASE/measure.sh"; chmod 755 "$BASE/measure.sh"
cp "$ROOT/core/measure_bw.py" "$BASE/measure_bw.py"; chmod 755 "$BASE/measure_bw.py"
cp "$ROOT/core/merge_pool.py" "$BASE/merge_pool.py"; chmod 755 "$BASE/merge_pool.py"
cp "$ROOT/core/yamlmini.py" "$BASE/yamlmini.py"
# 适配层副本：安装到 BASE/lib/*（脚本相对 ../lib 引用时可回退到此处）
mkdir -p "$BASE/lib"
cp "$ROOT/lib/adapt.sh" "$BASE/lib/adapt.sh"
cp "$ROOT/lib/momoenv.py" "$BASE/lib/momoenv.py"
# 兜底：BASE 根目录也放一份（供 flat 部署脚本找 adapt.sh）
cp "$ROOT/lib/adapt.sh" "$BASE/adapt.sh"
cp "$ROOT/lib/momoenv.py" "$BASE/momoenv.py"
# env.conf 安装到 BASE（Python/脚本就近读取）
cp "$CONF" "$BASE/env.conf"
# 策略文件：仅首次安装或缺失时落地，避免覆盖在线修改
[ -f "$POLICY" ] || cp "$ROOT/config/pool_policy.json.example" "$POLICY"

# --- 2. 状态与操作脚本 → BASE ---
echo "=== status/ops scripts -> $BASE"
cp "$ROOT/ui/status.py" "$BASE/status.py"; chmod 755 "$BASE/status.py"
cp "$ROOT/ui/manual_build.sh" "$BASE/manual_build.sh"; chmod 755 "$BASE/manual_build.sh"
cp "$ROOT/ui/set_heartbeat.sh" "$BASE/set_heartbeat.sh"; chmod 755 "$BASE/set_heartbeat.sh"
cp "$ROOT/ui/set_policy.sh" "$BASE/set_policy.sh"; chmod 755 "$BASE/set_policy.sh"

# --- 3. 渲染带占位符的接口文件 ---
echo "=== render interface templates"
mkdir -p "$(dirname "$RPCD_UC")" "$(dirname "$RPCD_ACL")" "$(dirname "$LUCI_MENU")" "$(dirname "$LUCI_VIEW")"
render() { # $1=src $2=dst
    sed -e "s#__BASE__#$BASE#g" \
        -e "s#__STATUS_JSON__#$STATUS_JSON#g" \
        -e "s#__STATUS_PATH__#$STATUS_PATH#g" \
        "$1" > "$2"
}
render "$ROOT/ui/momo.rebuild" "$RPCD_UC"; chmod 644 "$RPCD_UC"
render "$ROOT/ui/momo-status-acl.json" "$RPCD_ACL"; chmod 644 "$RPCD_ACL"
render "$ROOT/ui/momo-status-menu.json" "$LUCI_MENU"; chmod 644 "$LUCI_MENU"
render "$ROOT/ui/luci_status.js" "$LUCI_VIEW"; chmod 644 "$LUCI_VIEW"

# --- 4. yacd 胶囊 + guard 心跳（幂等脚本；可选增强，失败不阻断核心部署）---
echo "=== yacd chip + guard heartbeat (optional)"
cp "$ROOT/ui/yacd_patch.py" "$BASE/yacd_patch.py"
cp "$ROOT/ui/patch_guard.py" "$BASE/patch_guard.py"
# 目标机可能未装 yacd 面板，或 guard.sh 版本不同缺少 COOLDOWN 标记；
# 这类属于可选增强，任何失败都降为 WARN，不影响核心流水线与接口安装。
if ( cd "$BASE" && "$PY" yacd_patch.py ); then :; else echo "  [WARN] yacd 胶囊注入跳过（面板缺失或格式不匹配）"; fi
if ( cd "$BASE" && "$PY" patch_guard.py ); then :; else echo "  [WARN] guard 心跳补丁跳过（guard.sh 缺少 COOLDOWN 标记）"; fi
# LuCI 无线视图兼容自愈脚本：guard.sh 每 2 分钟调用，修复压缩视图无法插入补丁的循环。
# 随 GUARD 同目录安装（离线测试中 GUARD 被重定向到临时目录，不触碰系统路径）。
GDIR=$(dirname "$GUARD")
if [ -f "$ROOT/scripts/luci-compat.sh" ]; then
    mkdir -p "$GDIR"
    [ -f "$GDIR/luci-compat.sh" ] && cp -p "$GDIR/luci-compat.sh" "$BK/luci-compat.sh"
    cp "$ROOT/scripts/luci-compat.sh" "$GDIR/luci-compat.sh"; chmod 755 "$GDIR/luci-compat.sh"
    echo "  luci-compat.sh -> $GDIR/luci-compat.sh"
else
    echo "  [WARN] scripts/luci-compat.sh 缺失，跳过（不影响核心部署）"
fi
# 心跳戳使用 env.conf 中的路径
HB=${HB:-/tmp/.momo_guard_heartbeat}
date +%s > "$HB"

# --- 5. cron 注册（只替换本项目的行，其他任务不动）---
echo "=== cron"
CRON_BAK="$BK/crontab"
GUARD_MIN=${GUARD_CRON_MIN:-${MOMO_GUARD_CRON_MIN:-}}
crontab -l > /tmp/momo-cron.new 2>/dev/null || : > /tmp/momo-cron.new
# 先移除旧的状态采样行；guard 行默认保留，避免删掉插件自愈调度
grep -v -F "$BASE/status.py" /tmp/momo-cron.new > /tmp/momo-cron.new2 || true
if [ -n "$GUARD_MIN" ]; then
    # 显式指定巡检间隔：重写 guard 行，避免多条并存
    grep -v -F "$GUARD" /tmp/momo-cron.new2 > /tmp/momo-cron.new3 || true
    mv /tmp/momo-cron.new3 /tmp/momo-cron.new2
    printf '*/%s * * * * %s\n' "$GUARD_MIN" "$GUARD" >> /tmp/momo-cron.new2
elif ! grep -q -F "$GUARD" /tmp/momo-cron.new2; then
    # 原 crontab 没有 guard 行时补默认 2 分钟，心跳/自愈不能停
    printf '*/2 * * * * %s\n' "$GUARD" >> /tmp/momo-cron.new2
fi
printf '*/%s * * * * %s %s/status.py >/dev/null 2>&1\n' "${MOMO_STATUS_CRON_MIN:-1}" "$PY" "$BASE" >> /tmp/momo-cron.new2
crontab /tmp/momo-cron.new2
rm -f /tmp/momo-cron.new /tmp/momo-cron.new2

# --- 6. 重启 rpcd + 首次状态采样 ---
echo "=== rpcd + first status sample"
/etc/init.d/rpcd restart >/dev/null 2>&1 || true
"$PY" "$BASE/status.py" || true

echo
echo "=== DONE ==="
echo "backup: $BK"
echo "status page: http://<router>$STATUS_URL"
echo "next: sh bin/verify.sh && sh bin/healthcheck.sh"
