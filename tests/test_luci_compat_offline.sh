#!/bin/sh
# Offline regression for scripts/luci-compat.sh — no router required.
# Covers the minified single-line wireless.js that broke the old line-anchored
# insertion and caused a self-heal loop every 2 minutes.

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d 2>/dev/null || echo "/tmp/luci-compat-test.$$")
mkdir -p "$TMP/views" "$TMP/bak"
cleanup() {
    rm -f "$TMP/views/wireless.js" "$TMP/views/60_wifi.js" \
          "$TMP/bak/wireless.js.prepatch" "$TMP/bak/60_wifi.js.prepatch" \
          "$TMP/guard.log" 2>/dev/null
    rmdir "$TMP/views" "$TMP/bak" "$TMP" 2>/dev/null
}
trap cleanup EXIT INT TERM

SCRIPT="$ROOT/scripts/luci-compat.sh"
LOG="$TMP/guard.log"
V1="$TMP/views/wireless.js"
V2="$TMP/views/60_wifi.js"

PASS=0
FAIL=0
ok()  { printf '  [PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf '  [FAIL] %s :: %s\n' "$1" "$2"; FAIL=$((FAIL + 1)); }

MINIFIED="'use strict';'require view';'require rpc';const x=network.getWifiRuntimeIfnames();"

export LUCICOMPAT_VIEWS="$V1 $V2"
export LUCICOMPAT_LOG="$LOG"
export LUCICOMPAT_BAKDIR="$TMP/bak"

printf '%s\n' "$MINIFIED" > "$V1"
printf '%s\n' "'use strict';" "'require view';" "'require rpc';" \
    "function getWifiRuntimeIfnamesCompat(){}" \
    "const y=getWifiRuntimeIfnamesCompat();" > "$V2"
V2_MD5=$(md5sum "$V2" | cut -d' ' -f1)

echo "=== luci-compat offline ==="

sh "$SCRIPT" >/dev/null 2>&1

[ "$(grep -c 'getWifiRuntimeIfnamesCompat' "$V1")" -ge 1 ] \
    && ok "minified view patched" || bad "minified view patched" "no compat function"
[ "$(grep -c 'network.getWifiRuntimeIfnames(' "$V1")" -eq 0 ] \
    && ok "broken call replaced" || bad "broken call replaced" "call still present"
[ "$(md5sum "$V2" | cut -d' ' -f1)" = "$V2_MD5" ] \
    && ok "already-patched view untouched" || bad "already-patched view untouched" "file changed"
grep -q 'no require line' "$LOG" 2>/dev/null \
    && bad "no line-anchor failure" "loop message present" || ok "no line-anchor failure"
grep -q 'network.getWifiRuntimeIfnames(' "$TMP/bak/wireless.js.prepatch" 2>/dev/null \
    && ok "prepatch backup retained" || bad "prepatch backup retained" "backup missing"

LOG_LINES=$(wc -l < "$LOG" 2>/dev/null || echo 0)
sh "$SCRIPT" >/dev/null 2>&1
LOG_LINES2=$(wc -l < "$LOG" 2>/dev/null || echo 0)
[ "$LOG_LINES" = "$LOG_LINES2" ] \
    && ok "second run idempotent (no log writes)" || bad "second run idempotent" "$LOG_LINES -> $LOG_LINES2"

printf '%s\n' "$MINIFIED" > "$V1"
: > "$LOG"
sh "$SCRIPT" >/dev/null 2>&1
[ "$(grep -c 'getWifiRuntimeIfnamesCompat' "$V1")" -ge 1 ] \
    && ok "re-patch after simulated opkg overwrite" || bad "re-patch after overwrite" "not patched"
grep -q 'compat appended at EOF' "$LOG" 2>/dev/null \
    && ok "re-patch logged" || bad "re-patch logged" "no log entry"

printf '%s\n' "--- summary: PASS=$PASS FAIL=$FAIL ---"
[ "$FAIL" -eq 0 ]
