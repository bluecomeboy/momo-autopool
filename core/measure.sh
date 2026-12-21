#!/bin/sh
# 在路由器上串行测延迟（必须串行：M7621 并发测会把所有节点测成 1s+）
# usage: measure.sh <tsv: enc<TAB>name> <api_secret> <url1_encoded> [url2_encoded ...]
# 输出 /tmp/measure.tsv:  url_idx<TAB>name<TAB>delay|ERR
TSV="$1"
SECRET="$2"
shift 2

API="http://127.0.0.1:9090"
K="Authorization: Bearer $SECRET"
OUT=/tmp/measure.tsv
: > "$OUT"

i=0
for U in "$@"; do
	i=$((i + 1))
	while IFS="$(printf '\t')" read -r enc nm; do
		[ -n "$enc" ] || continue
		r=$(curl -s -m 8 -H "$K" "$API/proxies/$enc/delay?timeout=3000&url=$U")
		case "$r" in
			*'"delay":'*) d=$(printf '%s' "$r" | sed 's/.*"delay":\([0-9]*\).*/\1/') ;;
			*) d=ERR ;;
		esac
		printf '%s\t%s\t%s\n' "$i" "$nm" "$d" >> "$OUT"
	done < "$TSV"
done
echo "measured $(wc -l < "$OUT") rows -> $OUT"
