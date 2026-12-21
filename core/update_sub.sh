#!/bin/bash
# 路由器本地一键更新（不依赖 PC）
#   1) 备份 → 订阅已由面板刷新（或本脚本触发）→ 读本地订阅缓存
#   2) gen.py pick 生成候选 → 部署候选池 → 串行实测
#   3) gen.py score 选池 → 生成最终 profile → 部署 → 验证
#
# usage: ./update_sub.sh [--dry-run] [--skip-measure] [--assume-updated]
#   --dry-run        只生成候选 profile，不碰线上配置
#   --skip-measure   不实测，直接按区域/协议/负载策略选池（快，质量差）
#   --assume-updated 订阅已由面板/watcher 刷新过，跳过 ubus 调用
set -euo pipefail
_ADAPT="$(dirname "$0")/../lib/adapt.sh"; [ -f "$_ADAPT" ] || _ADAPT="$(dirname "$0")/adapt.sh"
. "$_ADAPT" || { echo "adapt layer missing" >&2; exit 1; }
cd "$BASE"

PY=${PYTHON:-$PY}
TAG=$(date +%Y%m%d-%H%M)
SUBS=("$SUBDIR"/*.json)
[ ${#SUBS[@]} -gt 0 ] || { echo "!! 没有找到订阅缓存文件" >&2; exit 2; }
SNAPS=()
	RBC=0
for s in "${SUBS[@]}"; do
    sid=$(basename "$s" .json)
    cp "$s" "sub-$sid-$TAG.yaml"
    SNAPS+=("sub-$sid-$TAG.yaml")
done
CAND="cand-$TAG.json"
MEAS="measure-$TAG.tsv"
PROF="profile.$TAG.json"
DEAD="dead-$TAG.json"

DRY=0
SKIP_MEASURE=0
ASSUME=0
for a in "$@"; do
	case "$a" in
		--dry-run) DRY=1 ;;
		--skip-measure) SKIP_MEASURE=1 ;;
		--assume-updated) ASSUME=1 ;;
		*) echo "unknown option: $a" >&2; exit 2 ;;
	esac
done

# ---- schema 档位参数（导出给 gen.py；build_checked 会显式 --schema 覆盖）----
export MOMO_SINGBOX_VERSION="${MOMO_SINGBOX_VERSION:-}"
export MOMO_SCHEMA_MODE="${MOMO_SCHEMA_MODE:-auto}"
# build 阶段逐档降级：首个 sing-box check 通过的档位即为最终配置
# 用法: build_checked <out> build <subs...> <out> [options...]
SCHEMA_FALLBACK="${SCHEMA_FALLBACK:-v14 v2 conservative}"

step() { printf '\n=== %s\n' "$*"; }

build_checked() {
    local out="$1"; shift
    local tier ok=0
    for tier in $SCHEMA_FALLBACK; do
        printf '\n--- build schema=%s ---\n' "$tier"
        if ! "$PY" gen.py "$@" --schema "$tier"; then
            echo "  !! schema=$tier 生成失败，降档重试"
            continue
        fi
        if "$SINGBOX_BIN" check -c "$out" >/dev/null 2>&1; then
            echo "  schema=$tier check OK"
            ok=1
            break
        fi
        echo "  !! schema=$tier check 不兼容，降档重试"
    done
    [ "$ok" -eq 1 ]
}

# 内存门槛（阈值来自 env.conf）
mem_avail=$(awk '/MemAvailable/{print $2}' /proc/meminfo)
if [ "${mem_avail:-0}" -lt "$MEM_MIN_KB" ]; then
	echo "!! MemAvailable ${mem_avail}kB < ${MEM_MIN_KB}kB，暂不重建（稍后重试）" >&2
	exit 4
fi

SECRET=$(uci -q get "$UCI_SECRET")
[ -n "$SECRET" ] || { echo "!! 读不到 api secret" >&2; exit 2; }
# 探测 URL 来自 env.conf（空格分隔的百分号编码 URL）
URLS=($PROBE_URLS)

api() { curl -s -m 3 -H "Authorization: Bearer $SECRET" "http://$API_HOST:$API_PORT$1"; }

# 精确定位 sing-box 主进程 PID：只读 /proc/*/exe，避免 pidof/ps|grep 把
# /bin/sh -c 包装进程或脚本自身算进去（曾因此误发 HUP 触发双实例抢 cache.db）。
sb_pids() {
	local p exe out=""
	for p in /proc/[0-9]*; do
		exe=$(readlink "$p/exe" 2>/dev/null) || continue
		exe=${exe%' (deleted)'}   # 升级覆盖二进制后旧进程 exe 会带此后缀，剥掉再匹配
		case "$exe" in
			/usr/bin/sing-box|*/sing-box) out="$out ${p##*/}" ;;
		esac
	done
	printf '%s' "${out# }"
}
sb_alive() { [ -n "$(sb_pids)" ]; }
kill_singbox() {
	local x
	for x in $(sb_pids); do kill -9 "$x" 2>/dev/null || true; done
}

