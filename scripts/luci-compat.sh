#!/bin/sh
# LuCI wireless view compat self-heal for getWifiRuntimeIfnames
# Called by /etc/momo/scripts/guard.sh every 2 minutes. Idempotent: does no
# writes at all while the patch is present.
#
# Why: luci-base 27.285 has no getWifiRuntimeIfnames(), but luci-mod-network
# 27.313 and luci-mod-status 27.320 call it from their views. We replace the
# call sites with a local compat function built on network.wireless/status.
# An opkg upgrade or sysupgrade can overwrite those two view files and bring
# back "network.getWifiRuntimeIfnames is not a function"; this re-applies it.
#
# Override the view list with LUCICOMPAT_VIEWS for dry-run / drill purposes.
# LUCICOMPAT_LOG / LUCICOMPAT_BAKDIR are overridable for offline tests.

LOG=${LUCICOMPAT_LOG:-/var/log/momo/guard.log}
mkdir -p "$(dirname "$LOG")" 2>/dev/null
VIEWS="${LUCICOMPAT_VIEWS:-/www/luci-static/resources/view/network/wireless.js /www/luci-static/resources/view/status/include/60_wifi.js}"
BAKDIR=${LUCICOMPAT_BAKDIR:-/etc/momo/compat}
COMPAT='function getWifiRuntimeIfnamesCompat(){const call=rpc.declare({object:"network.wireless",method:"status",expect:{"":{}}});return call().then(function(r){const n=[];for(const k in r){const d=r[k];if(!d||!d.interfaces)continue;for(const x of d.interfaces){const f=x&&x.ifname;if(f&&n.indexOf(f)<0)n.push(f)}}return n})}'

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [luci-compat] $*" >> "$LOG"; }

for f in $VIEWS; do
    [ -f "$f" ] || { log "missing $f"; continue; }

    # Already patched: nothing to do (this is the normal every-2-minutes path).
    grep -q "function getWifiRuntimeIfnamesCompat" "$f" && continue

    # No broken call: leave the file alone, e.g. a newer luci-base added the API.
    grep -q "network.getWifiRuntimeIfnames(" "$f" || continue

    mkdir -p "$BAKDIR" 2>/dev/null
    BAK="$BAKDIR/$(basename "$f").prepatch"
    if [ ! -f "$BAK" ]; then
        cp "$f" "$BAK" 2>/dev/null || { log "backup failed: $f, skip"; continue; }
    fi

    sed -i 's/network\.getWifiRuntimeIfnames(/getWifiRuntimeIfnamesCompat(/g' "$f" || {
        log "sed failed: $f"; cp "$BAK" "$f" 2>/dev/null; continue;
    }

    # Append the compat function at EOF. JS function declarations are hoisted,
    # so call sites earlier in the file resolve it even when the view is
    # minified into a single line (no standalone 'require' line to anchor to).
    printf '\n%s\n' "$COMPAT" >> "$f" || {
        log "append failed: $f, restoring backup"; cp "$BAK" "$f" 2>/dev/null; continue;
    }

    if grep -q "function getWifiRuntimeIfnamesCompat" "$f" && ! grep -q "network.getWifiRuntimeIfnames(" "$f"; then
        log "re-patched $f (compat appended at EOF)"
    else
        log "verify failed: $f, restoring backup"
        cp "$BAK" "$f" 2>/dev/null
    fi
done
