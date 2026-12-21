#!/usr/bin/env python3
"""Clash(mihomo) subscription -> sing-box full config for momo (OpenWrt).

Sub-commands
------------
build <sub> <out>   convert subscription to profile; AUTO pool chosen by:
                    --pool FILE (explicit list / candidates.json) > auto_nodes.json
                    (still valid names) > policy auto-pick
pick  <sub> <out>   policy-based candidate list for latency measurement
tsv   <cand> <out>  percent-encoded "enc<TAB>name" lines for the router shell loop
score <meas>        measurement TSV (url_idx, name, delay|ERR) -> auto_nodes.json
dead  <meas> <out>  nodes whose every measurement failed -> exclusion JSON list

Legacy: `gen.py sub.yaml out.json` == `gen.py build sub.yaml out.json`
"""
import json
import sys
import re
import os
import argparse
import urllib.parse
from yamlmini import load

# ---- adaptation layer ----
import os as _os
try:
    import momoenv as _me
    _ENV = _me.load()
except Exception:
    _ENV = {}
RULES_DIR = _ENV.get('RULES', '/etc/momo/rules')

# ---- sing-box schema 档位：最小版本适配（只开关非必需字段，不动选池/分流）----
# v14          : 1.14.x 全字段（experimental.cache_file + 完整 utls 指纹白名单）
# v2           : 去 cache_file，utls 指纹收敛为通用 chrome
# conservative : 去 cache_file，完全不写 utls（core 用默认指纹）
SCHEMA_TIERS = ('v14', 'v2', 'conservative')


def detect_version(bin_path=None):
    """Return 'X.Y.Z' from `sing-box version`; env MOMO_SINGBOX_VERSION wins."""
    forced = os.environ.get('MOMO_SINGBOX_VERSION', '').strip()
    if forced:
        return forced
    exe = bin_path or os.environ.get('MOMO_SINGBOX_BIN') or '/usr/bin/sing-box'
    try:
        import subprocess
        out = subprocess.run([exe, 'version'], capture_output=True, text=True, timeout=5)
        text = out.stdout or out.stderr or ''
        m = re.search(r'(\d+)\.(\d+)(?:\.(\d+))?', text)
        if not m:
            return ''
        return '%s.%s%s' % (m.group(1), m.group(2),
                            ('.' + m.group(3)) if m.group(3) else '')
    except Exception:
        return ''


def pick_tier(mode='auto', version=None):
    """auto: 1.14.x->v14, >=2->v2, unknown->conservative; explicit passes through."""
    if mode in SCHEMA_TIERS:
        return mode
    v = version if version is not None else detect_version()
    m = re.match(r'(\d+)\.(\d+)', v or '')
    if not m:
        return 'conservative'
    major, minor = int(m.group(1)), int(m.group(2))
    if major >= 2:
        return 'v2'
    if major == 1 and minor >= 14:
        return 'v14'
    return 'conservative'


def load_subs(paths):
    """Merge proxies from multiple subscriptions; dedupe by type/server/port.

    A single physical node often appears several times under different names
    (load markers, region tags).  Keying on name let all those copies through,
    so the key is now the (type, server, port) triple.  The first occurrence
    wins; later aliases are dropped.
    """
    if isinstance(paths, str):
        paths = [paths]
    base = None
    seen, proxies = set(), []
    for p in paths:
        doc = load(p)
        if base is None:
            base = doc
        for n in doc.get('proxies') or []:
            key = (str(n.get('type', '')), str(n.get('server', '')),
                   str(n.get('port', '')))
            if key in seen:
                continue
            seen.add(key)
            proxies.append(n)
    out = dict(base or {})
    out['proxies'] = proxies
    return out

POLICY_PATH = 'pool_policy.json'

# clash client-fingerprint -> sing-box uTLS 指纹（不在这里的值一律丢弃，否则 check 失败）
UDLT_FP = {
    'chrome': 'chrome', 'firefox': 'firefox', 'edge': 'edge', 'safari': 'safari',
    '360': '360', 'qq': 'qq', 'ios': 'ios', 'android': 'android',
    'random': 'random', 'randomized': 'randomized',
    'chrome-120': 'chrome', 'chrome-133': 'chrome',
}

FLAG_REGION = {
    '\U0001F1ED\U0001F1F0': 'HK', '\U0001F1F8\U0001F1EC': 'SG',
    '\U0001F1EF\U0001F1F5': 'JP', '\U0001F1E9\U0001F1EA': 'DE',
    '\U0001F1EA\U0001F1F8': 'ES', '\U0001F1F9\U0001F1FC': 'TW',
    '\U0001F1FA\U0001F1F8': 'US', '\U0001F1EC\U0001F1E7': 'GB',
    '\U0001F1F3\U0001F1F1': 'NL', '\U0001F1F7\U0001F1F4': 'RO',
    '\U0001F1E8\U0001F1E6': 'CA', '\U0001F1EB\U0001F1F7': 'FR',
    '\U0001F1F9\U0001F1ED': 'TH', '\U0001F1F2\U0001F1FD': 'MX',
    '\U0001F1E6\U0001F1F8': 'AS', '\U0001F1E8\U0001F1F3': 'CN',
}