step "0) 备份现有 profile / 订阅缓存（$TAG）"
mkdir -p "$COMPAT"
cp "$PROFILE" "$COMPAT/snapshot-$TAG.json"
[ -f auto_nodes.json ] && cp auto_nodes.json "auto_nodes.pre-$TAG.json"
	[ -f auto_udp.json ] && cp auto_udp.json "auto_udp.pre-$TAG.json"
ls -l "$COMPAT/snapshot-$TAG.json"

step "1) 订阅刷新状态"
if [ "$ASSUME" = "1" ]; then
	echo "已由面板/守望者刷新（--assume-updated），跳过 ubus 调用"
else
	for s in "${SUBS[@]}"; do
		sid=$(basename "$s" .json)
		ubus call luci.momo update_subscription "{\"section_id\":\"$sid\"}" || { echo "[warn] sub $sid refresh failed, use local cache" >&2; RBC=$((RBC+1)); }
	done
fi
echo "update=$(uci -q get momo.@subscription[0].update) success=$(uci -q get momo.@subscription[0].success)"

step "2) 读取订阅缓存"
"$PY" - "${SNAPS[@]}" <<'PY'
import sys
sys.path.insert(0, '.')
from yamlmini import load
total = 0
for path in sys.argv[1:]:
    ps = load(path).get('proxies') or []
    total += len(ps)
    print('%s: proxies=%d types=%s' % (path, len(ps), sorted({p.get('type') for p in ps})))
print('proxies total:', total)
PY

step "3) 策略选候选（含昨日幸存节点）"
"$PY" gen.py pick "${SNAPS[@]}" "$CAND"

if [ "$DRY" = "1" ]; then
	step "dry-run：生成候选 profile 后停止"
	build_checked "prof.cand-$TAG.json" build "${SNAPS[@]}" "prof.cand-$TAG.json" --pool "$CAND" || {
		echo "!! 所有 schema 档位均 check 失败，dry-run 终止"
		exit 1
	}
	echo "文件：${SNAPS[*]} / $CAND / prof.cand-$TAG.json（未部署）"
	exit 0
fi

deploy() { # $1 = profile, $2 = label
	local p="$1" label="$2"
	cp "$p" /tmp/profile.deploy.json
	if ! "$SINGBOX_BIN" check -c /tmp/profile.deploy.json >/dev/null 2>&1; then
		echo "!! sing-box check failed: $label（保持线上配置不变）"
		return 1
	fi
	# 启动最长等 45s；期间打部署锁，避免 guard.sh 把重启中的 core 判死再重启
	touch "$DEPLOY_LOCK"
	cp /tmp/profile.deploy.json "$PROFILE"
	"$INIT" stop >/dev/null 2>&1 || true
	sleep 3
	kill_singbox
	sleep 2
	echo "  [keep] cache.db retained (store_fakeip persistence on)"
	"$INIT" start >/dev/null 2>&1 || true
	local i=0
	while [ "$i" -lt 45 ]; do
		if sb_alive && curl -s -m 2 -o /dev/null -H "Authorization: Bearer $SECRET" "http://$API_HOST:$API_PORT/version"; then
			break
		fi
		i=$((i + 3))
		sleep 3
	done
	sleep 3
	rm -f "$DEPLOY_LOCK"
	echo "$label PID=$(sb_pids) api_wait=${i}s"
	[ "$i" -lt 45 ]
}

rollback() {
	# 必须 stop → kill 孤儿 → 清 cache → start：restart 会漏杀旧核造成双实例抢 tun
	echo "!! 回滚到 pre-$TAG"
	touch "$DEPLOY_LOCK"
	cp "$COMPAT/snapshot-$TAG.json" "$PROFILE"
	"$INIT" stop >/dev/null 2>&1 || true
	sleep 3
	kill_singbox
	sleep 2
	echo "  [keep] cache.db retained (store_fakeip persistence on)"
	"$INIT" start >/dev/null 2>&1 || true
	sleep 10
	rm -f "$DEPLOY_LOCK"
	echo "rollback PID=$(sb_pids)"
}

