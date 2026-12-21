#!/bin/sh
# =============================================================================
# momo-autopool 一键部署（幂等，可重复执行）
#   单条命令：sh bin/deploy.sh [选项]
#   流程：配置准备 -> 配置检查 -> 依赖检查/安装 -> 构建安装 -> 服务启动 -> 部署后验证
#
# 选项（均可用同名环境变量设置默认值，见 config/defaults.sh）：
#   --install-deps        自动 opkg 安装缺失的 momo/luci-app-momo/sing-box
#   --bootstrap           全新路由首次部署：preflight 的 setup 项降级 WARN，
#                         部署后只校验结构(verify)，跳过依赖订阅/节点的 healthcheck。
#                         常规路由不需要此开关。
#   --skip-verify         跳过装后验证（不建议；默认执行 verify + healthcheck）
#   --rebuild             部署成功后触发一轮订阅重建（异步，不阻塞）
#   --rollback-on-fail    任一阶段失败自动从最近备份回滚
#   --force               preflight 存在 FAIL 时仍继续（默认中止）
#   --harden              部署后执行 momo 插件层加固（853 劫持/fd 上限/安全重启；默认关）
#   --no-init             不自动从 env.conf.example 生成 env.conf
#   --conf <path>         指定 env.conf 路径（等价 MOMO_ENV_CONF）
#   -h|--help             显示帮助并退出
# =============================================================================
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/config/defaults.sh"

usage(){
    cat <<'EOF'
用法：sh bin/deploy.sh [选项]

一条命令完成：配置检查 → 依赖检查 → 构建安装 → 服务启动 → 部署后验证。

选项：
  --install-deps        自动安装缺失依赖（opkg install momo luci-app-momo sing-box）
  --bootstrap           全新路由首次部署：setup 项降级 WARN，装后只校验结构，
                         跳过依赖订阅/节点的 healthcheck（常规路由不需要）
  --skip-verify         跳过装后验证（默认执行 verify.sh + healthcheck.sh）
  --rebuild             部署成功后异步触发一轮订阅重建
  --rollback-on-fail    任一阶段失败自动从最近备份回滚
  --force               preflight 有 FAIL 仍继续（默认中止）
  --harden              部署后执行 momo 插件层加固（853 劫持/fd 上限/安全重启；默认关）
  --no-init             不自动生成 config/env.conf
  --conf <path>         指定 env.conf 路径
  -h|--help             本帮助

常用示例：
  sh bin/deploy.sh                            # 标准部署（依赖已就绪时）
  sh bin/deploy.sh --install-deps             # 连依赖一起装（旧路由/依赖缺失）
  sh bin/deploy.sh --install-deps --bootstrap  # ★ 全新路由一条命令
  sh bin/deploy.sh --install-deps --bootstrap --rebuild  # 全新路由+部署后立即重建
  sh bin/deploy.sh --harden                   # 部署后加固插件层（853/fd上限/安全重启）
  sh bin/deploy.sh --rollback-on-fail         # 生产环境：失败自动回滚

前置条件：
  1) 目标机为 OpenWrt/Kwrt，已是 root，且有 opkg / uci / ubus / curl / flock；
  2) 部署包整包保持相对结构（config/ lib/ core/ ui/ bin/ 同级）；
  3) 首次部署请在部署前编辑 config/env.conf（或用 --no-init 手工放置），
     重点核对路径与端口；本脚本会在缺文件时自动生成一份模板副本。
  4) 全新路由尚未在 LuCI 添加/刷新订阅时使用 --bootstrap；否则先按常规部署。

退出码：0 成功；1 部署失败；2 参数/配置错误；3 已有部署在运行。
EOF
}

# ---------- 参数解析 ----------
# 命令行开关记录到 ARG_*，配置加载后重新合并，确保优先级：命令行 > env.conf > defaults
while [ $# -gt 0 ]; do
    case "$1" in
        --install-deps)      ARG_INSTALL_DEPS=1 ;;
        --bootstrap)         ARG_BOOTSTRAP=1 ;;
        --skip-verify)       ARG_SKIP_VERIFY=1 ;;
        --rebuild)           ARG_REBUILD=1 ;;
        --rollback-on-fail)  ARG_ROLLBACK_ON_FAIL=1 ;;
        --force)             ARG_FORCE=1 ;;
        --harden)            ARG_HARDEN=1 ;;
        --no-init)           ARG_NO_INIT=1 ;;
        --conf)              shift; [ $# -gt 0 ] || { echo "!! --conf 需要路径"; exit 2; }; MOMO_ENV_CONF=$1 ;;
        -h|--help)           usage; exit 0 ;;
        *) echo "!! 未知参数：$1"; usage; exit 2 ;;
    esac
    shift