DEFAULT_POLICY = {
    'pool_size': 10,
    'regions': {'HK': 6, 'SG': 8, 'JP': 5, 'DE': 5, 'ES': 3, 'TW': 2,
                'US': 4, 'GB': 2, 'NL': 2, 'RO': 2},
    'max_pool_per_region': {'HK': 2, 'SG': 4, 'JP': 2, 'DE': 3, 'ES': 2, 'TW': 1,
                            'US': 3, 'GB': 2, 'NL': 2, 'RO': 2},
    'types': ['ss', 'http', 'vless', 'trojan', 'anytls', 'hysteria2', 'vmess'],
    'type_rank': {'ss': 0, 'http': 1, 'trojan': 2, 'vless': 3,
                  'anytls': 4, 'hysteria2': 5, 'vmess': 6},
    'max_load_pct': 40,
    'exclude_name_patterns': ['Local ISP', '\U0001F1E8\U0001F1F3'],
    'min_success': 3,
    'max_avg_delay_ms': 2400,
    'fail_penalty_ms': 900,
    'urltest': {'url': 'https://www.youtube.com/',
                'interval': '2m', 'tolerance': 400},
    # DNS 全局出口：境外域名（含 HTTPS/SVCB 等非 A 查询）经代理走加密 DoH，
    # 避免 browserleaks 之类站点用 HTTPS 查询类型探测到运营商 DNS 造成泄漏。
    # 国内域名仍由 doh-cn 本地解析，不绕代理。设 dns_global=false 可回退旧行为。
    'dns_global': True,
    'dns_global_server': 'https://cloudflare-dns.com/dns-query',
    'dns_global_server_name': 'cloudflare-dns.com',
    'dns_global_detour': 'PROXY',
    # 这些域名必须走代理，即便 geosite-cn 误把它们收录为国内域名
    # （browserleaks.com 被 geosite-cn.srs 命中导致 IP 直连泄漏）。
    'dns_force_proxy_domains': [
        'browserleaks.com', 'browserleaks.org', 'browserleaks.net',
    ],
}


def load_policy(path=None):
    pol = json.loads(json.dumps(DEFAULT_POLICY))
    path = path or POLICY_PATH
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f:
            pol.update(json.load(f))
    return pol


def region_of(name):
    m = re.search(r'([\U0001F1E6-\U0001F1FF]{2})', name or '')
    return FLAG_REGION.get(m.group(1), '??') if m else '??'


def load_pct(name):
    m = re.search(r'\|(\d+)%', name or '')
    return int(m.group(1)) if m else 0


def norm_name(name):
    """Strip the volatile load marker: 'X|12%|YT' -> 'X|YT'."""
    return re.sub(r'\|\d+%', '', name or '')


def node_ok(p, pol):
    """Cheap pre-filter before conversion/latency test."""
    name = p.get('name') or ''
    typ = (p.get('type') or '').lower()
    srv = str(p.get('server') or '')
    if not name or typ not in set(pol['types']):
        return False
    if not srv or not p.get('port'):
        return False
    if srv.startswith(('10.', '127.', '192.168.', '172.16.', '0.0.0.0', 'localhost')):
        return False
    for pat in pol.get('exclude_name_patterns') or []:
        if pat and pat in name:
            return False
    if load_pct(name) > int(pol.get('max_load_pct', 100)):
        return False
    ob, _ = conv(p)
    return ob is not None

SKIP = {}


def _num(v):
    if v is None:
        return None
    if isinstance(v, (int, float)):
        return int(v)
    m = re.search(r'\d+', str(v))
    return int(m.group(0)) if m else None


def skip(p, why):
    SKIP.setdefault(why, []).append(p.get('name'))


def tls_block(p, default_sni=True):
    if not p.get('tls'):
        return None
    sni = p.get('sni') or p.get('servername') or (p.get('server') if default_sni else None)
    t = {'enabled': True}
    if sni:
        t['server_name'] = sni
    if p.get('skip-cert-verify'):
        t['insecure'] = True
    alpn = p.get('alpn')
    if alpn:
        t['alpn'] = alpn
    fp = p.get('client-fingerprint')
    if fp:
        # clash 的 "unsafe"/"none" 等在 sing-box 1.14 不是合法 uTLS 指纹，
        # 直接塞进去会让整份配置 check 失败（initialize outbound: unknown uTLS fingerprint）
        fp = UDLT_FP.get(fp.lower())
        if fp:
            t['utls'] = {'enabled': True, 'fingerprint': fp}
    ro = p.get('reality-opts') or {}
    if ro.get('public-key'):
        t['reality'] = {'enabled': True, 'public_key': ro['public-key']}
        if ro.get('short-id'):
            t['reality']['short_id'] = ro['short-id']
        t['utls'] = {'enabled': True,
                     'fingerprint': UDLT_FP.get((p.get('client-fingerprint') or '').lower(), 'chrome')}
    return t


