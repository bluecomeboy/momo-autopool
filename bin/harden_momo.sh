#!/bin/sh
# =============================================================================
# momo 插件层加固（可选，默认不启用；由 deploy.sh --harden 或 DEPLOY_HARDEN=1 调用）
# 固化的三项实机经验：
#   1) DoT 853 纳入 DNS 劫持（改插件 hijack.ut 的 dport 规则，先备份，幂等）
#   2) sing-box fd 上限写入 UCI momo.procd.rlimit_nofile_*（治 too many open files）
#   3) 用「stop→精确清理→start」的安全重启收敛单实例（fast_reload=1 下
#      init.d restart 走 HUP 不换进程，会与新实例并存导致 cache.db 竞态）
#
# 全部操作幂等：已加固则跳过；任何改动前先做时间戳备份；不删除 cache.db。
# 退出码：0=成功（含无需改动）；1=加固失败。
# =============================================================================
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"
CONF=${1:-${MOMO_ENV_CONF:-$ROOT/config/env.conf}}
[ -f "$CONF" ] && . "$CONF"

BASE=${BASE:-/etc/momo/auto}
INIT=${INIT:-/etc/init.d/momo}
HARDEN_DOT_HIJACK=${HARDEN_DOT_HIJACK:-1}
HARDEN_NOFILE=${HARDEN_NOFILE:-16384}
HARDEN_HIJACK_UT=${HARDEN_HIJACK_UT:-/etc/momo/ucode/hijack.ut}
HARDEN_SAFE_RESTART=${HARDEN_SAFE_RESTART:-1}
SINGBOX_BIN=${SINGBOX_BIN:-/usr/bin/sing-box}
TS=$(date +%Y%m%d-%H%M%S)
CHANGED=0
log(){ printf '  %s\n' "$*"; }

echo "=== momo-autopool harden $(date '+%F %T') ==="

# ---- 1) DoT 853 劫持：改 hijack.ut 中 lan_dns_hijack 链的 dport 53 ----
harden_dot(){
    [ "$HARDEN_DOT_HIJACK" = 1 ] || { log "DOT hijack disabled, skip"; return 0; }
    if [ ! -f "$HARDEN_HIJACK_UT" ]; then
        log "[WARN] hijack.ut not found: $HARDEN_HIJACK_UT (插件版本可能不同), skip"
        return 0
    fi
    # 已含 { 53, 853 } 则视为已加固
    if grep -q 'dport { 53, 853 }' "$HARDEN_HIJACK_UT"; then
        log "DOT hijack already present, skip"
        return 0
    fi
    # 只替换「th dport 53」形式（模板里 lan_dns_hijack 主规则），不动其他链的语义
    if ! grep -q 'th dport 53' "$HARDEN_HIJACK_UT"; then
        log "[WARN] no 'th dport 53' pattern in hijack.ut (模板结构变化), skip"
        return 0
    fi
    cp -p "$HARDEN_HIJACK_UT" "$HARDEN_HIJACK_UT.bak-$TS"
    log "backup: $HARDEN_HIJACK_UT.bak-$TS"
    sed -i 's/th dport 53 /th dport { 53, 853 } /g' "$HARDEN_HIJACK_UT"
    # 验证渲染产物（若 utpl 可用）
    if command -v utpl >/dev/null 2>&1; then
        utpl -S "$HARDEN_HIJACK_UT" 2>/dev/null | grep -q 'dport { 53, 853 }' \
            && log "DOT hijack rule rendered OK" \
            || { log "[FAIL] DOT rule not present after render"; return 1; }
    fi
    CHANGED=1
    return 0
}

