#!/bin/sh
# momo rebuild policy: set min_bandwidth_kbs (0 = disable bandwidth gate)
# usage: sh set_policy.sh <min_bandwidth_kbs>
_ADAPT="$(dirname "$0")/../lib/adapt.sh"; [ -f "$_ADAPT" ] || _ADAPT="$(dirname "$0")/adapt.sh"
. "$_ADAPT" || { echo "adapt layer missing" >&2; exit 1; }
BW="$1"

case "$BW" in
    ''|*[!0-9]*) echo "ERROR: min bandwidth must be an integer"; exit 1 ;;
esac
if [ "$BW" -lt 0 ] || [ "$BW" -gt 100000 ]; then
    echo "ERROR: range is 0-100000 KB/s"; exit 1
fi

POL=$POLICY
[ -f "$POL" ] || { echo "ERROR: policy file missing"; exit 1; }

TS=$(date +%Y%m%d-%H%M%S)
cp "$POL" "$BASE/pool_policy.json.bak-hb-$TS" || true

"$PY" - "$POL" "$BW" <<'PY'
import json, os, sys
path, value = sys.argv[1], int(sys.argv[2])
with open(path, encoding='utf-8') as f:
    d = json.load(f)
d['min_bandwidth_kbs'] = value
tmp = path + '.tmp'
with open(tmp, 'w', encoding='utf-8') as f:
    json.dump(d, f, ensure_ascii=False, indent=1)
    f.write('\n')
os.replace(tmp, path)
PY
[ $? -eq 0 ] || { echo "ERROR: cannot update policy"; exit 1; }

"$PY" "$BASE/status.py" >/dev/null 2>&1 || true

echo "OK min_bandwidth_kbs=${BW}"