def transport(p):
    net = (p.get('network') or 'tcp').lower()
    if net == 'ws':
        o = p.get('ws-opts') or {}
        tr = {'type': 'ws'}
        if o.get('path'):
            tr['path'] = o['path']
        hdrs = o.get('headers') or {}
        if hdrs:
            tr['headers'] = {k: v for k, v in hdrs.items() if v}
        if o.get('max-early-data'):
            tr['max_early_data'] = o['max-early-data']
        if o.get('early-data-header-name'):
            tr['early_data_header_name'] = o['early-data-header-name']
        return tr
    if net == 'grpc':
        o = p.get('grpc-opts') or {}
        tr = {'type': 'grpc'}
        if o.get('grpc-service-name'):
            tr['service_name'] = o['grpc-service-name']
        return tr
    if net in ('h2', 'http'):
        o = p.get('h2-opts') or p.get('http-opts') or {}
        tr = {'type': 'http'}
        if o.get('path'):
            tr['path'] = o['path'][0] if isinstance(o['path'], list) else o['path']
        host = (o.get('host') or [])
        if host:
            tr['host'] = host if isinstance(host, list) else [host]
        return tr
    if net in ('tcp', ''):
        return None
    if net == 'xhttp':
        return 'UNSUPPORTED'
    return 'UNSUPPORTED'


def conv(p):
    typ = (p.get('type') or '').lower()
    tag = p.get('name')
    srv = str(p.get('server') or '')
    port = p.get('port')
    if not srv or not port:
        return None, 'no server/port'
    if typ == 'ssr':
        return None, 'ssr unsupported'
    if typ in ('ss', 'shadowsocks'):
        ob = {'type': 'shadowsocks', 'tag': tag, 'server': srv, 'server_port': int(port),
              'method': p.get('cipher'), 'password': str(p.get('password') or '')}
        return ob, None
    if typ == 'http':
        ob = {'type': 'http', 'tag': tag, 'server': srv, 'server_port': int(port)}
        if p.get('username') not in (None, '', 'null'):
            ob['username'] = str(p['username'])
        if p.get('password') not in (None, '', 'null'):
            ob['password'] = str(p['password'])
        t = tls_block(p)
        if t:
            ob['tls'] = t
        return ob, None
    if typ in ('socks5', 'socks'):
        ob = {'type': 'socks', 'tag': tag, 'server': srv, 'server_port': int(port), 'version': '5'}
        if p.get('username'):
            ob['username'] = str(p['username'])
        if p.get('password'):
            ob['password'] = str(p['password'])
        t = tls_block(p)
        if t:
            ob['tls'] = t
        return ob, None
    if typ == 'vmess':
        ob = {'type': 'vmess', 'tag': tag, 'server': srv, 'server_port': int(port),
              'uuid': p.get('uuid'), 'security': p.get('cipher') or 'auto',
              'alter_id': int(p.get('alterId') or 0)}
        tr = transport(p)
        if tr == 'UNSUPPORTED':
            return None, 'unsupported transport'
        if tr:
            ob['transport'] = tr
        t = tls_block(p)
        if t:
            ob['tls'] = t
        return ob, None
    if typ == 'vless':
        ob = {'type': 'vless', 'tag': tag, 'server': srv, 'server_port': int(port),
              'uuid': p.get('uuid')}
        if p.get('flow'):
            ob['flow'] = p['flow']
        tr = transport(p)
        if tr == 'UNSUPPORTED':
            return None, 'unsupported transport (%s)' % p.get('network')
        if tr:
            ob['transport'] = tr
        t = tls_block(p)
        if t:
            ob['tls'] = t
        return ob, None
    if typ == 'trojan':
        ob = {'type': 'trojan', 'tag': tag, 'server': srv, 'server_port': int(port),
              'password': str(p.get('password') or '')}
        tr = transport(p)
        if tr == 'UNSUPPORTED':
            return None, 'unsupported transport'
        if tr:
            ob['transport'] = tr
        t = tls_block(p)
        if t:
            ob['tls'] = t
        return ob, None
    if typ == 'hysteria2':
        ob = {'type': 'hysteria2', 'tag': tag, 'server': srv, 'server_port': int(port),
              'password': str(p.get('password') or '')}
        if _num(p.get('up')):
            ob['up_mbps'] = _num(p['up'])
        if _num(p.get('down')):
            ob['down_mbps'] = _num(p['down'])
        if p.get('obfs'):
            ob['obfs'] = {'type': p['obfs'], 'password': str(p.get('obfs-password') or '')}
        t = tls_block(p) or {'enabled': True}
        t.setdefault('alpn', ['h3'])
        ob['tls'] = t
        return ob, None
    if typ == 'hysteria':
        ob = {'type': 'hysteria', 'tag': tag, 'server': srv, 'server_port': int(port)}
        if _num(p.get('up')):
            ob['up_mbps'] = _num(p['up'])
        if _num(p.get('down')):
            ob['down_mbps'] = _num(p['down'])
        auth = p.get('auth-str') or p.get('auth_str') or p.get('auth')
        if auth:
            ob['auth_str'] = str(auth)
        if p.get('obfs'):
            ob['obfs'] = str(p['obfs'])
        t = tls_block(p) or {'enabled': True}
        t.setdefault('alpn', ['h3'])
        ob['tls'] = t
        return ob, None
    if typ == 'anytls':
        ob = {'type': 'anytls', 'tag': tag, 'server': srv, 'server_port': int(port),
              'password': str(p.get('password') or '')}
        t = tls_block(p) or {'enabled': True}
        ob['tls'] = t
        return ob, None
    if typ == 'wireguard':
        return None, 'wireguard endpoint unsupported here'
        ip = p.get('ip')
        if not ip:
            return None, 'wireguard without local ip'
        ob = {'type': 'wireguard', 'tag': tag, 'server': srv, 'server_port': int(port),
              'local_address': ip if isinstance(ip, list) else [str(ip)],
              'private_key': p.get('private-key'), 'peer_public_key': p.get('public-key')}
        if p.get('ipv6'):
            ob['local_address'].append(str(p['ipv6']))
        if p.get('reserved'):
            ob['reserved'] = list(p['reserved'])
        if p.get('mtu'):
            ob['mtu'] = int(p['mtu'])
        return ob, None
    if typ == 'tuic':
        ob = {'type': 'tuic', 'tag': tag, 'server': srv, 'server_port': int(port),
              'uuid': p.get('uuid'), 'password': str(p.get('password') or '')}
        t = tls_block(p) or {'enabled': True}
        ob['tls'] = t
        return ob, None
    return None, 'type %s unsupported' % typ


