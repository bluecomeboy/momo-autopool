#!/bin/sh
# =============================================================================
# 端口占用检查（只读）：部署前确认关键端口可用，或已被本项目的 sing-box 占用。
#   sh check_ports.sh [env.conf 路径]
# 判定：
#   - 端口未监听            -> PASS（可部署）
#   - 被 sing-box 占用      -> PASS（幂等重部署，属本项目自身）
#   - 被其他进程占用        -> FAIL（阻断部署，避免服务起不来）
#   - 无 ss/netstat 且 /proc 也读不到 -> WARN（不阻断，避免误判）
# 退出码：0=无 FAIL；1=存在被其他进程占用的端口。
# =============================================================================
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"
CONF=${1:-${MOMO_ENV_CONF:-$ROOT/config/env.conf}}
[ -f "$CONF" ] && . "$CONF"

PASS=0; WARN=0; FAIL=0
ok(){  printf '  [PASS] %-24s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
wn(){  printf '  [WARN] %-24s %s\n' "$1" "$2"; WARN=$((WARN+1)); }
bad(){ printf '  [FAIL] %-24s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }

# 端口 -> 进程名。优先 ss，退回 netstat；两者都无则读 /proc 无法定位进程名，降级。
listener_of(){
    p=$1
    if command -v ss >/dev/null 2>&1; then
        ss -lntup 2>/dev/null | awk -v p=":$p" '$4 ~ p {print $NF}' | head -1
    elif command -v netstat >/dev/null 2>&1; then
        netstat -lntup 2>/dev/null | awk -v p=":$p" '$4 ~ p {print $NF}' | head -1
    fi
}
port_listening(){
    p=$1
    if command -v ss >/dev/null 2>&1; then
        ss -lnt 2>/dev/null | awk -v p=":$p" '$4 ~ p {f=1} END{exit !f}'
    elif command -v netstat >/dev/null 2>&1; then
        netstat -lnt 2>/dev/null | awk -v p=":$p" '$4 ~ p {f=1} END{exit !f}'
    else
        # 无工具：从 /proc/net/tcp{,6} 按十六进制端口查 LISTEN(0A)
        hex=$(printf '%04X' "$p")
        awk -v h=":$hex" '$4=="0A" && $2 ~ h {f=1} END{exit !f}' \
            /proc/net/tcp /proc/net/tcp6 2>/dev/null
    fi
}
have_tool=0
command -v ss >/dev/null 2>&1 && have_tool=1
command -v netstat >/dev/null 2>&1 && have_tool=1

echo "=== momo-autopool port check $(date '+%F %T') ==="
for spec in "API:$API_PORT" "MIXED:$MIXED_PORT" "DNS:$DNS_PORT" "REDIRECT:$REDIRECT_PORT"; do
    name=${spec%%:*}; port=${spec#*:}
    if ! port_listening "$port"; then
        ok "port:$name($port)" "free"
    elif [ "$have_tool" = 1 ]; then
        proc=$(listener_of "$port")
        case "$proc" in
            *sing-box*|*momo*) ok "port:$name($port)" "held by $proc (self)" ;;
            "") wn "port:$name($port)" "listening, owner unknown" ;;
            *) bad "port:$name($port)" "OCCUPIED by $proc" ;;
        esac
    else
        wn "port:$name($port)" "listening (no ss/netstat; owner unknown)"
    fi
done
echo "--- summary: PASS=$PASS WARN=$WARN FAIL=$FAIL ---"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
