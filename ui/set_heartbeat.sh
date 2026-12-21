#!/bin/sh
# momo heartbeat settings: stale threshold (sec) + guard cron interval (min)
# usage: sh set_heartbeat.sh <stale_sec> <cron_min>
_ADAPT="$(dirname "$0")/../lib/adapt.sh"; [ -f "$_ADAPT" ] || _ADAPT="$(dirname "$0")/adapt.sh"
. "$_ADAPT" || { echo "adapt layer missing" >&2; exit 1; }
STALE="$1"
CRON="$2"

case "$STALE" in
    ''|*[!0-9]*) echo "ERROR: stale must be an integer"; exit 1 ;;
esac
case "$CRON" in
    ''|*[!0-9]*) echo "ERROR: cron must be an integer"; exit 1 ;;
esac
if [ "$STALE" -lt 60 ] || [ "$STALE" -gt 3600 ]; then
    echo "ERROR: stale range is 60-3600 seconds"; exit 1
fi
if [ "$CRON" -lt 1 ] || [ "$CRON" -gt 60 ]; then
    echo "ERROR: cron range is 1-60 minutes"; exit 1
fi

CFG=$SETTINGS
TMP="$CFG.tmp"
printf '{"guard_stale_sec":%s,"guard_cron_min":%s}\n' "$STALE" "$CRON" > "$TMP"
mv "$TMP" "$CFG" || { echo "ERROR: cannot write settings"; exit 1; }

TS=$(date +%Y%m%d-%H%M%S)
crontab -l > "$BASE/crontab.heartbeat-$TS.bak" 2>/dev/null || : true
crontab -l > /tmp/momo-hb-cron.old 2>/dev/null || true
awk -v gpath="$GUARD" -v newline="*/$CRON * * * * $GUARD" '
    index($0, gpath) > 0 { next }
    { print }
    END { print newline }
' /tmp/momo-hb-cron.old > /tmp/momo-hb-cron.new
crontab /tmp/momo-hb-cron.new || { echo "ERROR: cannot update crontab"; exit 1; }

"$PY" "$BASE/status.py" >/dev/null 2>&1 || true

echo "OK stale=${STALE}s cron=${CRON}m"