def pick(doc, pol):
    """Policy-based candidate list: per-region quota, one node per server."""
    quota = pol['regions']
    buckets = {r: [] for r in quota}
    seen_id, seen_name = set(), set()
    for p in doc.get('proxies') or []:
        if not node_ok(p, pol):
            continue
        r = region_of(p['name'])
        if r not in quota:
            continue
        key = ((p.get('type') or '').lower(), str(p.get('server')), str(p.get('port')))
        if key in seen_id or p['name'] in seen_name:
            continue
        seen_id.add(key)
        seen_name.add(p['name'])
        buckets[r].append(p)

    rank = pol.get('type_rank') or {}
    sel = []
    for r, k in quota.items():
        items = sorted(buckets[r], key=lambda p: (
            load_pct(p['name']), rank.get((p.get('type') or '').lower(), 9),
            len(p['name']), p['name']))
        groups, used_srv = {}, set()
        _multi = int(pol.get('allow_multi_server', 0))
        for p in items:
            srv = str(p.get('server'))
            if not _multi and srv in used_srv:
                continue
            used_srv.add(srv)
            groups.setdefault((p.get('type') or '').lower(), []).append(p)
        # 协议轮转：一个区域里 http/trojan/ss 各取一个，避免同一种协议全军覆没时整区失效
        order = sorted(groups, key=lambda t: rank.get(t, 9))
        out = []
        while len(out) < k and any(groups[t] for t in order):
            for t in order:
                if groups[t] and len(out) < k:
                    out.append(groups[t].pop(0))
        sel += out

    # 昨日幸存节点（auto_nodes.json）优先纳入候选：名字每天变，按去负载名找回
    try:
        with open('auto_nodes.json', encoding='utf-8') as f:
            seeds = json.load(f)
    except Exception:
        seeds = []
    by_norm = {}
    for p in doc.get('proxies') or []:
        by_norm.setdefault(norm_name(p['name']), p)
    have = {p['name'] for p in sel}
    for s in seeds if isinstance(seeds, list) else []:
        p = by_norm.get(norm_name(s))
        if p and p['name'] not in have and node_ok(p, pol):
            sel.append(p)
            have.add(p['name'])
    return sel


def candidates_json(sel):
    return [{'name': p['name'], 'type': (p.get('type') or '').lower(),
             'server': str(p.get('server')), 'port': p.get('port'),
             'region': region_of(p['name']), 'load': load_pct(p['name'])}
            for p in sel]


def cmd_pick(subs, out, pol):
    sel = pick(load_subs(subs), pol)
    with open(out, 'w', encoding='utf-8') as f:
        json.dump(candidates_json(sel), f, ensure_ascii=False, indent=1)
    tally = {}
    for c in candidates_json(sel):
        tally[c['region']] = tally.get(c['region'], 0) + 1
    print('candidates:', len(sel), dict(sorted(tally.items())))
    for c in candidates_json(sel):
        print('  %-6s %-6s %3d%% %s' % (c['region'], c['type'], c['load'], c['name']))


