#!/bin/bash
# Manual rebuild trigger from LuCI. Mirrors watch.sh start_build but does not
# touch LAST_SIG, so the watcher will not treat this as a subscription refresh.
set -u
_ADAPT="$(dirname "$0")/../lib/adapt.sh"; [ -f "$_ADAPT" ] || _ADAPT="$(dirname "$0")/adapt.sh"
. "$_ADAPT" || { echo "adapt layer missing" >&2; exit 1; }
PIDFILE=$BUILD_PIDFILE
LOG=$LOG_DIR/watch-$(date +%Y%m%d).log
mkdir -p "$LOG_DIR"

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

exec 9>"$BASE/manual_build.lock"
if ! flock -w 5 9; then
	echo "ERROR another_manual_trigger_active"
	exit 0
fi

# Refuse to start a second rebuild while one is still alive.
if [ -f "$PIDFILE" ]; then
	p=$(cat "$PIDFILE" 2>/dev/null)
	if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
		echo "ALREADY pid=$p"
		exit 0
	fi
fi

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

SECRET=$(uci -q get "$UCI_SECRET")
wait_ready() {
	local i=0
	while [ "$i" -lt 60 ]; do
		if ip route 2>/dev/null | grep -q '^default' \
			&& [ -n "$(sb_pids)" ] \
			&& curl -s -m 2 -o /dev/null -H "Authorization: Bearer $SECRET" "http://$API_HOST:$API_PORT/version"; then
			return 0
		fi
		i=$((i + 1))
		sleep 5
	done
	return 1
}

if ! wait_ready; then
	echo "ERROR network_or_core_not_ready"
	exit 0
fi

setsid bash -c '
	BASE="$1"; LOG="$2"
	lf() { printf "[%s] %s\n" "$(date "+%F %T")" "$*" >> "$LOG"; }
	okrun=0
	for attempt in 1 2 3; do
		lf "manual pipeline attempt $attempt"
		if bash "$BASE/update_sub.sh" --assume-updated >> "$LOG" 2>&1; then
			okrun=1; break
		else
			rc=$?
			lf "manual pipeline attempt $attempt failed rc=$rc"
		fi
		[ "$attempt" -lt 3 ] && sleep 180
	done
	printf "%s %s\n" "$(date "+%F %T")" "$([ "$okrun" = "1" ] && echo ok || echo failed)" > "$BASE/last_run"
	lf "manual pipeline result: $([ "$okrun" = "1" ] && echo ok || echo "FAILED (rolled back to previous profile)")"
' _ "$BASE" "$LOG" >/dev/null 2>&1 < /dev/null &

p=$!
printf '%s\n' "$p" > "$PIDFILE"
log "manual rebuild triggered pid=$p"
python3 "$BASE/status.py" >/dev/null 2>&1 || true
echo "OK pid=$p"
