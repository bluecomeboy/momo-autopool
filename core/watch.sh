#!/bin/bash
# 路由器守望者：面板点"更新"成功后自动重建 AUTO 池（无需 PC 常开）
# 触发条件：任一订阅文件 md5 或 UCI update/success 变化，且至少一个订阅 success=1
# 术语统一："守护进程在跑"仅指 watcher 本体存活（watch.pid / flock 单实例这一层）；
#           update_sub.sh 是一轮重建任务，不称作守护进程。
# 抢占式重建：watcher 在运行期间若检测到新签名（用户再次点更新），终止上一轮
#             重建任务、回滚到上一稳定版，然后用最新订阅重跑；重建任务在独立
#             进程组后台运行，watcher 主循环持续轮询签名。
# Load adaptation layer (paths/ports/thresholds from config/env.conf).
_ADAPT="$(dirname "$0")/../lib/adapt.sh"; [ -f "$_ADAPT" ] || _ADAPT="$(dirname "$0")/adapt.sh"
. "$_ADAPT" || { echo "adapt layer missing" >&2; exit 1; }
cd "$BASE" || exit 1
mkdir -p "$LOG_DIR"

LOG=$LOG_DIR/watch-$(date +%Y%m%d).log

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

# 精确定位 sing-box 主进程：只读 /proc/*/exe，避免 pidof/ps|grep 误伤包装进程。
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
kill_singbox() {
	local x
	for x in $(sb_pids); do kill -9 "$x" 2>/dev/null || true; done
}

# 单实例（只保护 watcher 自身，guard 自愈不会重复拉起）
exec 9>"$BASE/watch.lock"
if ! flock -w 30 9; then
	log "另一 watcher 守护进程已在运行（单实例锁占用），本次退出"
	sleep 30
	exit 0
fi

LAST_SIG=""
[ -f "$STATE" ] && . "$STATE"

save_state() {
	printf 'LAST_SIG=%q\n' "$LAST_SIG" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
}

