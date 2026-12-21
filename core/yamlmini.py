#!/usr/bin/env python3
"""Minimal block-YAML parser good enough for Sub-Store / mihomo output."""
import json, re, sys


def _scalar(v):
    v = v.strip()
    if v == '':
        return None
    if len(v) >= 2 and v[0] == '"' and v[-1] == '"':
        inner = v[1:-1]
        return inner.replace('\\"', '"').replace('\\\\', '\\')
    if len(v) >= 2 and v[0] == "'" and v[-1] == "'":
        return v[1:-1].replace("''", "'")
    low = v.lower()
    if low in ('null', '~'):
        return None
    if low == 'true':
        return True
    if low == 'false':
        return False
    if re.fullmatch(r'-?\d+', v):
        return int(v)
    if re.fullmatch(r'-?\d+\.\d+', v):
        return float(v)
    return v


def _split_top(body, sep=','):
    out, cur, depth, q = [], '', 0, None
    for ch in body:
        if q:
            cur += ch
            if ch == q:
                q = None
            continue
        if ch in '"\'':
            q = ch
            cur += ch
            continue
        if ch in '[{':
            depth += 1
        elif ch in ']}':
            depth -= 1
        if ch == sep and depth == 0:
            out.append(cur)
            cur = ''
        else:
            cur += ch
    if cur.strip():
        out.append(cur)
    return out


def _flow(s):
    s = s.strip()
    if s.startswith('[') and s.endswith(']'):
        body = s[1:-1].strip()
        return [_flow(x) for x in _split_top(body)] if body else []
    if s.startswith('{') and s.endswith('}'):
        body = s[1:-1].strip()
        res = {}
        if not body:
            return res
        for p in _split_top(body):
            k, _, v = p.partition(':')
            res[k.strip().strip('"\'')] = _flow(v)
        return res
    return _scalar(s)


class Parser:
    def __init__(self, lines):
        self.lines = list(lines)
        self.i = 0

    def _raw(self):
        while self.i < len(self.lines):
            s = self.lines[self.i].strip()
            if s == '' or s.startswith('#'):
                self.i += 1
                continue
            return self.lines[self.i]
        return None

    @staticmethod
    def _ind(raw):
        return len(raw) - len(raw.lstrip(' '))

    def value(self, ind):
        raw = self._raw()
        if raw is None:
            return None
        cur = self._ind(raw)
        if cur < ind:
            return None
        if raw.strip().startswith('-'):
            return self._seq(cur)
        return self._map(cur)

    def _seq(self, ind):
        res = []
        while True:
            raw = self._raw()
            if raw is None:
                break
            cur = self._ind(raw)
            if cur < ind:
                break
            if cur > ind:          # stray deeper line
                self.i += 1
                continue
            body = raw.strip()
            if not body.startswith('-'):
                break
            rest = body[1:]
            if rest.strip() == '':
                self.i += 1
                nxt = self._raw()
                if nxt is not None and self._ind(nxt) > cur:
                    res.append(self.value(self._ind(nxt)))
                else:
                    res.append(None)
                continue
            content = rest.lstrip()
            if re.match(r'^[A-Za-z0-9_.\-]+\s*:( |$)', content):
                # map item -> rewrite "- k: v" as "  k: v" at ind+2 and parse map
                self.lines[self.i] = ' ' * (cur + 2) + content
                res.append(self._map(cur + 2))
            else:
                res.append(_flow(content))
                self.i += 1
        return res

    def _map(self, ind):
        res = {}
        while True:
            raw = self._raw()
            if raw is None:
                break
            cur = self._ind(raw)
            if cur < ind:
                break
            if cur > ind:
                self.i += 1
                continue
            body = raw.strip()
            if body.startswith('-'):
                break
            key, sep, val = body.partition(':')
            key = key.strip().strip('"\'')
            self.i += 1
            if sep == '':
                res[key] = None
                continue
            if val.strip() == '':
                nxt = self._raw()
                if nxt is not None and self._ind(nxt) > cur:
                    res[key] = self.value(self._ind(nxt))
                else:
                    res[key] = None
            else:
                res[key] = _flow(val)
        return res


def load(path):
    with open(path, encoding='utf-8') as f:
        lines = f.read().split('\n')
    return Parser(lines).value(0)


if __name__ == '__main__':
    doc = load(sys.argv[1] if len(sys.argv) > 1 else 'sub.yaml')
    print('top keys:', list(doc.keys()))
    print('proxies:', len(doc.get('proxies') or []))
    print('groups:', len(doc.get('proxy-groups') or []))
    print('rules:', len(doc.get('rules') or []))
    bad = [p for p in (doc.get('proxies') or []) if not p.get('type') or not p.get('server')]
    print('malformed:', len(bad), bad[:3])
    print('dns keys:', list((doc.get('dns') or {}).keys()))
    print('sample vless:', json.dumps([p for p in doc['proxies'] if p.get('type') == 'vless'][1], ensure_ascii=False)[:400])
    print('sample group0:', json.dumps(doc['proxy-groups'][0], ensure_ascii=False)[:350])
    print('rule0:', doc['rules'][0])