done

CONF=${MOMO_ENV_CONF:-$ROOT/config/env.conf}
MOMO_ENV_CONF=$CONF; export MOMO_ENV_CONF   # 透传给 preflight/install/verify 子脚本
# 注意：LOG 路径依赖 env.conf 的 BASE，必须在配置加载后才确定（见阶段 1 之后）。
LOG=""

# ---------- 阶段执行器：实时输出 + 精确捕获退出码 ----------
RC_FILE=/tmp/.momo-deploy-rc.$$
STAGE=""
run_stage(){  # $1=阶段名  $2..=命令
    STAGE=$1; shift
    printf '\n===== [%s] %s =====\n' "$1" "$(date '+%F %T')" | tee -a "$LOG"
    ("$@"; printf '%s\n' "$?" > "$RC_FILE") 2>&1 | tee -a "$LOG"
    rc=$(cat "$RC_FILE" 2>/dev/null || echo 1)
    return "$rc"
}

fail(){  # $1=说明
    printf '\n!! 部署失败于阶段 [%s]：%s\n' "$STAGE" "$1" | tee -a "$LOG"
    if [ "${DEPLOY_ROLLBACK_ON_FAIL:-0}" = 1 ] && [ -f "$ROOT/bin/uninstall.sh" ]; then
        printf '   正在自动回滚（uninstall.sh --rollback）...\n' | tee -a "$LOG"
        sh "$ROOT/bin/uninstall.sh" --rollback 2>&1 | tee -a "$LOG" || true
    else
        printf '   如需回滚：sh bin/uninstall.sh --rollback\n' | tee -a "$LOG"
    fi
    printf '   完整日志：%s\n' "$LOG" | tee -a "$LOG"
    exit 1
}

# ---------- 并发锁：与重建互斥标志分离 ----------
command -v flock >/dev/null 2>&1 || { echo "!! 缺少 flock 命令（部署并发锁必需），请先装 util-linux/busybox flock"; exit 2; }
exec 9>"$DEPLOY_ONCE_LOCK" || { echo "!! 无法打开部署锁 $DEPLOY_ONCE_LOCK"; exit 2; }
if ! flock -n 9; then
    echo "!! 已有部署正在进行（flock $DEPLOY_ONCE_LOCK）；请等待其结束后重试。"
    exit 3
fi
cleanup(){
    [ "${DEPLOY_MARKED:-0}" = 1 ] && rm -f "$DEPLOY_LOCK"
    exec 9>&- 2>/dev/null || true
    rm -f "$RC_FILE" 2>/dev/null || true
}
trap cleanup EXIT HUP INT TERM

# ---------- 阶段 1：配置准备 ----------
if [ ! -f "$CONF" ]; then
    if [ "${ARG_NO_INIT:-0}" = 1 ]; then
        echo "!! 未找到 env.conf 且指定了 --no-init：$CONF"; exit 2
    fi
    [ -f "$ROOT/config/env.conf.example" ] || { echo "!! 缺少 env.conf.example 模板"; exit 2; }
    mkdir -p "$(dirname "$CONF")"
    cp "$ROOT/config/env.conf.example" "$CONF"
    printf '  已从模板生成 %s（请按需核对路径/端口；重复执行不会覆盖）\n' "$CONF"
fi
# 重新加载统一默认 + 用户配置
. "$ROOT/config/defaults.sh"
. "$CONF"
# 命令行开关优先级最高：source env.conf 后重新合并 ARG_*（覆盖别名区的 MOMO_DEPLOY_*）
[ "${ARG_INSTALL_DEPS:-0}" = 1 ] && DEPLOY_INSTALL_DEPS=1
[ "${ARG_BOOTSTRAP:-0}" = 1 ] && DEPLOY_BOOTSTRAP=1
[ "${ARG_SKIP_VERIFY:-0}" = 1 ] && DEPLOY_SKIP_VERIFY=1
[ "${ARG_REBUILD:-0}" = 1 ] && DEPLOY_REBUILD=1
[ "${ARG_ROLLBACK_ON_FAIL:-0}" = 1 ] && DEPLOY_ROLLBACK_ON_FAIL=1
[ "${ARG_FORCE:-0}" = 1 ] && DEPLOY_FORCE=1
[ "${ARG_HARDEN:-0}" = 1 ] && DEPLOY_HARDEN=1

