#!/usr/bin/env python3
"""Merge last round's surviving nodes into the freshly scored pool.

Idea: a node that was good last round but merely had a bad measurement this
round should not be thrown away.  We keep it if this round's TSV shows at
least one successful probe.  Names are re-resolved through norm_name() so
that a changed load-marker suffix does not break the match, and the name
written into the output is the CURRENT subscription's exact tag (required by
gen.py build, which filters pool names against the profile's outbound tags).

Usage:
    merge_pool.py PREV_JSON MEAS_TSV CURRENT_JSON OUT_JSON [min_hit] [max_add]

    PREV_JSON    auto_nodes.pre-<TAG>.json  (pool before this round)
    MEAS_TSV     measure-<TAG>.tsv          (url_idx, name, delay|ERR)
    CURRENT_JSON auto_nodes.json            (freshly scored pool)
    OUT_JSON     output (usually auto_nodes.json itself)
    min_hit      minimum successful probes this round (default 1)
    max_add      cap on merged-in nodes (default 12, 0 = unlimited)
"""
import json
import re
import sys


def norm(name):
    """Strip the volatile load marker: 'X|12%|YT' -> 'X|YT'."""
    return re.sub(r'\|\d+%', '', name or '')


def load_json(path, default):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except Exception:
        return default


def main(argv):
    if len(argv) < 4:
        print('usage: merge_pool.py PREV_JSON MEAS_TSV CURRENT_JSON OUT_JSON [min_hit] [max_add]',
              file=sys.stderr)
        return 2

    prev_path, meas_path, cur_path, out_path = argv[:4]
    min_hit = int(argv[4]) if len(argv) > 4 else 1
    max_add = int(argv[5]) if len(argv) > 5 else 12

    prev = load_json(prev_path, [])
    cur = load_json(cur_path, [])
    if not isinstance(prev, list):
        prev = []
    if not isinstance(cur, list):
        cur = []

    # current round: exact name -> (success count, best delay, total probes)
    hits = {}
    try:
        with open(meas_path, encoding='utf-8') as f:
            for line in f:
                parts = line.rstrip('\r\n').split('\t')
                if len(parts) < 3:
                    continue
                name, val = parts[1], parts[2].strip()
                if not name:
                    continue
                ok = val.isdigit()
                delay = int(val) if ok else 99999
                h = hits.setdefault(name, [0, 99999, 0])
                h[2] += 1
                if ok:
                    h[0] += 1
                    h[1] = min(h[1], delay)
    except Exception as e:
        print('merge_pool: cannot read meas %s: %s' % (meas_path, e), file=sys.stderr)
        return 0

    # norm_name -> best (exact name, success count, best delay) in THIS round
    by_norm = {}
    for exact, (n_ok, best, n_total) in hits.items():
        k = norm(exact)
        cand = (exact, n_ok, best)
        if k not in by_norm or (cand[1], -cand[2]) > (by_norm[k][1], -by_norm[k][2]):
            by_norm[k] = cand

    have = {norm(n) for n in cur}
    add = []
    for old in prev:
        k = norm(old)
        if k in have:
            continue
        c = by_norm.get(k)
        if not c or c[1] < min_hit:
            continue
        add.append(c)
        have.add(k)

    # strongest first (more successful probes, then lower delay)
    add.sort(key=lambda x: (-x[1], x[2]))
    if max_add > 0:
        add = add[:max_add]

    merged = list(cur) + [c[0] for c in add]
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(merged, f, ensure_ascii=False, indent=1)

    print('merge_pool: prev=%d cur=%d merged=%d (added %d, min_hit=%d cap=%d)'
          % (len(prev), len(cur), len(merged), len(add), min_hit, max_add))
    for exact, n_ok, best in add[:20]:
        print('  + ok=%d/%d best=%dms %s' % (n_ok, hits[exact][2], best, exact))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
