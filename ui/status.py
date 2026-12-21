#!/usr/bin/env python3
# momo rebuild status -> /etc/momo/ui/status.json
# Read by the yacd floating chip and the LuCI "Rebuild Status" view.
import glob
import json
import os
import re
import time

# ---- adaptation layer ----
try:
    import momoenv
    _ENV = momoenv.load()
except Exception:
    _ENV = {}

def _p(key, fallback):
    return _ENV.get(key, fallback)

BASE = _p('BASE', '/etc/momo/auto')
OUT = _p('STATUS_JSON', '/etc/momo/ui/status.json')
HIST = _p('POOL_HIST', '/etc/momo/ui/pool_history.jsonl')
HIST_MAX = int(_p('HIST_MAX', 60))
SETTINGS = _p('SETTINGS', os.path.join(BASE, 'status_settings.json'))
POLICY = _p('POLICY', os.path.join(BASE, 'pool_policy.json'))
HB_FILE = _p('HB', '/tmp/.momo_guard_heartbeat')
GUARD_LOG = _p('GUARD_LOG', '/var/log/momo/guard.log')
GUARD_LAST = _p('GUARD_LAST', '/tmp/.momo_guard_last')
GUARD = _p('GUARD', '/etc/momo/scripts/guard.sh')
CRONTAB = _p('CRONTAB', '/etc/crontabs/root')


def load_settings():
    """Heartbeat thresholds, editable from the LuCI status page."""
    stale, cron_min = 300, 2
    try:
        with open(SETTINGS, encoding='utf-8') as f:
            s = json.load(f)
        v = int(s.get('guard_stale_sec', stale))
        if 60 <= v <= 3600:
            stale = v
        v = int(s.get('guard_cron_min', cron_min))
        if 1 <= v <= 60:
            cron_min = v
    except Exception:
        pass
    return stale, cron_min

PHASES = {
    '0': '备份现有配置',
    '1': '订阅刷新状态',
    '2': '读取订阅缓存',
    '3': '策略选候选',
    '4': '部署候选池',
    '5': '阶梯式实测',
    '6': '延迟评分',
    '6.5': '带宽实测',
    '6.6': '最终选池',
    '6.65': '合并上轮幸存节点',
    '6.7': 'YouTube 真实测速',
    '7': '生成并部署最终配置',
    '8': '验证',
}


def txt(path, default=''):
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            return f.read().strip()
    except Exception:
        return default


def alive(pid):
    try:
        pid = int(pid)
    except Exception:
        return False
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def newest(pattern):
    fs = glob.glob(os.path.join(BASE, pattern))
    if not fs:
        return None
    return max(fs, key=os.path.getmtime)


def jlen(path):
    try:
        with open(path, encoding='utf-8') as f:
            d = json.load(f)
        return len(d) if isinstance(d, list) else 0
    except Exception:
        return None