# 配置确定后再初始化日志路径（LOG_DIR 派生自 BASE）
mkdir -p "$LOG_DIR" 2>/dev/null || true
LOG="$LOG_DIR/deploy-$(date +%Y%m%d-%H%M%S).log"
printf '=== momo-autopool deploy 开始 %s ===\n' "$(date '+%F %T')" | tee -a "$LOG"
printf 'conf=%s\nlog=%s\n' "$CONF" "$LOG" | tee -a "$LOG"

# 部署期间置重建互斥标志，结束时清除（watcher 据此暂缓重建）
touch "$DEPLOY_LOCK"; DEPLOY_MARKED=1

# ---------- 阶段 2：配置检查 ----------
run_stage "config" sh "$ROOT/bin/check_config.sh" "$CONF" || fail "配置检查未通过，请先修正 config/env.conf"

# ---------- 阶段 2.5：端口占用检查（默认开；被非本服务占用则中止）----------
if [ "${DEPLOY_PORT_CHECK:-1}" = 1 ] && [ -f "$ROOT/bin/check_ports.sh" ]; then
    run_stage "ports" sh "$ROOT/bin/check_ports.sh" "$CONF" || fail "关键端口被其他进程占用，服务将无法启动；请释放端口或关闭 DEPLOY_PORT_CHECK"
fi

# ---------- 阶段 3：依赖检查 / 可选安装 ----------
# 依赖冲突处理：先按「已安装清单」去重（避免重复安装）→ opkg update → opkg install；
# install 失败时区分「依赖/版本冲突」与「源/网络/空间」问题，给出可执行提示并返回非 0。
install_deps(){
    need=""
    for pkg in momo luci-app-momo sing-box; do
        if ! opkg list-installed 2>/dev/null | awk '{print $1}' | grep -qx "$pkg"; then
            need="$need $pkg"
        fi
    done
    if [ -z "$need" ]; then echo "  base packages already installed (skip)"; return 0; fi
    echo "  installing packages:$need"
    if ! opkg update >/dev/null 2>&1; then
        echo "  [ERROR] opkg update 失败：软件源不可达或索引损坏，无法安装依赖"
        echo "         处理：检查 /etc/opkg/*.conf 源地址与网络后重试（本阶段幂等，可安全重跑）"
        return 1
    fi
    out=$(opkg install $need 2>&1); rc=$?   # 故意分词：多个包名
    [ -n "$out" ] && printf '%s\n' "$out"
    if [ "$rc" -ne 0 ]; then
        case "$out" in
            *onflict*|*epend*|*nsatisfied*|*ersion*|*missing*)
                echo "  [ERROR] 依赖冲突：$need 与固件已装包存在版本/依赖关系冲突"
                echo "         处理：先手动执行 'opkg install $need' 查看冲突详情，确认 momo/sing-box"
                echo "         与固件源版本匹配；不要强装或加 --force-depends。"
                ;;
            *)
                echo "  [ERROR] opkg install 失败：软件源缺包 / 网络中断 / 存储空间不足"
                echo "         处理：核对源中是否存在 $need，用 df -h 检查空间后重试（幂等）"
                ;;
        esac
        return 1
    fi
    echo "  installed OK:$need"
    return 0
}

# bootstrap 模式：setup 类项（订阅/secret/profile/guard/UI）降级 WARN，
# 只保留致命项。通过位置参数透传给 preflight / install / verify。
PF_ARG=""
[ "${DEPLOY_BOOTSTRAP:-0}" = 1 ] && PF_ARG="--bootstrap"

run_stage "preflight" sh "$ROOT/bin/preflight.sh" "$CONF" $PF_ARG
pf_rc=$?
if [ "$pf_rc" -ne 0 ]; then
    if [ "${DEPLOY_INSTALL_DEPS:-0}" = 1 ]; then
        run_stage "deps" install_deps || fail "依赖安装失败（检查 opkg 源与网络）"
        run_stage "preflight(recheck)" sh "$ROOT/bin/preflight.sh" "$CONF" $PF_ARG
        pf_rc=$?
    fi
    if [ "$pf_rc" -ne 0 ] && [ "${DEPLOY_FORCE:-0}" != 1 ]; then
        fail "preflight 仍有 FAIL；补齐依赖或订阅后重试，或加 --force / --install-deps / --bootstrap"
    fi
    [ "$pf_rc" -ne 0 ] && printf '  [WARN] --force 已启用，忽略 preflight FAIL\n' | tee -a "$LOG"
