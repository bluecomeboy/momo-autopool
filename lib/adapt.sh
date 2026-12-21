#!/bin/sh
# Shell adapter bootstrap for momo-autopool.
# Source this at the top of any script to load config/env.conf.
# Works in both bash and POSIX sh (no BASH_SOURCE dependency).
#
#   . "$(dirname "$0")/../lib/adapt.sh"   # source tree
#   . "$(dirname "$0")/adapt.sh"          # installed next to scripts
#
# Resolution order: $MOMO_ENV_CONF -> <scriptdir>/env.conf ->
#   <scriptdir>/../config/env.conf -> <scriptdir>/../env.conf ->
#   /etc/momo/auto/env.conf

_MOMO_HERE=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
MOMO_ENV_LOADED=''
for _momoconf in \
    "${MOMO_ENV_CONF:-}" \
    "$_MOMO_HERE/env.conf" \
    "$_MOMO_HERE/../config/env.conf" \
    "$_MOMO_HERE/../env.conf" \
    /etc/momo/auto/env.conf
do
    if [ -n "$_momoconf" ] && [ -f "$_momoconf" ]; then
        . "$_momoconf"
        MOMO_ENV_LOADED="$_momoconf"
        break
    fi
done
unset _momoconf _MOMO_HERE

# Fallbacks in case no env.conf was found (keeps scripts runnable in-place).
BASE=${BASE:-/etc/momo/auto}
SUBDIR=${SUBDIR:-/etc/momo/subscriptions}
UI=${UI:-/etc/momo/ui}
PY=${PY:-python3}
API_PORT=${API_PORT:-9090}
MIXED_PORT=${MIXED_PORT:-7891}
MEM_MIN_KB=${MEM_MIN_KB:-45000}
MIN_POOL=${MIN_POOL:-6}
RETRIES=${RETRIES:-3}
RETRY_SLEEP=${RETRY_SLEEP:-180}
REVIVE_EVERY=${REVIVE_EVERY:-7}
LOG_KEEP=${LOG_KEEP:-14}
COMPAT_KEEP=${COMPAT_KEEP:-60}
LOG_DIR=${LOG_DIR:-$BASE/logs}
PIDFILE=${PIDFILE:-$BASE/watch.pid}
BUILD_PIDFILE=${BUILD_PIDFILE:-$BASE/build.pid}
LAST_RUN=${LAST_RUN:-$BASE/last_run}
STATE=${STATE:-$BASE/state.sh}
STATUS_JSON=${STATUS_JSON:-$UI/status.json}
PG_HB=${HB:-/tmp/.momo_guard_heartbeat}
