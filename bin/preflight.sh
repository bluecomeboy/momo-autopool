#!/bin/sh
# 部署前环境与兼容性探测（只读，不改动任何文件）。
# 在目标路由上运行： sh preflight.sh [env.conf 路径] [--bootstrap]
#   --bootstrap  全新路由首次部署：把「需先由 momo 插件配置/刷新订阅」的项
#                降级为 WARN（订阅文件、API secret、profile、rules、guard、UI），
#                只保留真正的致命项（命令缺失、架构、sing-box/init 缺失）。
#                常规模式行为不变。等价环境变量：DEPLOY_BOOTSTRAP=1（canonical），
#                MOMO_BOOTSTRAP=1 作为旧别名继续兼容。
# 逐项检查依赖命令、路径、架构、内存、插件状态，输出 PASS/WARN/FAIL。
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"   # 统一默认参数；env.conf 随后覆盖
CONF=${1:-"$ROOT/config/env.conf"}
BOOTSTRAP=0
[ "${2:-}" = "--bootstrap" ] && BOOTSTRAP=1
if [ -f "$CONF" ]; then
    . "$CONF"
    echo "[conf] loaded: $CONF"
else
    echo "[conf] NOT found: $CONF (using built-in defaults)"
fi
# DEPLOY_BOOTSTRAP 为统一命名（env.conf 中 MOMO_DEPLOY_BOOTSTRAP 的短名）；
# MOMO_BOOTSTRAP 为旧别名，保留兼容。必须在 source env.conf 之后判定。
[ "${DEPLOY_BOOTSTRAP:-0}" = 1 ] && BOOTSTRAP=1
[ "${MOMO_BOOTSTRAP:-0}" = 1 ] && BOOTSTRAP=1

BASE=${BASE:-/etc/momo/auto}
SUBDIR=${SUBDIR:-/etc/momo/subscriptions}
PROFILE=${PROFILE:-/etc/momo/profiles/momo-singbox.json}
UI=${UI:-/etc/momo/ui}
GUARD=${GUARD:-/etc/momo/scripts/guard.sh}
INIT=${INIT:-/etc/init.d/momo}
RULES=${RULES:-/etc/momo/rules}
PY=${PY:-python3}
SINGBOX_BIN=${SINGBOX_BIN:-/usr/bin/sing-box}
API_PORT=${API_PORT:-9090}
MIXED_PORT=${MIXED_PORT:-7891}
UCI_SECRET=${UCI_SECRET:-momo.mixin.external_control_api_secret}

PASS=0; WARN=0; FAIL=0
ok(){ printf '  [PASS] %-34s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
wn(){ printf '  [WARN] %-34s %s\n' "$1" "$2"; WARN=$((WARN+1)); }
bad(){ printf '  [FAIL] %-34s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }
chkcmd(){ command -v "$1" >/dev/null 2>&1 && ok "cmd:$1" "$(command -v "$1")" || bad "cmd:$1" "missing"; }
chkfile(){ [ -e "$2" ] && ok "$1" "$2" || bad "$1" "$2 (missing)"; }
chkdir(){ [ -d "$2" ] && ok "$1" "$2" || bad "$1" "$2 (missing)"; }
# setup 类项：全新路由上由 momo 插件/用户预配置后才具备；bootstrap 下降级 WARN
setupfile(){ [ -e "$2" ] && ok "$1" "$2" || { [ "$BOOTSTRAP" = 1 ] && wn "$1" "$2 (bootstrap: deferred)" || bad "$1" "$2 (missing)"; }; }
setupdir(){ [ -d "$2" ] && ok "$1" "$2" || { [ "$BOOTSTRAP" = 1 ] && wn "$1" "$2 (bootstrap: deferred)" || bad "$1" "$2 (missing)"; }; }

echo "=== momo-autopool preflight $(date '+%F %T') ==="
echo "--- OS / arch ---"
[ -f /etc/os-release ] && . /etc/os-release 2>/dev/null || true
printf '  OS: %s\n' "${OPENWRT_RELEASE:-${PRETTY_NAME:-unknown}}"
printf '  arch: %s\n' "$(uname -m)"
case "$(uname -m)" in
    mips*|aarch64*|x86_64|arm*) ok "arch supported" "$(uname -m)" ;;
    *) wn "arch untested" "$(uname -m) (逻辑与架构无关，但 sing-box 需可用)" ;;
