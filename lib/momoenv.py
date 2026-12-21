#!/usr/bin/env python3
"""Python adapter for momo-autopool.

Reads config/env.conf (shell KEY=VALUE format, no export, no spaces around '=')
so that Python scripts share a single source of truth with shell scripts.

Usage:
    import momoenv
    env = momoenv.load()                       # auto-locates env.conf
    base = env.get('BASE', '/etc/momo/auto')   # with fallback
    port = env.int_('API_PORT', 9090)

Resolution order for env.conf:
    1. $MOMO_ENV_CONF (explicit override, useful in tests)
    2. <script_dir>/../config/env.conf   (source tree)
    3. <script_dir>/env.conf             (installed next to scripts)
    4. /etc/momo/auto/env.conf           (default install location)
"""
import os
import re as _re

# Python 侧权威默认值，需与 config/defaults.sh 及 env.conf.example 保持一致。
# 新增参数时三处同步：defaults.sh（shell）、本字典（python）、env.conf.example（用户可见）。
DEFAULTS = {
    # 路径
    'BASE': '/etc/momo/auto',
    'SUBDIR': '/etc/momo/subscriptions',
    'PROFILE': '/etc/momo/profiles/momo-singbox.json',
    'RUN_CONFIG': '/etc/momo/run/config.json',
    'COMPAT': '/etc/momo/compat',
    'RULES': '/etc/momo/rules',
    'UI': '/etc/momo/ui',
    'SCRIPTS': '/etc/momo/scripts',
    'GUARD': '/etc/momo/scripts/guard.sh',
    'INIT': '/etc/init.d/momo',
    'CRONTAB': '/etc/crontabs/root',
    # 状态面板
    'STATUS_JSON': '/etc/momo/ui/status.json',
    'POOL_HIST': '/etc/momo/ui/pool_history.jsonl',
    'SETTINGS': '/etc/momo/auto/status_settings.json',
    'POLICY': '/etc/momo/auto/pool_policy.json',
    'RPCD_UC': '/usr/share/rpcd/ucode/momo.rebuild',
    'RPCD_ACL': '/usr/share/rpcd/acl.d/momo-status.json',
    'LUCI_MENU': '/usr/share/luci/menu.d/luci-app-momo-status.json',
    'LUCI_VIEW': '/www/luci-static/resources/view/momo/status.js',
    'STATUS_URL': '/cgi-bin/luci/admin/services/momo/status',
    # 网络与接口
    'API_PORT': '9090',
    'API_HOST': '127.0.0.1',
    'MIXED_PORT': '7891',
    'DNS_PORT': '1053',
    'REDIRECT_PORT': '2080',
    'TUN': 'momo0',
    'FAKEIP': '198.18.0.0/15',
    # 心跳/锁
    'HB': '/tmp/.momo_guard_heartbeat',
    'GUARD_LAST': '/tmp/.momo_guard_last',
    'DEPLOY_LOCK': '/tmp/.momo_deploy_lock',
    'GUARD_LOG': '/var/log/momo/guard.log',
    # 阈值
    'MEM_MIN_KB': '45000',
    'MIN_POOL': '6',
    'RETRIES': '3',
    'RETRY_SLEEP': '180',
    'REVIVE_EVERY': '7',
    'YT_MIN_SPEED': '6',
    'YT_MIN_KEEP': '6',
    'YT_STREAM_URL': 'https://i.ytimg.com/vi/aqz-KE-bpKQ/hqdefault.jpg',
    'URLTEST_URL': 'http://www.gstatic.com/generate_204',
    'PY': 'python3',
    'SINGBOX_BIN': '/usr/bin/sing-box',
    'UCI_SECRET': 'momo.mixin.external_control_api_secret',
    'UCI_SUBS': 'momo',
    'LOG_KEEP': '14',
    'COMPAT_KEEP': '60',
    'HIST_MAX': '60',
    'STATUS_CRON_MIN': '1',
    # sing-box schema 适配：留空=运行时探测；gen.py 直接读 os.environ 同名键
    'MOMO_SINGBOX_VERSION': '',
    'MOMO_SCHEMA_MODE': 'auto',
    'MOMO_SCHEMA_FALLBACK': 'v14 v2 conservative',
    # 一键部署行为（等价 bin/deploy.sh 同名开关）
    'DEPLOY_INSTALL_DEPS': '0',
    'DEPLOY_BOOTSTRAP': '0',
    'DEPLOY_SKIP_VERIFY': '0',
    'DEPLOY_REBUILD': '0',
    'DEPLOY_ROLLBACK_ON_FAIL': '0',
    'DEPLOY_FORCE': '0',
    'DEPLOY_ONCE_LOCK': '/tmp/.momo_deploy_once.lock',
    'DEPLOY_PORT_CHECK': '1',
    'DEPLOY_HARDEN': '0',
    'HARDEN_DOT_HIJACK': '1',
    'HARDEN_NOFILE': '16384',
    'HARDEN_HIJACK_UT': '/etc/momo/ucode/hijack.ut',
    'HARDEN_SAFE_RESTART': '1',
}