# ---- 2) fd 上限：写 UCI（幂等）----
harden_nofile(){
    case "$HARDEN_NOFILE" in ''|*[!0-9]*) log "[WARN] bad HARDEN_NOFILE '$HARDEN_NOFILE', skip"; return 0;; esac
    [ "$HARDEN_NOFILE" -ge 1024 ] || { log "[WARN] HARDEN_NOFILE too small, skip"; return 0; }
    command -v uci >/dev/null 2>&1 || { log "[WARN] uci missing, skip nofile"; return 0; }
    cur=$(uci -q get momo.procd.rlimit_nofile_soft 2>/dev/null || true)
    if [ "$cur" = "$HARDEN_NOFILE" ]; then log "nofile already $HARDEN_NOFILE, skip"; return 0; fi
    uci -q export momo > "$BASE/uci-backup-$TS.uc" 2>/dev/null && log "UCI backup: $BASE/uci-backup-$TS.uc"
    uci set momo.procd.rlimit_nofile_soft="$HARDEN_NOFILE"
    uci set momo.procd.rlimit_nofile_hard="$HARDEN_NOFILE"
    uci commit momo && log "rlimit_nofile -> $HARDEN_NOFILE (生效需重启 sing-box)"
    CHANGED=1
    return 0
}

# 当前运行的 nft 表是否已含 853 劫持规则（用于幂等判定）
hijack_active(){
    command -v nft >/dev/null 2>&1 || return 1
    nft list table inet momo 2>/dev/null | grep -q 'dport { 53, 853 }'
}

# ---- 3) 重建 nft 表使 hijack 改动即时生效（不动 sing-box）----
reload_hijack(){
    command -v nft >/dev/null 2>&1 && command -v utpl >/dev/null 2>&1 || { log "[WARN] nft/utpl missing, skip live reload"; return 0; }
    [ -f "$HARDEN_HIJACK_UT" ] || return 0
    grep -q 'dport { 53, 853 }' "$HARDEN_HIJACK_UT" || return 0
    # 幂等：本次模板未改动(CHANGED=0) 且 当前运行规则已生效 -> 不删表重建，
    # 避免重复加固导致计数清零、规则空窗。仅当模板刚改过或运行规则缺失时才重建。
    if [ "$CHANGED" != 1 ] && hijack_active; then
        log "nft hijack already active, skip reload (no duplicate harden)"
        return 0
    fi
    # 必须先删表再灌入：nft -f 直接追加会产生重复规则
    nft delete table inet momo >/dev/null 2>&1 || true
    utpl -S "$HARDEN_HIJACK_UT" 2>/dev/null | nft -f - \
        && log "nft hijack table reloaded" \
        || { log "[FAIL] nft reload failed"; return 1; }
    return 0
}

# ---- 4) 安全重启：stop -> 精确清理残留 -> start（保留 cache.db）----
safe_restart(){
    [ "$HARDEN_SAFE_RESTART" = 1 ] || { log "safe restart disabled, skip"; return 0; }
    [ "$CHANGED" = 1 ] || { log "no config changed, no restart needed"; return 0; }
    command -v "$INIT" >/dev/null 2>&1 || [ -x "$INIT" ] || { log "[WARN] init script not found: $INIT"; return 0; }
    LOCK=/tmp/.momo_deploy_lock
    [ -f "$LOCK" ] && { log "[WARN] deploy lock exists, skip restart to avoid conflict"; return 0; }
    touch "$LOCK"
    "$INIT" stop >/dev/null 2>&1
    # 精确清理残留（按 /proc/*/exe 匹配，避免杀 wrapper）
    i=0; while [ $i -lt 10 ]; do
        alive=""
        for p in /proc/[0-9]*; do
            exe=$(readlink "$p/exe" 2>/dev/null) || continue
            case "$exe" in *sing-box*) alive="$alive ${p##*/}";; esac
        done
        [ -z "$alive" ] && break
        sleep 1; i=$((i+1))
    done
    for p in $alive; do kill -TERM "$p" 2>/dev/null; done
    sleep 2
    "$INIT" start >/dev/null 2>&1
    rm -f "$LOCK"
    log "safe restart done (cache.db retained)"
    return 0
}

harden_dot || { echo "!! harden_dot failed"; exit 1; }
harden_nofile || { echo "!! harden_nofile failed"; exit 1; }
reload_hijack || { echo "!! reload_hijack failed"; exit 1; }
safe_restart || { echo "!! safe_restart failed"; exit 1; }

echo "=== HARDEN OK ($(date '+%F %T')) ==="
exit 0