# 动过线上配置后任何异常退出都自动回滚
DEPLOY_STAGE=0
on_exit() {
	rc=$?
	if [ "$rc" -ne 0 ] && [ "$DEPLOY_STAGE" -ge 1 ]; then
		rollback || true
	fi
	# 收尾：别把部署锁留在 /tmp
	rm -f "$DEPLOY_LOCK"
}
trap on_exit EXIT
# 抢占式重建会 TERM 整个进程组；EXIT trap 在 SIGTERM 下 rc=0 不回滚，
# 这里显式接管 TERM/INT，标记失败让 on_exit 走回滚。
on_signal() { trap - TERM INT; exit 130; }
trap on_signal TERM INT

if [ "$SKIP_MEASURE" = "0" ]; then
	step "4) 部署候选池用于实测（PROXY 先挂前 10 个候选，测量期间不断网）"
	"$PY" - "$CAND" "safepool-$TAG.json" <<'PY'
import json
import sys
c = json.load(open(sys.argv[1], encoding='utf-8'))[:10]
json.dump([x['name'] for x in c], open(sys.argv[2], 'w', encoding='utf-8'),
          ensure_ascii=False, indent=1)
print('safepool:', len(c))
PY
	build_checked "prof.cand-$TAG.json" build "${SNAPS[@]}" "prof.cand-$TAG.json" --pool "safepool-$TAG.json" || exit 1
	DEPLOY_STAGE=1
	deploy "prof.cand-$TAG.json" "candidate" || exit 1

	CN=$("$PY" -c "import json;print(len(json.load(open('$CAND'))))")
	"$PY" gen.py tsv "$CAND" "cand-$TAG.tsv"
	if [ "${STEPWISE:-1}" = "1" ] && [ -x "$BASE/measure_step.sh" ]; then
		step "5) 阶梯式实测（${CN} 候选中跳过 dead 清单节点 → 其余跑 ${#URLS[@]} URL，每 ${REVIVE_EVERY:-7} 轮全量复活一次）"
		DEAD_REF="$BASE/dead-all.json"
		[ -f "$DEAD_REF" ] || DEAD_REF=""
		sh "$BASE/measure_step.sh" "cand-$TAG.tsv" "$SECRET" "$MEAS" "$DEAD_REF" "${URLS[@]}"
	else
		step "5) 串行实测（${CN} 个候选 × ${#URLS[@]} URL，约 15–25 分钟）"
		sh "$BASE/measure.sh" "cand-$TAG.tsv" "$SECRET" "${URLS[@]}"
		cp /tmp/measure.tsv "$MEAS"
	fi

	# 三次全失败的节点：从最终 profile 的 outbounds 中彻底剔除（测量阶段仍需全节点，以便日后恢复可被重新发现）
	"$PY" gen.py dead "$MEAS" "$DEAD"

	step "6) 延迟评分（初筛合格池）"
	if ! "$PY" gen.py score "$MEAS" --candidates "$CAND" --out "pool.delay-$TAG.json"; then
		echo "!! 延迟合格不足30，尝试并入上一轮幸存节点补足（本轮实测仍可达者）"
		if [ -f "auto_nodes.pre-$TAG.json" ]; then
			"$PY" "$BASE/merge_pool.py" "auto_nodes.pre-$TAG.json" "$MEAS" "pool.delay-$TAG.json" "pool.delay-$TAG.json" 1 40
		fi
		DELAY_N=$("$PY" -c "import json;print(len(json.load(open('pool.delay-$TAG.json'))))")
		echo "合并后延迟池: $DELAY_N 个"
		if [ "$DELAY_N" -lt 6 ]; then
			echo "!! 合并后仍仅 $DELAY_N 个，拒绝部署未实测池"
			exit 1
		fi
	fi

	step "6.5) 带宽实测（仅合格节点，用于高速池筛选）"
	BW="bw-$TAG.tsv"
	if "$PY" "$BASE/measure_bw.py" "pool.delay-$TAG.json" "$SECRET" "$BW"; then
		echo "带宽数据: $BW"
	else
		echo "!! 带宽实测异常，退回纯延迟选池"
		rm -f "$BW"
	fi

	step "6.6) 按延迟+带宽选最终池（含 UDP 池）"
	SCORE_RC=0
	"$PY" gen.py score "$MEAS" --candidates "$CAND" --bw "$BW" --out auto_nodes.json --udp-out auto_udp.json || SCORE_RC=$?
	if [ "$SCORE_RC" -ne 0 ]; then
		echo "!! 带宽筛选后不足(rc=$SCORE_RC)，退回纯延迟选池"
		"$PY" gen.py score "$MEAS" --candidates "$CAND" --out auto_nodes.json --udp-out auto_udp.json || true
	fi
	# 关键：score 因 min_pool_ok 门槛失败时仍会写出文件，后续 6.65 会并入上一轮幸存节点补足
