#!/bin/bash
# momo 自检：单实例断言 + FATAL + API + AUTO/UDP 状态，快检默认不碰节点实测。
# usage: ./doctor.sh [--deep]    --deep 额外跑 YouTube 代理实测
_ADAPT="$(dirname "$0")/../lib/adapt.sh"; [ -f "$_ADAPT" ] || _ADAPT="$(dirname "$0")/adapt.sh"
. "$_ADAPT" || { echo "adapt layer missing" >&2; exit 1; }
cd "$BASE" || exit 1
SECRET=$(uci -q get "$UCI_SECRET")

# 精确定位 sing-box 主进程（不用 pidof/ps|grep，避免包装进程误判）
sb_pids() {
	local p exe out=""
	for p in /proc/[0-9]*; do
		exe=$(readlink "$p/exe" 2>/dev/null) || continue
		exe=${exe%' (deleted)'}   # 升级覆盖二进制后旧进程 exe 会带此后缀，剥掉再匹配
		case "$exe" in
			/usr/bin/sing-box|*/sing-box) out="$out ${p##*/}" ;;
		esac
	done
	printf '%s' "${out# }"
}

RC=0
say() { printf '%-26s %s\n' "$1" "$2"; }
bad() { say "$1" "$2"; RC=1; }
ok() { say "$1" "$2"; }

echo "=== momo doctor $(date '+%F %T') ==="

# 1) 单实例断言（核心：双实例会抢 cache.db → FATAL）
PIDS=$(sb_pids)
N=$(printf '%s' "$PIDS" | tr ' ' '\n' | grep -c . )
case "$N" in
	1) ok "sing-box instances" "OK ($PIDS)" ;;
	0) bad "sing-box instances" "NONE running" ;;
	*) bad "sing-box instances" "MULTIPLE ($PIDS) - cache.db race risk" ;;
esac

# 2) FATAL / cache-file 日志（logread 为自启动累积日志，历史项不代表当前故障）
F=$(logread 2>/dev/null | grep -c FATAL)
if [ "$F" -eq 0 ]; then
	ok "FATAL in log" "0"
elif [ "$N" -eq 1 ]; then
	ok "FATAL in log (historic)" "$F - single instance healthy, older startup errors"
else
	bad "FATAL in log" "$F - instances abnormal ($N), possible active failure"
fi

# 3) procd 服务状态
ST=$("$INIT" status 2>/dev/null | head -1)
case "$ST" in
	*"not running"*|inactive|failed|'') bad "procd service" "$ST" ;;
	running|active|*running*) ok "procd service" "$ST" ;;
	*) bad "procd service" "$ST" ;;
esac

# 4) watcher 本体
WP=$(cat "$BASE/watch.pid" 2>/dev/null)
if [ -n "$WP" ] && kill -0 "$WP" 2>/dev/null; then
	ok "watcher daemon" "alive (pid $WP)"
else
	bad "watcher daemon" "not alive"
fi

# 5) Clash API
if curl -s -m 3 -o /dev/null -H "Authorization: Bearer $SECRET" "http://$API_HOST:$API_PORT/version"; then
	ok "Clash API :9090" "reachable"
else
	bad "Clash API :9090" "unreachable"
fi

# 6) 运行配置 urltest URL（AUTO/UDP 应为 gstatic generate_204，非 YouTube）
URLS=$(RUN_CONFIG="$RUN_CONFIG" python3 - <<'PY' 2>/dev/null
import json, os
d=json.load(open(os.environ['RUN_CONFIG'],encoding='utf-8'))
print('|'.join('%s=%s' % (o.get('tag'), o.get('url')) for o in d.get('outbounds',[]) if o.get('type')=='urltest'))
PY
)
case "$URLS" in
	*generate_204*) ok "urltest url" "$URLS" ;;
	*) bad "urltest url" "$URLS (expected gstatic/generate_204)" ;;
esac

# 7) 配置漂移（项目捆绑源码 SRC_DIR 与线上脚本 md5 对比，可选）
# SRC_DIR 由 env.conf 的 MOMO_SRC_DIR 指定；未设置时跳过该项。
SRC_DIR=${SRC_DIR:-}
if [ -n "$SRC_DIR" ] && [ -d "$SRC_DIR" ]; then
	DRIFT=""
	for f in update_sub.sh gen.py watch.sh yt_real.py pool_policy.json; do
		_s="$SRC_DIR/core/$f"; [ -f "$_s" ] || _s="$SRC_DIR/$f"
		[ -f "$_s" ] && [ -f "$BASE/$f" ] || continue
		a=$(md5sum "$_s" | awk '{print $1}')
		b=$(md5sum "$BASE/$f" | awk '{print $1}')
		[ "$a" = "$b" ] || DRIFT="$DRIFT $f"
	done
	[ -z "$DRIFT" ] && ok "config drift" "none" || bad "config drift" "diff:$DRIFT"
fi

# 8) 深检：YouTube 走代理实测
if [ "${1:-}" = "--deep" ]; then
	R=$(curl -s -o /dev/null -m 25 -x "http://$API_HOST:$MIXED_PORT" -w '%{http_code} %{time_total}s' https://www.youtube.com/ 2>&1)
	case "$R" in
		200*) ok "YouTube via proxy" "$R" ;;
		*) bad "YouTube via proxy" "$R" ;;
	esac
fi

echo "=== result: $([ "$RC" -eq 0 ] && echo OK || echo FAIL) ==="
exit "$RC"