esac
printf '  uptime: %s\n' "$(uptime 2>/dev/null || echo n/a)"

echo "--- commands ---"
for c in "$PY" uci ubus curl ip awk sed grep md5sum flock setsid logread crontab; do chkcmd "$c"; done

echo "--- python modules ---"
"$PY" - <<'PY' 2>/dev/null && ok "python yamlmini import" "ok" || wn "python yamlmini import" "not importable now (installed by core/yamlmini.py)"
import yamlmini
PY

echo "--- dependencies (plugin-provided) ---"
# sing-box / init / secret 属致命项：--install-deps 负责补齐，装后复查仍 FAIL 才中止
chkfile "sing-box binary" "$SINGBOX_BIN"
chkfile "momo init script" "$INIT"
chkcmd "sing-box" # PATH version used by update_sub.sh check
setupfile "api secret uci key" "${UCI_CONF:-/etc/config/momo}"
SECRET=$(uci -q get "$UCI_SECRET" 2>/dev/null || true)
if [ -n "$SECRET" ]; then ok "api secret readable" "len=${#SECRET}"
elif [ "$BOOTSTRAP" = 1 ]; then wn "api secret readable" "empty (bootstrap: 部署后在 LuCI 配置)"
else bad "api secret readable" "empty (check $UCI_SECRET)"; fi

echo "--- paths ---"
setupdir "BASE" "$BASE"
setupdir "subscription dir" "$SUBDIR"
nsub=$(find "$SUBDIR" -name '*.json' 2>/dev/null | wc -l)
if [ "$nsub" -gt 0 ]; then ok "subscription files" "$nsub *.json"
elif [ "$BOOTSTRAP" = 1 ]; then wn "subscription files" "none yet (bootstrap: 部署后请先在 LuCI 刷新订阅)"
else bad "subscription files" "none in $SUBDIR"; fi
setupfile "current profile" "$PROFILE"
setupdir "rules dir" "$RULES"
[ -f "$RULES/geosite-cn.srs" ] && ok "geosite-cn.srs" "present" || wn "geosite-cn.srs" "missing (momo 插件通常自带)"
setupfile "guard script" "$GUARD"
setupdir "UI dir" "$UI"
[ -f "$UI/index.html" ] && ok "yacd index.html" "present" || wn "yacd index.html" "missing (外部面板未装)"
chkcmd "rpcd"

echo "--- services ---"
"$INIT" status >/dev/null 2>&1 && ok "momo service" "responding" || wn "momo service" "not running (部署后可启动)"
curl -s -m 2 -o /dev/null "http://127.0.0.1:$API_PORT/version" -H "Authorization: Bearer $SECRET" \
    && ok "Clash API :$API_PORT" "reachable" || wn "Clash API :$API_PORT" "not reachable now"

echo "--- memory ---"
mem=$(awk '/MemAvailable/{print $2}' /proc/meminfo)
MEM_MIN_KB=${MEM_MIN_KB:-45000}
[ "${mem:-0}" -ge "$MEM_MIN_KB" ] && ok "MemAvailable" "${mem}kB >= ${MEM_MIN_KB}kB" || wn "MemAvailable" "${mem}kB < ${MEM_MIN_KB}kB (重建会暂缓)"

echo "--- summary ---"
echo "  PASS=$PASS WARN=$WARN FAIL=$FAIL"
if [ "$FAIL" -gt 0 ]; then
    echo "  结论：存在 FAIL，先补齐依赖再部署。"
    exit 1
fi
echo "  结论：依赖齐备，可继续 sh bin/install.sh"
exit 0