def cmd_tsv(cand_path, out):
    data = json.load(open(cand_path, encoding='utf-8'))
    names = [c['name'] if isinstance(c, dict) else c for c in data]
    with open(out, 'w', encoding='utf-8', newline='\n') as f:
        for n in names:
            f.write(urllib.parse.quote(n, safe='') + '\t' + n + '\n')
    print('tsv lines:', len(names))


def score(meas_path, pol, cand_path=None, out='auto_nodes.json', bw_path=None, udp_out=None):
    cand = {}
    if cand_path and os.path.exists(cand_path):
        for c in json.load(open(cand_path, encoding='utf-8')):
            if isinstance(c, dict):
                cand[c['name']] = c
    bw, bw_on = {}, False
    min_bw = float(pol.get('min_bandwidth_kbs', 0) or 0)
    if bw_path and os.path.exists(bw_path) and min_bw > 0:
        bw_on = True
        with open(bw_path, encoding='utf-8') as f:
            for line in f:
                parts = line.rstrip('\r\n').split('\t')
                if len(parts) >= 2 and parts[1].strip().isdigit():
                    bw[parts[0]] = int(parts[1])
    rows = {}
    with open(meas_path, encoding='utf-8') as f:
        for line in f:
            parts = line.rstrip('\r\n').split('\t')
            if len(parts) < 3:
                continue
            _i, name, val = parts[0], parts[1], parts[2].strip()
            rows.setdefault(name, []).append(int(val) if val.isdigit() else None)

    stats = []
    for name, ds in rows.items():
        ok = [d for d in ds if d is not None]
        if not ok:
            continue
        avg = sum(ok) / len(ok)
        meta = cand.get(name) or {}
        st = {'name': name, 'region': meta.get('region') or region_of(name),
              'type': meta.get('type') or '?', 'ok': len(ok), 'total': len(ds),
              'avg': int(avg), 'min': min(ok), 'max': max(ok),
              'score': avg + (len(ds) - len(ok)) * float(pol.get('fail_penalty_ms', 900))}
        st['bw'] = bw.get(name, 0)
        st['ok_delay'] = (len(ok) >= int(pol.get('min_success', 2)) and
                          avg <= float(pol.get('max_avg_delay_ms', 2400)))
        st['qualified'] = (st['ok_delay'] and
                           (not bw_on or bw.get(name, 0) >= min_bw))
        stats.append(st)
    _cap = int(pol.get('max_pool_size', 250))
    _good = sum(1 for s in stats if s['qualified'])
    _floor = min(int(pol.get('min_pool_ok_final', 6)), _cap)
    _tgt = min(_cap, max(_floor, int(pol.get('bw_relax_target', 12))))
    if _good < _floor:
        _add = 0
        for _s in sorted([x for x in stats if not x['qualified'] and x.get('bw', 0) > 0],
                         key=lambda x: (-x.get('bw', 0), x['score'])):
            if _good >= _tgt:
                break
            _s['qualified'] = True
            _good += 1
            _add += 1
        print('NOTE: bw-qualified < floor %d, relaxed +%d by bw desc (target %d)' % (_floor, _add, _tgt))
    if bw_on:
        stats.sort(key=lambda s: (not s['qualified'], -s.get('bw', 0), s['score']))
    else:
        stats.sort(key=lambda s: (not s['qualified'], s['score']))

    caps = pol.get('max_pool_per_region') or {}
    size = int(pol.get('pool_size', 10))
    if size <= 0:
        # 0 / 负数 = 不限（全部合格节点入池），由 max_pool_size 兜底防止爆池
        size = int(pol.get('max_pool_size', 250))
    chosen, per_region = [], {}

    def take(s):
        chosen.append(s)
        per_region[s['region']] = per_region.get(s['region'], 0) + 1

    for s in stats:
        if not s['qualified'] or len(chosen) >= size:
            break
        if per_region.get(s['region'], 0) >= int(caps.get(s['region'], size)):
            continue
        take(s)
    if len(chosen) < size:  # 放宽区域上限，别让池子空着
        for s in stats:
            if len(chosen) >= size:
                break
            if s['qualified'] and s not in chosen:
                take(s)

    with open(out, 'w', encoding='utf-8') as f:
        json.dump([s['name'] for s in chosen], f, ensure_ascii=False, indent=1)

    print('measured %d (dead %d), qualified %d, pool %d' %
          (len(stats), len(rows) - len(stats),
           sum(1 for s in stats if s['qualified']), len(chosen)))
    for s in stats:
        mark = '*' if s in chosen else (' ' if s['qualified'] else 'x')
        print('  %s %-6s %-6s ok=%d/%d avg=%5d min=%5d%s %s' %
              (mark, s['region'], s['type'], s['ok'], s['total'], s['avg'], s['min'],
               (' bw=%5d' % s.get('bw', 0)) if bw_on else '', s['name']))
    if len(chosen) < 2:
        print('WARNING: less than 2 qualified nodes, AUTO disabled')
    floor_key = 'min_pool_ok_final' if bw_on else 'min_pool_ok'
    floor = min(int(pol.get(floor_key, pol.get('min_pool_ok', 6))), size)
    if len(chosen) < floor:
        print('ERROR: only %d qualified (< %d) — refuse to deploy, rollback needed' %
              (len(chosen), floor))
        raise SystemExit(3)

    if udp_out:
        uc = [s for s in stats if s.get('ok_delay') and s['type'] not in ('http', '?')]
        if bw_on:
            _minubw = int(pol.get('min_udp_bw_kbs', 300))
            uc = [s for s in uc if s.get('bw', 0) >= _minubw]
            uc.sort(key=lambda s: (-s.get('bw', 0), s['score']))
        else:
            uc.sort(key=lambda s: s['score'])
        n_udp = int(pol.get('udp_pool_size', 6))
        sel = uc[:n_udp]
        with open(udp_out, 'w', encoding='utf-8') as f:
            json.dump([s['name'] for s in sel], f, ensure_ascii=False, indent=1)
        print('udp pool %d [%s] -> %s' % (
            len(sel), ','.join(s['type'] for s in sel), udp_out))
    return chosen


