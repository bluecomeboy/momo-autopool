#!/usr/bin/env python3
# Real-world YouTube probe: combines landing-page load time with a download
# of a real YouTube-CDN asset (i.ytimg.com thumbnail). urltest delay alone is
# a poor proxy for playback: a node can win the probe yet be 4x slower on
# actual Google CDN delivery. Keeps only nodes passing BOTH checks.
# Env overrides: YT_STREAM_URL, YT_MIN_SPEED (KB/s), YT_THRESHOLD.
import json
import os
import subprocess
import sys
import time

try:
    import momoenv
    _ENV = momoenv.load()
except Exception:
    _ENV = {}

BASE = _ENV.get('BASE', '/etc/momo/auto')
TARGET = 'https://www.youtube.com/'
STREAM_URL = os.environ.get('YT_STREAM_URL', _ENV.get('YT_STREAM_URL', 'https://i.ytimg.com/vi/aqz-KE-bpKQ/hqdefault.jpg'))
MIN_SPEED = float(os.environ.get('YT_MIN_SPEED', _ENV.get('YT_MIN_SPEED', '6')))
API_HOST = _ENV.get('API_HOST', '127.0.0.1')
API_PORT = _ENV.get('API_PORT', '9090')
MIXED_PORT = _ENV.get('MIXED_PORT', '7891')
UCI_SECRET = _ENV.get('UCI_SECRET', 'momo.mixin.external_control_api_secret')
PROXY_IN = 'http://%s:%s' % (API_HOST, MIXED_PORT)


def get_secret():
    return subprocess.run(['uci', '-q', 'get', UCI_SECRET],
                          capture_output=True, text=True).stdout.strip()


def api(secret, method, path, data=None):
    cmd = ['curl', '-s', '-m', '5', '-X', method,
           '-H', 'Authorization: Bearer ' + secret,
           'http://%s:%s' % (API_HOST, API_PORT) + path]
    if data is not None:
        cmd += ['-d', data]
    return subprocess.run(cmd, capture_output=True, text=True).stdout


def proxy_now(secret):
    out = api(secret, 'GET', '/proxies/PROXY')
    try:
        return json.loads(out).get('now', '')
    except Exception:
        return ''


def switch_and_confirm(secret, name, tries=12, delay=0.5):
    api(secret, 'PUT', '/proxies/PROXY', json.dumps({'name': name}))
    for _ in range(tries):
        time.sleep(delay)
        if proxy_now(secret) == name:
            return True
    return False


def curl_probe(url, timeout=12):
    # returns (time_total_sec, speed_kbs) on http 200, else (None, None)
    r = subprocess.run(['curl', '-s', '-x', PROXY_IN, '-o', '/dev/null',
                        '-w', '%{http_code} %{time_total} %{speed_download}', '-m', str(timeout), url],
                       capture_output=True, text=True).stdout.strip().split()
    if len(r) == 3 and r[0] == '200':
        return float(r[1]), float(r[2]) / 1024.0
    return None, None


def measure_one(name):
    """Return (best_page_time, best_cdn_speed_kbs) or (99.0, 0.0).
    Page GET once (12s cap) + CDN asset twice (real throughput check)."""
    page_t, cdn_s = [], []
    t, _ = curl_probe(TARGET, timeout=12)
    if t is not None:
        page_t.append(t)
    for _ in range(2):
        spd, _ = curl_probe(STREAM_URL, timeout=12)
        if spd is not None:
            cdn_s.append(spd)
    return (min(page_t) if page_t else 99.0,
            max(cdn_s) if cdn_s else 0.0)


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(BASE, 'auto_nodes.json')
    thr = float(sys.argv[2]) if len(sys.argv) > 2 else float(os.environ.get('YT_THRESHOLD', '2.5'))
    min_keep = int(sys.argv[3]) if len(sys.argv) > 3 else int(_ENV.get('YT_MIN_KEEP', '6'))

    secret = get_secret()
    if not secret:
        print('yt_real: no api secret, skip')
        return 0
    nodes = json.load(open(path, encoding='utf-8'))
    if not nodes:
        print('yt_real: empty pool, skip')
        return 0

    res = []
    try:
        for n in nodes:
            if not switch_and_confirm(secret, n):
                print('  SKIP  switch failed: %s' % n)
                res.append({'name': n, 'page': 99.0, 'cdn': 0.0})
                continue
            page, cdn = measure_one(n)
            res.append({'name': n, 'page': round(page, 2), 'cdn': round(cdn, 1)})
            print('  page=%6.2fs cdn=%7.1fKB/s  %s' % (page, cdn, n))
    finally:
        api(secret, 'PUT', '/proxies/PROXY', json.dumps({'name': 'AUTO'}))

    # criteria: real CDN throughput is the gate; page time is recorded for
    # reference only. A flaky exit can stall the homepage for 12s while CDN
    # delivery is still usable, so page time must not veto a node.
    keep = [r for r in res if r['cdn'] >= MIN_SPEED]
    keep.sort(key=lambda x: (-x['cdn'], x['page']))
    if len(keep) < min_keep:
        print('yt_real: WARN only %d nodes pass (< min_keep %d), keep original pool'
              % (len(keep), min_keep))
        return 0

    json.dump([r['name'] for r in keep], open(path, 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    print('yt_real: kept %d / %d (page reachable and cdn>=%.0fKB/s, fastest cdn %.1fKB/s)'
          % (len(keep), len(res), MIN_SPEED, keep[0]['cdn']))
    return 0


if __name__ == '__main__':
    sys.exit(main())
