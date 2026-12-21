#!/bin/sh
# =============================================================================
# 跨路由迁移：导出 / 导入"配置 + 状态快照"。
#   sh migrate.sh export [输出目录]      # 在旧路由运行，打包 env.conf + 策略 + 池 + 设置
#   sh migrate.sh import <包目录>        # 在新路由运行，解包到本项目 config/
# 不搬运订阅缓存（新路由需自行刷新订阅）、不搬运 API secret（运行时从 uci 读）。
# =============================================================================
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"   # 统一默认参数；env.conf 随后覆盖
ACTION=${1:-}
BASE=${BASE:-/etc/momo/auto}
POLICY=${POLICY:-$BASE/pool_policy.json}
SETTINGS=${SETTINGS:-$BASE/status_settings.json}

case "$ACTION" in
export)
    OUT=${2:-"./momo-autopool-migrate-$(date +%Y%m%d)"}
    mkdir -p "$OUT"
    echo "=== exporting -> $OUT"
    [ -f "$ROOT/config/env.conf" ] && cp "$ROOT/config/env.conf" "$OUT/env.conf"
    [ -f "$ROOT/config/env.conf.example" ] && cp "$ROOT/config/env.conf.example" "$OUT/env.conf.example"
    [ -f "$POLICY" ] && cp "$POLICY" "$OUT/pool_policy.json"
    [ -f "$SETTINGS" ] && cp "$SETTINGS" "$OUT/status_settings.json"
    # 池快照（便于新路由首次有可用节点，随后订阅刷新会重建）
    for f in auto_nodes.json auto_udp.json dead-all.json; do
        [ -f "$BASE/$f" ] && cp "$BASE/$f" "$OUT/$f"
    done
    printf 'exported_at=%s\nhint=请在目标路由修改 env.conf 的路径/端口后运行 install.sh\n' "$(date '+%F %T')" > "$OUT/MANIFEST.txt"
    echo "=== files:"; ls -1 "$OUT"
    echo "=== 提醒：确认 MANIFEST 与 env.conf 不含密码；API secret 不会被导出。"
    ;;
import)
    SRC=${2:-}
    [ -d "$SRC" ] || { echo "!! 用法: sh migrate.sh import <包目录>"; exit 2; }
    echo "=== importing from $SRC"
    [ -f "$SRC/env.conf.example" ] && cp "$SRC/env.conf.example" "$ROOT/config/env.conf.example"
    if [ -f "$SRC/env.conf" ]; then
        cp "$ROOT/config/env.conf" "$ROOT/config/env.conf.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
        cp "$SRC/env.conf" "$ROOT/config/env.conf"
        echo "!! 已导入 env.conf —— 请立即按新路由修改路径/端口再安装。"
    fi
    [ -f "$SRC/pool_policy.json" ] && cp "$SRC/pool_policy.json" "$ROOT/config/pool_policy.json.imported"
    [ -f "$SRC/status_settings.json" ] && cp "$SRC/status_settings.json" "$ROOT/config/status_settings.json.imported"
    echo "=== 池快照导入到 BASE（可在 install 前手动 cp）:"
    ls -1 "$SRC"/*.json 2>/dev/null || true
    echo "=== done. 下一步：修改 env.conf -> sh bin/preflight.sh -> sh bin/install.sh"
    ;;
*)
    echo "usage: sh migrate.sh export [dir] | sh migrate.sh import <dir>"
    exit 1
    ;;
esac
