#!/bin/sh
# Async trigger for safe_restart.sh, invoked from LuCI via rpcd.
# Preconditions: no deploy lock, no active rebuild. Starts safe_restart.sh in
# its own session and returns immediately (the restart itself takes ~60s).
set -u
BASE=/etc/momo/auto
SR="$BASE/safe_restart.sh"
LOCK=/tmp/.momo_deploy_lock
TRIG_LOCK="$BASE/safe_restart.trigger.lock"

# single trigger: flock if available, else best-effort pidfile
if command -v flock >/dev/null 2>&1; then
	exec 9>"$TRIG_LOCK"
	flock -n 9 || { echo "ALREADY another restart being triggered"; exit 0; }
fi

[ -f "$SR" ] || { echo "ERROR safe_restart.sh missing: $SR"; exit 2; }

# refuse to stack on an in-flight deploy or rebuild
if [ -f "$LOCK" ]; then
	echo "BUSY deploy in progress (deploy lock present)"
	exit 0
fi
p=$(cat "$BASE/build.pid" 2>/dev/null || true)
if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
	echo "BUSY rebuild in progress (pid $p)"
	exit 0
fi

setsid /bin/sh "$SR" >/tmp/safe_restart.log 2>&1 < /dev/null &
pid=$!
printf '%s\n' "$pid" > /tmp/.momo_safe_restart.pid
sleep 2
if kill -0 "$pid" 2>/dev/null; then
	echo "OK pid=$pid (async, ~60s)"
else
	echo "WARN pid=$pid exited immediately; see /tmp/safe_restart.log"
fi