def _candidates():
    here = os.path.dirname(os.path.abspath(__file__))
    out = []
    if os.environ.get('MOMO_ENV_CONF'):
        out.append(os.environ['MOMO_ENV_CONF'])
    out += [
        os.path.join(here, '..', 'config', 'env.conf'),
        os.path.join(here, 'env.conf'),
        os.path.join(here, '..', 'env.conf'),
        '/etc/momo/auto/env.conf',
    ]
    return out


def find_conf():
    for p in _candidates():
        if os.path.isfile(p):
            return os.path.abspath(p)
    return None


def load(path=None):
    """Parse env.conf into a dict of raw string values (aliases included)."""
    data = {}
    p = path or find_conf()
    if not p:
        return dict(DEFAULTS)
    try:
        with open(p, encoding='utf-8') as f:
            for raw in f:
                line = raw.strip()
                if not line or line.startswith('#'):
                    continue
                if '=' not in line:
                    continue
                k, v = line.split('=', 1)
                k, v = k.strip(), v.strip()
                # strip inline comments.  Two cases: "value # comment" and a
                # bare empty value followed by a comment ("KEY=   # note").
                # line.strip() already removed leading spaces before '#', so
                # an anchored '#' must be handled explicitly (else MOMO_SINGBOX_VERSION=
                # would read back the comment text instead of '').
                v = _re.split(r'\s+#', v, maxsplit=1)[0].strip()
                if v.startswith('#'):
                    v = ''
                # strip inline quotes
                if len(v) >= 2 and v[0] == v[-1] and v[0] in ('"', "'"):
                    v = v[1:-1]
                data[k] = v
    except OSError:
        pass
    # Expand shell-style $VAR / ${VAR} aliases (env.conf alias section).
    # Two passes cover aliases that point at other aliases.
    pat = _re.compile(r'\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)')
    for _ in range(2):
        for k in list(data):
            data[k] = pat.sub(lambda m: data.get(m.group(1) or m.group(2), ''), data[k])

    merged = dict(DEFAULTS)
    merged.update(data)
    return merged


class Env:
    def __init__(self, data=None):
        self._d = data if data is not None else load()

    def get(self, key, fallback=''):
        return self._d.get(key, fallback)

    def int_(self, key, fallback=0):
        try:
            return int(self._d.get(key, fallback))
        except (TypeError, ValueError):
            return fallback

    def float_(self, key, fallback=0.0):
        try:
            return float(self._d.get(key, fallback))
        except (TypeError, ValueError):
            return fallback

    def path(self, key, fallback=''):
        return self.get(key, fallback)

    def as_dict(self):
        return dict(self._d)


def env():
    return Env(load())


if __name__ == '__main__':
    import sys
    e = env()
    for k in sorted(e.as_dict()):
        print('%s=%s' % (k, e.get(k)))
