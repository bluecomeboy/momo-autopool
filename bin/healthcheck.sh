#!/bin/sh
# 运行态健康检查（薄封装：优先调 BASE/doctor.sh，再补状态源判定）。只读。
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"   # 统一默认参数；env.conf 随后覆盖
CONF=${1:-"$ROOT/config/env.conf"}
[ -f "$CONF" ] && . "$CONF"
BASE=${BASE:-/etc/momo/auto}
PY=${PY:-python3}
STATUS_JSON=${STATUS_JSON:-$UI/status.json}

if [ -x "$BASE/doctor.sh" ]; then
    sh "$BASE/doctor.sh" "$@"
else
    echo "!! doctor.sh not installed at $BASE"
    exit 2
fi
echo "--- status.json summary ---"
"$PY" - "$STATUS_JSON" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding='utf-8'))
except Exception as e:
    print('unreadable:', e); raise SystemExit(0)
for k in ('state', 'headline', 'watch_alive', 'guard_state', 'pool', 'udp_pool', 'last_run', 'min_bandwidth_kbs'):
    print('%-18s %s' % (k, d.get(k)))
PY
