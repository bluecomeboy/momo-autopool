#!/usr/bin/env python3
# Add a 2-minute heartbeat to momo guard.sh via atomic replace (safe if running).
import os

try:
    import momoenv
    _ENV = momoenv.load()
except Exception:
    _ENV = {}

PATH = _ENV.get('GUARD', '/etc/momo/scripts/guard.sh')
HB = _ENV.get('HB', '/tmp/.momo_guard_heartbeat')
LINE = 'date +%%s > %s\n' % HB


def main():
    with open(PATH, encoding='utf-8') as f:
        s = f.read()
    if '.momo_guard_heartbeat' in s:
        print('guard.sh: heartbeat already present')
        return
    marker = 'COOLDOWN=300\n'
    if marker not in s:
        raise SystemExit('guard.sh: COOLDOWN marker not found')
    s = s.replace(marker, marker + LINE, 1)
    tmp = PATH + '.momo-status-tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(s)
    os.chmod(tmp, 0o755)
    os.replace(tmp, PATH)
    print('guard.sh: heartbeat inserted (atomic replace)')


if __name__ == '__main__':
    main()
