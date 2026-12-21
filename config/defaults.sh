# =============================================================================
# momo-autopool 共享默认参数（shell 脚本的唯一权威默认来源）
# -----------------------------------------------------------------------------
# 约定：所有 bin/*.sh 在 source config/env.conf 之前先 source 本文件。
#   1) 本文件只给出「出厂默认」，值必须与 config/env.conf.example 保持一致；
#   2) 若外部环境变量或 env.conf 已定义同名变量，这里不覆盖（${VAR:-...}）；
#   3) 新增参数时：先加到本文件 → 再同步 env.conf.example 的别名区 → 最后
#      在需要的脚本里直接使用短变量名，不再写 ${VAR:-硬编码} 兜底。
#
# Python 侧的权威默认值在 lib/momoenv.py 的 DEFAULTS，需与本文件同步。
# 本文件可被 source 多次，幂等；无副作用，不执行任何命令。
# =============================================================================

# ---------- 路径 ----------
BASE=${BASE:-/etc/momo/auto}
SUBDIR=${SUBDIR:-/etc/momo/subscriptions}
PROFILE=${PROFILE:-/etc/momo/profiles/momo-singbox.json}
RUN_CONFIG=${RUN_CONFIG:-/etc/momo/run/config.json}
COMPAT=${COMPAT:-/etc/momo/compat}
RULES=${RULES:-/etc/momo/rules}
UI=${UI:-/etc/momo/ui}
SCRIPTS=${SCRIPTS:-/etc/momo/scripts}
GUARD=${GUARD:-/etc/momo/scripts/guard.sh}
INIT=${INIT:-/etc/init.d/momo}
CRONTAB=${CRONTAB:-/etc/crontabs/root}