def load_dead(path):
    """Names of nodes to drop entirely from the generated outbounds."""
    if not path or not os.path.exists(path):
        return set()
    try:
        with open(path, encoding='utf-8') as f:
            data = json.load(f)
        return set(n for n in data if isinstance(n, str))
    except Exception as e:
        print('!! failed to read dead list %s: %s' % (path, e))
        return set()


def dead_nodes(meas_path, out, min_fail=3):
    """Write nodes with zero successful measurements (>= min_fail attempts)."""
    rows = {}
    with open(meas_path, encoding='utf-8') as f:
        for line in f:
            parts = line.rstrip('\r\n').split('\t')
            if len(parts) < 3:
                continue
            _i, name, val = parts[0], parts[1], parts[2].strip()
            rows.setdefault(name, []).append(int(val) if val.isdigit() else None)
    dead = [name for name, ds in rows.items()
            if len(ds) >= min_fail and not any(d is not None for d in ds)]
    with open(out, 'w', encoding='utf-8') as f:
        json.dump(dead, f, ensure_ascii=False, indent=1)
    print('dead nodes: %d (all-fail >= %d attempts) -> %s' % (len(dead), min_fail, out))
    return dead


def build(src, out, pool=None, pol=None, no_auto=False, dead=None, schema='auto'):
    doc = load_subs(src)
    pol = pol or load_policy()
    excluded = load_dead(dead) if dead else set()
    if excluded:
        print('excluding %d dead nodes from outbounds' % len(excluded))
    outbounds, tags, dup = [], set(), 0
    for p in doc.get('proxies') or []:
        name = p.get('name') or ''
        if name in excluded:
            continue
        if name in tags:
            dup += 1
            name = '%s #%d' % (name, dup)
            p['name'] = name
        ob, err = conv(p)
        if ob is None:
            skip(p, err)
            continue
        tags.add(name)
        outbounds.append(ob)

    refs = [o['tag'] for o in outbounds]
    valid = set(refs)

    udp_pool = []
    try:
        with open('auto_udp.json', encoding='utf-8') as f:
            udp_pool = [n for n in json.load(f) if n in valid]
    except Exception:
        udp_pool = []

    auto = []
    source = 'none'
    if no_auto:
        source = 'disabled (measure mode)'
    elif pool:
        names = [n['name'] if isinstance(n, dict) else n for n in pool]
        auto = [n for n in names if n in valid]
        source = 'explicit'
    else:
        try:
            with open('auto_nodes.json', encoding='utf-8') as f:
                auto = [n for n in json.load(f) if n in valid]
            source = 'auto_nodes.json'
        except Exception:
            auto = []
        if len(auto) < 2:
            auto = [p['name'] for p in pick(doc, pol) if p['name'] in valid]
            source = 'policy'

    ut = pol.get('urltest') or {}

    # ---- DNS 出口 ----
    # 默认：境外域名所有查询类型经代理走加密 DoH；国内域名照旧本地解析。
    # dns_global=false 时回到旧的 doh-cn final 行为（仅作为可回退开关）。
    dns_global = pol.get('dns_global', True) is not False
    dns_servers = [
        {'type': 'fakeip', 'tag': 'fake-ip-dns-server',
         'inet4_range': '198.18.0.0/15', 'inet6_range': 'fc00::/18'},
        {'type': 'udp', 'tag': 'local', 'server': '223.5.5.5'},
        {'type': 'https', 'tag': 'doh-cn', 'server': '223.5.5.5', 'path': '/dns-query'},
    ]
    dns_rules = [
        {'domain_suffix': ['.lan', '.local', '.arpa', '.localdomain', '.home.arpa'],
         'server': 'local'},
    ]
    dns_final = 'doh-cn'
    if dns_global:
        g_server = pol.get('dns_global_server') or 'https://cloudflare-dns.com/dns-query'
        g_detour = pol.get('dns_global_detour') or 'PROXY'
        g_sni = pol.get('dns_global_server_name')
        g_server_entry = {'type': 'https', 'tag': 'doh-global', 'detour': g_detour}
        # server 可为完整 URL（https://host/dns-query）或裸 host+path；统一成 URL+可选 SNI
        if '://' in str(g_server):
            g_server_entry['server'] = g_server
        else:
            g_server_entry['server'] = g_server
            g_server_entry['path'] = '/dns-query'
        if g_sni:
            g_server_entry['tls'] = {'enabled': True, 'server_name': g_sni}
        dns_servers.append(g_server_entry)
        # 国内域名返回真实 IP（不走 fake-ip），否则 DIRECT 出站会把 198.18.x.x 当真地址去连。
        # 这是有意保留的本地解析例外：国内域名不需要隐私出口，且本地解析能命中正确 CDN。
        dns_rules.append({'rule_set': ['geosite-cn'], 'query_type': ['A', 'AAAA'],
                          'server': 'doh-cn'})
        # 境外域名 A/AAAA 仍交给 fakeip：本地直接回答、不产生任何对外查询，
        # 比发给任何解析器都更安全，也维持既有 fakeip 分流不变。
        dns_rules.append({'query_type': ['A', 'AAAA'], 'server': 'fake-ip-dns-server'})
        # 兜底 final 改为经代理的境外加密 DoH：HTTPS/SVCB 等非 A 查询不再落到
        # doh-cn（国内 doh.pub）造成运营商 DNS 泄漏，这正是 browserleaks 的探测手法。
        dns_final = 'doh-global'
    else:
        dns_rules.append({'rule_set': ['geosite-cn'], 'query_type': ['A', 'AAAA'],
                          'server': 'doh-cn'})
        dns_rules.append({'query_type': ['A', 'AAAA'], 'server': 'fake-ip-dns-server'})

    cfg = {
        'log': {'level': 'info', 'timestamp': True},
        'dns': {
            'servers': dns_servers,
            'rules': dns_rules,
            'final': dns_final,
            'strategy': 'prefer_ipv4',
        },
        'inbounds': [
            {'type': 'direct', 'tag': 'dns-in', 'listen': '::', 'listen_port': 1053},
            {'type': 'redirect', 'tag': 'redirect-in', 'listen': '::', 'listen_port': 2080},
            # 仅回环，用于从路由器自身验证分流是否生效（curl -x http://127.0.0.1:7891）
            {'type': 'mixed', 'tag': 'mixed-in', 'listen': '127.0.0.1', 'listen_port': 7891},
            {'type': 'tun', 'tag': 'tun-in', 'interface_name': 'momo0',
             'address': ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
             'mtu': 1500, 'auto_route': False, 'strict_route': False, 'stack': 'system'},
        ],
        'outbounds': outbounds + ([{
            'type': 'urltest', 'tag': 'AUTO', 'outbounds': auto,
            'url': ut.get('url', 'https://www.youtube.com/'),
            'interval': ut.get('interval', '1m'),
            'tolerance': ut.get('tolerance', 400),
        }] if len(auto) >= 2 else []) + [
            {'type': 'selector', 'tag': 'PROXY',
             'outbounds': (['AUTO'] if len(auto) >= 2 else []) + refs + ['DIRECT'],
             'default': ('AUTO' if len(auto) >= 2
                         else ('DIRECT' if no_auto else (refs[0] if refs else 'DIRECT')))},
            {'type': 'direct', 'tag': 'DIRECT'},
            {'type': 'block', 'tag': 'REJECT'},
        ],
        'route': {
            'rule_set': [
                {'type': 'local', 'tag': 'geosite-cn', 'format': 'binary',
                 'path': RULES_DIR + '/geosite-cn.srs'},
                {'type': 'local', 'tag': 'geoip-cn', 'format': 'binary',
                 'path': RULES_DIR + '/geoip-cn.srs'},
            ],
            'rules': [
                {'action': 'sniff'},
                {'protocol': 'dns', 'action': 'hijack-dns'},
                {'ip_is_private': True, 'outbound': 'DIRECT'},
            ] + ([{'domain_suffix': list(pol.get('dns_force_proxy_domains') or []),
                   'outbound': 'PROXY'}] if pol.get('dns_force_proxy_domains') else []) + [
                {'rule_set': ['geosite-cn'], 'outbound': 'DIRECT'},
                {'rule_set': ['geoip-cn'], 'outbound': 'DIRECT'},
            ],
            'final': 'PROXY',
            'auto_detect_interface': True,
            'default_domain_resolver': 'local',
        },
        'experimental': {'cache_file': {'enabled': True, 'store_fakeip': True}},
    }
    if len(udp_pool) >= 2:
        cfg['outbounds'].insert(-3, {
            'type': 'urltest', 'tag': 'UDP', 'outbounds': udp_pool,
            'url': pol.get('udp_urltest_url', 'https://www.gstatic.com/generate_204'),
            'interval': pol.get('udp_urltest_interval', '1m'),
            'tolerance': pol.get('udp_urltest_tolerance', 400),
        })
        cfg['route']['rules'].append({'network': 'udp', 'outbound': 'UDP'})
        print('UDP group:', len(udp_pool), 'members')

    # ---- schema 档位适配：只开关非必需字段，不动选池/分流结构 ----
    tier = pick_tier(schema)
    ver = detect_version()
    if tier == 'v14':
        pass  # 完全沿用现状（cache_file + 完整 utls 白名单）
    else:
        # cache_file 是 1.14 实验字段，新版若移除/改名会让整份配置 check 失败；
        # 去掉不影响转发与 fakeip（仅丢失重启后的 fakeip 持久化）。
        cfg.pop('experimental', None)
        for ob in cfg['outbounds']:
            tls = ob.get('tls')
            if not isinstance(tls, dict):
                continue
            if tier == 'v2':
                # 指纹枚举可能收紧：只保留最通用的 chrome，避免非法值
                utls = tls.get('utls')
                if isinstance(utls, dict):
                    utls['fingerprint'] = 'chrome'
            elif 'reality' not in tls:
                # 保守档：普通 TLS 去掉 utls；reality 握手依赖 utls，必须保留
                tls.pop('utls', None)
    print('schema tier: %s (sing-box %s)' % (tier, ver or 'unknown'))

    with open(out, 'w', encoding='utf-8') as f:
        json.dump(cfg, f, ensure_ascii=False, indent=1)
    print('outbounds:', len(outbounds), 'selector options:', len(refs),
          '| AUTO:', len(auto), 'from', source)
    for why, names in sorted(SKIP.items()):
        print('skipped[%s]: %d -> %s' % (why, len(names), ', '.join(names[:3])[:80]))
    return cfg


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    # 兼容旧用法：gen.py sub.yaml out.json
    if argv and argv[0].lower().endswith(('.yaml', '.yml', '.json')) and argv[0] not in (
            'build', 'pick', 'tsv', 'score'):
        build(argv[0], argv[1] if len(argv) > 1 else 'singbox.json')
        return

    ap = argparse.ArgumentParser(description='momo profile builder')
    sp = ap.add_subparsers(dest='cmd', required=True)

    b = sp.add_parser('build', help='subscription -> sing-box profile')
    b.add_argument('subs', nargs='+')
    b.add_argument('out')
    b.add_argument('--pool', help='explicit pool file (auto_nodes.json or candidates.json)')
    b.add_argument('--no-auto', action='store_true',
                   help='omit urltest AUTO (measurement mode: no urltest load on the router)')
    b.add_argument('--dead', help='JSON file of dead node names to drop from outbounds')
    b.add_argument('--policy', default=POLICY_PATH)
    _schema_default = os.environ.get('MOMO_SCHEMA_MODE', 'auto').strip() or 'auto'
    if _schema_default not in ('auto',) + SCHEMA_TIERS:
        _schema_default = 'auto'
    b.add_argument('--schema', choices=['auto'] + list(SCHEMA_TIERS),
                   default=_schema_default,
                   help='schema tier; auto detects sing-box version (default: auto)')

    k = sp.add_parser('pick', help='policy-based candidates for measurement')
    k.add_argument('subs', nargs='+')
    k.add_argument('out')
    k.add_argument('--policy', default=POLICY_PATH)

    t = sp.add_parser('tsv', help='percent-encoded list for the router shell loop')
    t.add_argument('candidates')
    t.add_argument('out')

    s = sp.add_parser('score', help='measurement TSV -> auto_nodes.json')
    s.add_argument('measure')
    s.add_argument('--candidates')
    s.add_argument('--out', default='auto_nodes.json')
    s.add_argument('--bw', help='bandwidth TSV (name<TAB>KBps) to gate the pool')
    s.add_argument('--udp-out', help='emit UDP-capable pool to this path')
    s.add_argument('--policy', default=POLICY_PATH)

    d = sp.add_parser('dead', help='all-fail nodes -> exclusion JSON list')
    d.add_argument('measure')
    d.add_argument('out')
    d.add_argument('--min-fail', type=int, default=3)

    a = ap.parse_args(argv)
    pol = load_policy(getattr(a, 'policy', None))
    if a.cmd == 'build':
        pool = None
        if a.pool:
            pool = json.load(open(a.pool, encoding='utf-8'))
        build(a.subs, a.out, pool=pool, pol=pol, no_auto=a.no_auto,
              dead=getattr(a, 'dead', None), schema=getattr(a, 'schema', 'auto'))
    elif a.cmd == 'pick':
        cmd_pick(a.subs, a.out, pol)
    elif a.cmd == 'tsv':
        cmd_tsv(a.candidates, a.out)
    elif a.cmd == 'score':
        score(a.measure, pol, a.candidates, a.out, bw_path=a.bw, udp_out=a.udp_out)
    elif a.cmd == 'dead':
        dead_nodes(a.measure, a.out, a.min_fail)


if __name__ == '__main__':
    main()
