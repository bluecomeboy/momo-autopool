#!/bin/sh
# 阶梯式实测（dead 跳过 + 定期复活）：
#   候选里属于 dead 清单的节点跳过实测、直接补 ERR 三行（保持 tsv 格式兼容，
#   score 淘汰、dead 继续入清单）；其余节点跑完整 URL 集。
#   每 REVIVE_EVERY 轮（默认 7）做一次全量实测，让恢复的节点可被重新发现。
# 实测依据：265 候选里 131 个(49%)在 dead 清单，本轮仅 2 个复活 -> 常规轮省约一半探测。
# usage: measure_step.sh <cand.tsv> <secret> <out.tsv> <dead.json> <url1> <url2> <url3> ...
BASE=$(cd "$(dirname "$0")" && pwd)
PYTHON=${PYTHON:-python3}
[ -x "$BASE/measure.sh" ] || { echo "!! measure.sh not found in $BASE" >&2; exit 2; }
CAND="$1"; SECRET="$2"; OUT="$3"; DEAD_JSON="$4"
shift 4
URLS="$@"
[ -n "$URLS" ] || { echo "!! no probe URLs given" >&2; exit 2; }

COUNTER="$BASE/revive-counter"
REVIVE_EVERY=${REVIVE_EVERY:-7}

# 复活轮判定
MODE=skip
if [ -f "$COUNTER" ]; then
	N=$(cat "$COUNTER" 2>/dev/null); case "$N" in ''|*[!0-9]*) N=0;; esac
else
	N=0
fi
if [ "$N" -ge "$REVIVE_EVERY" ]; then MODE=full; fi

# 生成待测 tsv：MODE=skip 时剔除 dead 节点
WORK=/tmp/measure_work.tsv
if [ "$MODE" = "skip" ] && [ -f "$DEAD_JSON" ]; then
	"$PYTHON" - "$CAND" "$DEAD_JSON" "$WORK" <<'PY'
import json, sys, urllib.parse
dead = set(json.load(open(sys.argv[2], encoding='utf-8')))
out = open(sys.argv[3], 'w', encoding='utf-8', newline='\n')
n = 0
for line in open(sys.argv[1], encoding='utf-8'):
    p = line.rstrip('\n').split('\t')
    if len(p) < 2: continue
    if p[1] in dead:
        continue
    out.write(line); n += 1
out.close()
print('  skip dead, to measure:', n)
PY
else
	cp "$CAND" "$WORK"
	echo "  full-revive round, to measure: $(wc -l < "$WORK")"
fi

# 完整实测待测节点（先清空 measure.sh 的输出，避免残留数据污染）
: > "$OUT"
: > /tmp/measure.tsv
if [ -s "$WORK" ]; then
	sh "$BASE/measure.sh" "$WORK" "$SECRET" $URLS >/dev/null
	cp /tmp/measure.tsv "$OUT"
fi

# 跳过者补 ERR 三行（按 URL 数）
if [ "$MODE" = "skip" ] && [ -f "$DEAD_JSON" ]; then
	NU=$(printf '%s\n' $URLS | wc -l)
	"$PYTHON" - "$CAND" "$DEAD_JSON" "$OUT" "$NU" <<'PY'
import json, sys
dead = set(json.load(open(sys.argv[2], encoding='utf-8')))
out = open(sys.argv[3], 'a', encoding='utf-8', newline='\n')
nu = int(sys.argv[4])
n = 0
for line in open(sys.argv[1], encoding='utf-8'):
    p = line.rstrip('\n').split('\t')
    if len(p) < 2: continue
    if p[1] in dead:
        for i in range(1, nu + 1):
            out.write('%d\t%s\tERR\n' % (i, p[1]))
        n += 1
out.close()
print('  skipped dead nodes:', n)
PY
fi

# 更新计数器
if [ "$MODE" = "full" ]; then
	echo 0 > "$COUNTER"
else
	echo $((N + 1)) > "$COUNTER"
fi
echo "stepwise: mode=$MODE counter=$N/$REVIVE_EVERY"
echo "measured $(wc -l < "$OUT") rows -> $OUT"
