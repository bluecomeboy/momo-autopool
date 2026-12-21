#!/usr/bin/env python3
"""Measure real download bandwidth per node by switching the PROXY selector.

usage: measure_bw.py <pool.json> <secret> [out.tsv]

env:
  MOMO_BW_URL      speed-test URL (default: cachefly 5MB)
  MOMO_BW_TIMEOUT  per-node curl timeout seconds (default 15)
  MOMO_BW_MIN_MB   minimum bytes to consider a valid sample (default 1MB)
"""
import json
import os
import subprocess
import sys
import time

if len(sys.argv) < 3:
    print('usage: measure_bw.py <pool.json> <secret> [out.tsv]', file=sys.stderr)
    raise SystemExit(2)

pool_path = sys.argv[1]
sec = sys.argv[2]
out_path = sys.argv[3] if len(sys.argv) > 3 else '/tmp/measure_bw.tsv'

URL = os.environ.get('MOMO_BW_URL', 'https://cachefly.cachefly.net/5mb.test')
TIMEOUT = os.environ.get('MOMO_BW_TIMEOUT', '15')
MIN_MB = float(os.environ.get('MOMO_BW_MIN_MB', '0.5'))

API = 'http://127.0.0.1:9090'

pool = json.load(open(pool_path, encoding='utf-8'))
print('bandwidth test: %d nodes  url=%s timeout=%ss' % (len(pool), URL, TIMEOUT), flush=True)


def switch(name):
    body = json.dumps({'name': name}, ensure_ascii=False)
    subprocess.run(['curl', '-s', '-m', '6', '-X', 'PUT',
                    '-H', 'Authorization: Bearer ' + sec,
                    '-H', 'Content-Type: application/json',
                    '-d', body, API + '/proxies/PROXY'],
                   capture_output=True)


def sample():
    r = subprocess.run(['curl', '-x', 'http://127.0.0.1:7891', '-sS',
                        '-m', TIMEOUT, '-o', '/dev/null',
                        '-w', '%{size_download}|%{speed_download}', URL],
                       capture_output=True, text=True)
    txt = (r.stdout or '').strip()
    parts = txt.split('|')
    if len(parts) != 2:
        return 0, 0.0
    try:
        return int(float(parts[0])), float(parts[1])
    except ValueError:
        return 0, 0.0


rows = []
with open(out_path, 'w', encoding='utf-8') as f:
    for i, name in enumerate(pool, 1):
        switch(name)
        time.sleep(0.4)
        size, spd = sample()
        mb = size / 1048576.0
        kb = int(spd / 1024.0)
        if mb < MIN_MB:
            kb = 0
        f.write('%s\t%d\n' % (name, kb))
        f.flush()
        print('  [%3d/%3d] %6d KB/s  %5.2f MB  %s' % (
            i, len(pool), kb, mb,
            name.encode('ascii', 'backslashreplace').decode()[:44]), flush=True)
        rows.append(kb)

# put PROXY back on AUTO
switch('AUTO')

good = sum(1 for k in rows if k > 0)
print('done: %d/%d nodes usable -> %s' % (good, len(rows), out_path))