# ---------- 状态面板 / rpcd ----------
STATUS_JSON=${STATUS_JSON:-$UI/status.json}
POOL_HIST=${POOL_HIST:-$UI/pool_history.jsonl}
SETTINGS=${SETTINGS:-$BASE/status_settings.json}
POLICY=${POLICY:-$BASE/pool_policy.json}
RPCD_UC=${RPCD_UC:-/usr/share/rpcd/ucode/momo.rebuild}
RPCD_ACL=${RPCD_ACL:-/usr/share/rpcd/acl.d/momo-status.json}
LUCI_MENU=${LUCI_MENU:-/usr/share/luci/menu.d/luci-app-momo-status.json}
LUCI_VIEW=${LUCI_VIEW:-/www/luci-static/resources/view/momo/status.js}
STATUS_URL=${STATUS_URL:-/cgi-bin/luci/admin/services/momo/status}
# LuCI menu.d 的 key 是相对路径：浏览器 URL 中的 /cgi-bin/luci/ 必须去掉，
# 否则菜单会被挂到不存在的 cgi-bin 顶级节点，页面不显示（但直接访问 URL 可用）。
luci_menu_key() {
    _lmk=${1#/}
    case "$_lmk" in
        cgi-bin/luci/*) _lmk=${_lmk#cgi-bin/luci/} ;;
    esac
    printf '%s' "$_lmk"
}
STATUS_PATH=${STATUS_PATH:-$(luci_menu_key "$STATUS_URL")}

# ---------- 网络与接口 ----------
API_HOST=${API_HOST:-127.0.0.1}
API_PORT=${API_PORT:-9090}
MIXED_PORT=${MIXED_PORT:-7891}
DNS_PORT=${DNS_PORT:-1053}
REDIRECT_PORT=${REDIRECT_PORT:-2080}
TUN=${TUN:-momo0}
FAKEIP=${FAKEIP:-198.18.0.0/15}

# ---------- 心跳 / 锁 ----------
HB=${HB:-/tmp/.momo_guard_heartbeat}
GUARD_LAST=${GUARD_LAST:-/tmp/.momo_guard_last}
DEPLOY_LOCK=${DEPLOY_LOCK:-/tmp/.momo_deploy_lock}
GUARD_LOG=${GUARD_LOG:-/var/log/momo/guard.log}

# ---------- 阈值与策略 ----------
MEM_MIN_KB=${MEM_MIN_KB:-45000}
MIN_POOL=${MIN_POOL:-6}
RETRIES=${RETRIES:-3}
RETRY_SLEEP=${RETRY_SLEEP:-180}
REVIVE_EVERY=${REVIVE_EVERY:-7}
YT_MIN_SPEED=${YT_MIN_SPEED:-6}
YT_MIN_KEEP=${YT_MIN_KEEP:-6}
YT_STREAM_URL=${YT_STREAM_URL:-https://i.ytimg.com/vi/aqz-KE-bpKQ/hqdefault.jpg}
URLTEST_URL=${URLTEST_URL:-http://www.gstatic.com/generate_204}
# 含空格的默认值用 if 赋值，避免 ash 下 ${VAR:-a\ b} 的转义歧义
if [ -z "${PROBE_URLS:-}" ]; then
    PROBE_URLS='http%3A%2F%2Fwww.gstatic.com%2Fgenerate_204 https%3A%2F%2Fcp.cloudflare.com%2Fgenerate_204 http%3A%2F%2Fconnectivitycheck.platform.hicloud.com%2Fgenerate_204'
fi

# ---------- 运行时依赖 ----------
PY=${PY:-python3}
SINGBOX_BIN=${SINGBOX_BIN:-/usr/bin/sing-box}
UCI_SECRET=${UCI_SECRET:-momo.mixin.external_control_api_secret}
UCI_SUBS=${UCI_SUBS:-momo}
LOG_KEEP=${LOG_KEEP:-14}
COMPAT_KEEP=${COMPAT_KEEP:-60}
HIST_MAX=${HIST_MAX:-60}
SRC_DIR=${SRC_DIR:-}
STATUS_CRON_MIN=${STATUS_CRON_MIN:-1}
GUARD_CRON_MIN=${GUARD_CRON_MIN:-}

# ---------- sing-box schema 适配 ----------
# SINGBOX_VERSION 留空=运行时从 `sing-box version` 探测；可手工填 2.0.0 强制档位
# SCHEMA_MODE=auto 时按探测版本选档；也可强制 v14/v2/conservative
# SCHEMA_FALLBACK 是 update_sub.sh build 阶段逐档 check 的降级序列
SINGBOX_VERSION=${SINGBOX_VERSION:-}
SCHEMA_MODE=${SCHEMA_MODE:-auto}
SCHEMA_FALLBACK=${SCHEMA_FALLBACK:-v14 v2 conservative}

# ---------- 派生路径 ----------
STATE=${STATE:-$BASE/state.sh}
PIDFILE=${PIDFILE:-$BASE/watch.pid}
BUILD_PIDFILE=${BUILD_PIDFILE:-$BASE/build.pid}
LAST_RUN=${LAST_RUN:-$BASE/last_run}
LOG_DIR=${LOG_DIR:-$BASE/logs}

# ---------- 一键部署行为参数 ----------
# 可由命令行开关或环境变量覆盖；单条命令用法见 bin/deploy.sh --help。
DEPLOY_INSTALL_DEPS=${DEPLOY_INSTALL_DEPS:-0}        # 1=自动 opkg 安装缺失依赖
DEPLOY_BOOTSTRAP=${DEPLOY_BOOTSTRAP:-0}              # 1=全新路由首次部署（setup 项降级、跳过 healthcheck）
DEPLOY_SKIP_VERIFY=${DEPLOY_SKIP_VERIFY:-0}          # 1=跳过装后验证（不建议）
DEPLOY_REBUILD=${DEPLOY_REBUILD:-0}                  # 1=部署后触发一轮重建
DEPLOY_ROLLBACK_ON_FAIL=${DEPLOY_ROLLBACK_ON_FAIL:-0} # 1=任一阶段失败自动回滚
DEPLOY_FORCE=${DEPLOY_FORCE:-0}                      # 1=preflight 有 FAIL 仍继续
DEPLOY_ONCE_LOCK=${DEPLOY_ONCE_LOCK:-/tmp/.momo_deploy_once.lock}  # 部署并发锁（与重建锁分离）
DEPLOY_PORT_CHECK=${DEPLOY_PORT_CHECK:-1}            # 1=部署前检查关键端口占用（默认开）
DEPLOY_HARDEN=${DEPLOY_HARDEN:-0}                    # 1=部署后执行 momo 插件层加固（853 劫持/fd 上限/安全重启），默认关
# 加固子项（仅 DEPLOY_HARDEN=1 时生效）
HARDEN_DOT_HIJACK=${HARDEN_DOT_HIJACK:-1}            # 1=把 DoT 853 纳入 DNS 劫持（改插件 hijack.ut，先备份）
HARDEN_NOFILE=${HARDEN_NOFILE:-16384}                # sing-box fd 上限（写 UCI momo.procd.rlimit_nofile_*）
HARDEN_HIJACK_UT=${HARDEN_HIJACK_UT:-/etc/momo/ucode/hijack.ut}  # 插件 DNS 劫持模板路径
HARDEN_SAFE_RESTART=${HARDEN_SAFE_RESTART:-1}        # 1=加固后用安全重启收敛单实例（保留 cache.db）