sub_sig() {
	{ for f in "$SUBDIR"/*.json; do md5sum "$f"; done
	  uci show "$UCI_SUBS" | grep -E '@subscription\[[0-9]+\]\.(update|success)=' | sort; } \
	| md5sum | awk '{print $1}'
}

wait_ready() {
	local i=0
	while [ "$i" -lt 60 ]; do
		if ip route 2>/dev/null | grep -q '^default' \
			&& [ -n "$(sb_pids)" ] \
			&& curl -s -m 2 -o /dev/null -H "Authorization: Bearer $(uci -q get "$UCI_SECRET")" "http://$API_HOST:$API_PORT/version"; then
			return 0
		fi
		i=$((i + 1))
		sleep 5
	done
	return 1
}

prune() {
	find "$LOG_DIR" -name '*.log' -mtime +"$LOG_KEEP" -delete 2>/dev/null || true
}

# "守护进程在跑"状态判定专指 watcher 本体（watch.pid 存活）
watcher_alive() {
	local p
	[ -f "$PIDFILE" ] || return 1
	p=$(cat "$PIDFILE" 2>/dev/null)
	[ -n "$p" ] && kill -0 "$p" 2>/dev/null
}

# 重建任务进程是否仍存活（≠ 守护进程本身）
build_alive() {
	local p
	[ -f "$BUILD_PIDFILE" ] || return 1
	p=$(cat "$BUILD_PIDFILE" 2>/dev/null)
	[ -n "$p" ] && kill -0 "$p" 2>/dev/null
}

# 抢占：终止旧构建并回滚到最后一个成功部署的稳定配置
stop_build() {
	local p i=0
	[ -f "$BUILD_PIDFILE" ] || return 0
	p=$(cat "$BUILD_PIDFILE" 2>/dev/null)
	rm -f "$BUILD_PIDFILE"
	[ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 0
	log "preempt: terminating previous rebuild task pid=$p (watcher itself stays alive)"
	# 整组 TERM：update_sub.sh 及其 python/curl 子进程一起停
	kill -TERM -"$p" 2>/dev/null || kill -TERM "$p" 2>/dev/null || true
	while kill -0 "$p" 2>/dev/null && [ "$i" -lt 45 ]; do
		sleep 1; i=$((i+1))
	done
	if kill -0 "$p" 2>/dev/null; then
		log "preempt: pid=$p alive after ${i}s, KILL group"
		kill -KILL -"$p" 2>/dev/null || kill -KILL "$p" 2>/dev/null || true
		sleep 2
	fi
	# 关键：SIGTERM 下 update_sub.sh 的 EXIT trap 捕获 rc=0，不会自行回滚。
	# profile.current.json 只在最终部署成功后写入，回滚到它幂等且安全。
	log "preempt: restoring last stable profile"
	touch "$DEPLOY_LOCK"
	[ -f "$BASE/profile.current.json" ] && cp "$BASE/profile.current.json" "$PROFILE"
	"$INIT" stop >/dev/null 2>&1 || true
	sleep 3
	kill_singbox
	sleep 2
	"$INIT" start >/dev/null 2>&1 || true
	sleep 8
	rm -f "$DEPLOY_LOCK"
	log "preempt: restored, sing-box PID=$(sb_pids)"
}

# 后台启动一次构建（独立进程组）；结果写入 last_run 与日志
start_build() {
	setsid bash -c '
		BASE="$1"; LOG="$2"
		lf() { printf "[%s] %s\n" "$(date "+%F %T")" "$*" >> "$LOG"; }
		okrun=0
		for attempt in 1 2 3; do
			lf "pipeline attempt $attempt"
			if bash "$BASE/update_sub.sh" --assume-updated >> "$LOG" 2>&1; then
				okrun=1; break
			else
				rc=$?
				lf "pipeline attempt $attempt failed rc=$rc"
			fi
			[ "$attempt" -lt 3 ] && sleep 180
		done
		printf "%s %s\n" "$(date "+%F %T")" "$([ "$okrun" = "1" ] && echo ok || echo failed)" > "$BASE/last_run"
		lf "pipeline result: $([ "$okrun" = "1" ] && echo ok || echo "FAILED (rolled back to previous profile)")"
	' _ "$BASE" "$LOG" >/dev/null 2>&1 < /dev/null &
	local p=$!
	printf '%s\n' "$p" > "$BUILD_PIDFILE"
	log "pipeline started pid=$p (async, preemptable)"
}

printf '%s\n' "$$" > "$PIDFILE"
trap 'rm -f "$PIDFILE"' EXIT
log "watcher daemon start (pid $$) [preemptive rebuild]"

# 清理上次 watcher 重启遗留的陈旧 build.pid
if [ -f "$BUILD_PIDFILE" ]; then
	bp=$(cat "$BUILD_PIDFILE" 2>/dev/null)
	[ -z "$bp" ] || kill -0 "$bp" 2>/dev/null || rm -f "$BUILD_PIDFILE"
fi

if [ -z "$LAST_SIG" ]; then
	LAST_SIG=$(sub_sig)
	save_state
	log "seed baseline sig=$LAST_SIG"
fi

while :; do
	sig=$(sub_sig)
	okn=$(uci show momo | grep -cE "^momo\.@subscription\[[0-9]+\]\.success='1'")

	if [ -n "$sig" ] && [ "$sig" != "$LAST_SIG" ] && [ "$okn" -ge 1 ]; then
		log "detected refresh sig=$sig (prev $LAST_SIG)"
		sleep 5
		sigb=$(sub_sig)
		if [ "$sigb" != "$sig" ]; then
			log "subscription signature still changing, retry next tick"
			sleep 25
			continue
		fi
		# "守护进程在跑"= watcher 本体存活；在此状态下重新跑一轮重建
		if watcher_alive; then
			log "watcher 守护进程在运行，重新跑一轮重建（sig=$sig）"
			# 若上一轮"重建任务"仍在跑，先终止它（重建任务 ≠ 守护进程本身）
			if build_alive; then
				stop_build
			fi
		fi
		if ! wait_ready; then
			log "network/core not ready, retry next tick"
			sleep 25
			continue
		fi
		# 先记账再跑：即使失败也不重复触发同一个签名
		LAST_SIG="$sig"
		save_state
		start_build
	fi

	prune
	sleep 15
done