fi

# ---------- 阶段 4：构建安装（install.sh：备份 + 复制 + 渲染 + cron/rpcd）----------
run_stage "install" sh "$ROOT/bin/install.sh" $PF_ARG || fail "install.sh 失败（已做时间戳备份，可回滚）"

# ---------- 阶段 5：服务启动（幂等 + 启动后必须复核 running，失败非零退出）----------
start_services(){
    if [ ! -x "$INIT" ]; then
        echo "  [ERROR] init script not found or not executable: $INIT"; return 1
    fi
    if "$INIT" status >/dev/null 2>&1; then
        echo "  $INIT already running (skip start，幂等)"
    else
        echo "  starting $INIT"
        if ! "$INIT" start; then
            echo "  [ERROR] $INIT start 返回非零"; return 1
        fi
        # 幂等重试：start 返回 0 不代表已就绪，复核 status（最多 10 次，每秒一次）
        n=0
        until "$INIT" status >/dev/null 2>&1; do
            n=$((n+1))
            [ "$n" -ge 10 ] && { echo "  [ERROR] $INIT start 后仍非 running（重试 $n 次）"; return 1; }
            sleep 1
        done
        echo "  $INIT running (verified)"
    fi
    # install.sh 已重启 rpcd，这里兜底一次，确保 ubus 对象注册（失败不致命）
    /etc/init.d/rpcd restart >/dev/null 2>&1 || true
    echo "  services ready"
}
run_stage "services" start_services || fail "服务启动失败（init 不存在/start 非零/启动后仍非 running，详见日志）"

# ---------- 阶段 5.5：momo 插件层加固（可选；会安全重启，故在 services 之后）----------
if [ "${DEPLOY_HARDEN:-0}" = 1 ] && [ -f "$ROOT/bin/harden_momo.sh" ]; then
    run_stage "harden" sh "$ROOT/bin/harden_momo.sh" "$CONF" || fail "插件层加固失败（hijack.ut/fd 上限/安全重启）；详见日志"
fi

# ---------- 阶段 6：部署后验证 ----------
if [ "${DEPLOY_SKIP_VERIFY:-0}" != 1 ]; then
    run_stage "verify" sh "$ROOT/bin/verify.sh" "$CONF" $PF_ARG || fail "装后验证未通过"
    if [ "${DEPLOY_BOOTSTRAP:-0}" = 1 ]; then
        # 全新路由尚无订阅/节点，doctor 的业务断言必然 FAIL；此处只做信息性采样。
        printf '\n===== [healthcheck] bootstrap 模式跳过（尚未有订阅/节点）=====\n' | tee -a "$LOG"
        printf '   订阅与节点就绪后请手动执行：sh bin/healthcheck.sh\n' | tee -a "$LOG"
    else
        run_stage "healthcheck" sh "$ROOT/bin/healthcheck.sh" "$CONF" || fail "运行态健康检查未通过"
    fi
fi

# ---------- 收尾：释放重建互斥标志，再按需触发重建 ----------
rm -f "$DEPLOY_LOCK"; DEPLOY_MARKED=0
trap - EXIT HUP INT TERM
exec 9>&- 2>/dev/null || true
rm -f "$RC_FILE" 2>/dev/null || true

if [ "${DEPLOY_REBUILD:-0}" = 1 ] && [ -x "$BASE/manual_build.sh" ]; then
    printf '\n===== [rebuild] 触发异步重建 =====\n' | tee -a "$LOG"
    sh "$BASE/manual_build.sh" 2>&1 | tee -a "$LOG" || true
fi

printf '\n=== DEPLOY OK %s ===\n' "$(date '+%F %T')" | tee -a "$LOG"
printf 'status page: http://<router>%s\n' "$STATUS_URL" | tee -a "$LOG"
printf 'log: %s\n' "$LOG" | tee -a "$LOG"
printf 'verify anytime: sh bin/verify.sh && sh bin/healthcheck.sh\n' | tee -a "$LOG"
exit 0