else
	step "4) 跳过实测，直接策略选池"
	"$PY" - "$CAND" <<'PY'
import json
import sys
json.dump([c['name'] for c in json.load(open(sys.argv[1]))],
          open('auto_nodes.json', 'w'), ensure_ascii=False, indent=1)
print('auto_nodes.json <- candidates')
PY
fi


	step "6.65) 合并上一轮幸存节点（本轮实测仍可达者补回，避免优质节点误淘汰）"
	if [ "$SKIP_MEASURE" = "0" ] && [ -f "auto_nodes.pre-$TAG.json" ]; then
		MERGED="auto_nodes.merged-$TAG.json"
		if "$PY" "$BASE/merge_pool.py" "auto_nodes.pre-$TAG.json" "$MEAS" auto_nodes.json "$MERGED" 1 40; then
			BEFORE=$("$PY" -c "import json;print(len(json.load(open('auto_nodes.json'))))")
			cp "$MERGED" auto_nodes.json
			AFTER=$("$PY" -c "import json;print(len(json.load(open('auto_nodes.json'))))")
			echo "合并池: $BEFORE -> $AFTER"
		else
			echo "!! 合并步骤异常，沿用本轮 score 结果" >&2
		fi
	fi
step "6.7) 真实 youtube 首页测速（剔除慢节点，阈值 ${YT_THR:-2.5}s）"
if [ "$SKIP_MEASURE" = "0" ]; then
	"$PY" "$BASE/yt_real.py" auto_nodes.json "${YT_THR:-2.5}" "${YT_MIN_KEEP:-6}" || echo "!! youtube 实测失败，保留 score 结果"
fi

step "7) 生成并部署最终 profile"
BUILD_ARGS=()
[ -f "$DEAD" ] && BUILD_ARGS+=(--dead "$DEAD")
build_checked "$PROF" build "${SNAPS[@]}" "$PROF" "${BUILD_ARGS[@]}" || exit 1
CNT=$("$PY" -c "import json;d=json.load(open('$PROF'));a=[o for o in d['outbounds'] if o.get('tag')=='AUTO'];print(len(a[0]['outbounds']) if a else 0)")
if [ "$CNT" -lt 6 ]; then
	echo "!! AUTO 成员仅 $CNT 个，拒绝部署未实测池"
	exit 1
fi
echo "AUTO 成员: $CNT"
DEPLOY_STAGE=1
deploy "$PROF" "final" || exit 1
DEPLOY_STAGE=0   # 最终配置已上线，后续失败不再回滚

step "8) 验证"
echo "PROXY=$(api /proxies/PROXY | grep -o '\"now\": *\"[^\"]*\"' | head -1)"
echo "AUTO=$(api /proxies/AUTO | grep -o '\"now\": *\"[^\"]*\"' | head -1)"
for u in https://www.gstatic.com/generate_204 https://cp.cloudflare.com/generate_204; do
	curl -s -o /dev/null -m 20 -x "http://$API_HOST:$MIXED_PORT" -w "$u total=%{time_total} code=%{http_code}\n" "$u" || true
done
tail -2 /var/log/momo/guard.log 2>/dev/null || true
cp "$PROF" profile.current.json

# 清理旧产物：工作文件留 14 天，compat 备份留 60 天
find "$BASE" -maxdepth 1 -type f \( -name 'sub-*.yaml' -o -name 'cand-*.json' -o -name 'cand-*.tsv' \
	-o -name 'measure-*.tsv' -o -name 'profile.*.json' -o -name 'prof.cand-*.json' \
	-o -name 'safepool-*.json' -o -name 'dead-*.json' -o -name 'auto_nodes.pre-*.json' -o -name 'auto_udp.pre-*.json' \) -mtime +14 -delete 2>/dev/null || true
find "$COMPAT" -type f -mtime +"$COMPAT_KEEP" -delete 2>/dev/null || true

echo
echo "完成：${SNAPS[*]} / $CAND / $MEAS / $PROF"