def fmt_age(sec):
    if sec is None:
        return '无记录'
    sec = max(0, int(sec))
    if sec < 60:
        return str(sec) + '秒前'
    if sec < 3600:
        return str(sec // 60) + '分前'
    if sec < 86400:
        return str(sec // 3600) + '小时前'
    d, h = divmod(sec, 86400)
    h = h // 3600
    return str(d) + '天' + str(h) + '小时前' if h else str(d) + '天前'


def pool_history(pool, udp_pool, now):
    """Append one sample per minute, keep last HIST_MAX, return (pool[], udp[])."""
    rows = []
    try:
        with open(HIST, encoding='utf-8') as f:
            for line in f:
                try:
                    r = json.loads(line)
                    if isinstance(r, dict) and isinstance(r.get('t'), int):
                        rows.append(r)
                except Exception:
                    pass
    except Exception:
        pass
    rows.append({'t': now, 'p': pool, 'u': udp_pool})
    rows = rows[-HIST_MAX:]
    try:
        tmp = HIST + '.tmp'
        with open(tmp, 'w', encoding='utf-8') as f:
            for r in rows:
                f.write(json.dumps(r, separators=(',', ':')) + '\n')
        os.replace(tmp, HIST)
    except Exception:
        pass
    return ([r.get('p') for r in rows], [r.get('u') for r in rows])


def policy_min_bw():
    try:
        with open(POLICY, encoding='utf-8') as f:
            v = int(json.load(f).get('min_bandwidth_kbs', 0) or 0)
        return max(0, v)
    except Exception:
        return 0


def phase_from_log():
    log = newest('logs/watch-*.log')
    if not log:
        return '', ''
    last = ''
    try:
        with open(log, encoding='utf-8', errors='replace') as f:
            for line in f:
                line = line.rstrip('\n')
                if line.startswith('=== '):
                    last = line[4:]
    except Exception:
        pass
    m = re.match(r'([0-9.]+)\)\s*(.*)', last)
    if m:
        return PHASES.get(m.group(1), last), last
    return last, last


def main():
    now = int(time.time())
    watch_pid = txt(os.path.join(BASE, 'watch.pid'))
    build_pid = txt(os.path.join(BASE, 'build.pid'))
    watch_ok = alive(watch_pid)
    build_ok = alive(build_pid)

    last = txt(os.path.join(BASE, 'last_run'))
    parts = last.split()
    last_time = ' '.join(parts[:2]) if len(parts) >= 2 else (parts[0] if parts else '')
    last_result = parts[2] if len(parts) > 2 else ''

    phase, raw_phase = phase_from_log()
    if not build_ok:
        phase = ''
    started = 0
    if build_ok:
        try:
            started = int(os.path.getmtime(os.path.join(BASE, 'build.pid')))
        except Exception:
            started = now
    elapsed = max(0, now - started) if started else 0

    watch_uptime = 0
    if watch_ok:
        try:
            watch_uptime = max(0, now - int(os.path.getmtime(os.path.join(BASE, 'watch.pid'))))
        except Exception:
            watch_uptime = 0

    hb = 0
    try:
        hb = int(txt(HB_FILE))
    except Exception:
        hb = 0
    stale_sec, cron_min = load_settings()
    guard_age = (now - hb) if hb else None
    if not hb:
        guard_state = 'unknown'
    elif guard_age <= stale_sec:
        guard_state = 'ok'
    else:
        guard_state = 'stale'
    guard_cron = GUARD in txt(CRONTAB)

    guard_last_action = ''
    try:
        with open(GUARD_LOG, encoding='utf-8', errors='replace') as f:
            for line in f:
                if line.strip():
                    guard_last_action = line.strip()[:180]
    except Exception:
        pass

    guard_restart = txt(GUARD_LAST)
    try:
        guard_restart = time.strftime('%F %T', time.localtime(int(guard_restart))) if guard_restart else ''
    except Exception:
        pass

    cand = newest('cand-*.json')
    meas = newest('measure-*.tsv')
    meas_lines = 0
    if meas:
        try:
            with open(meas, encoding='utf-8', errors='replace') as f:
                meas_lines = sum(1 for line in f if line.strip())
        except Exception:
            pass

    sig = ''
    m = re.search(r'^LAST_SIG=(\S+)', txt(os.path.join(BASE, 'state.sh')), re.M)
    if m:
        sig = m.group(1)

    if build_ok:
        state = 'running'
        headline = '重建进行中'
    elif not watch_ok:
        state = 'warn'
        headline = '守望者未运行（不会自动重建）'
    elif last_result == 'ok':
        state = 'ok'
        headline = '重建完成'
    elif last_result:
        state = 'fail'
        headline = '上次重建失败（已回滚）'
    else:
        state = 'unknown'
        headline = '状态未知'

    pool_n = jlen(os.path.join(BASE, 'auto_nodes.json'))
    udp_n = jlen(os.path.join(BASE, 'auto_udp.json'))
    hist_p, hist_u = pool_history(pool_n or 0, udp_n or 0, now)

    data = {
        'state': state,
        'headline': headline,
        'phase': phase,
        'phase_raw': raw_phase,
        'elapsed': elapsed,
        'started_at': time.strftime('%F %T', time.localtime(started)) if started else '',
        'updated_at': time.strftime('%F %T'),
        'watch_pid': watch_pid if watch_ok else '',
        'build_pid': build_pid if build_ok else '',
        'watch_alive': watch_ok,
        'watch_uptime': watch_uptime,
        'watch_uptime_text': fmt_age(watch_uptime) if watch_ok else '未运行',
        'guard_state': guard_state,
        'guard_stale_sec': stale_sec,
        'guard_cron_min': cron_min,
        'min_bandwidth_kbs': policy_min_bw(),
        'guard_age': guard_age,
        'guard_age_text': fmt_age(guard_age),
        'guard_heartbeat': time.strftime('%F %T', time.localtime(hb)) if hb else '',
        'guard_cron': guard_cron,
        'guard_last_action': guard_last_action,
        'guard_last_restart': guard_restart,
        'last_run': last_time,
        'last_result': last_result,
        'pool': pool_n,
        'udp_pool': udp_n,
        'pool_hist': hist_p,
        'udp_hist': hist_u,
        'candidates': jlen(cand) if cand else None,
        'measure_lines': meas_lines or None,
        'sig': sig,
        'tag': os.path.basename(cand)[5:-5] if cand else '',
    }

    tmp = OUT + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False, separators=(',', ':'))
        f.write('\n')
    os.replace(tmp, OUT)


if __name__ == '__main__':
    main()
