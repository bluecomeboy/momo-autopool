#!/usr/bin/env python3
"""离线功能测试：不依赖路由，验证可复刻项目的纯逻辑部件。

运行：  python3 tests/test_offline.py
覆盖：
  1. env.conf 解析与适配层默认值
  2. 模板占位符清单完整
  3. gen.py 子命令帮助可加载（依赖 yamlmini）
  4. 三元组去重的等价逻辑（从 gen.load_subs 抽取样例验证）
  5. pool_policy 结构关键字段
  6. status.json 字段契约（构造临时状态源不可行时，检查代码字段清单）
"""
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'lib'))
sys.path.insert(0, os.path.join(ROOT, 'core'))

PASS = FAIL = 0


def check(name, cond, detail=''):
    global PASS, FAIL
    if cond:
        print('  [PASS] %-40s %s' % (name, detail))
        PASS += 1
    else:
        print('  [FAIL] %-40s %s' % (name, detail))
        FAIL += 1


def main():
    print('=== momo-autopool offline tests ===')

    # 1) adapter: parse example env.conf
    import momoenv
    conf = os.path.join(ROOT, 'config', 'env.conf.example')
    os.environ['MOMO_ENV_CONF'] = conf
    e = momoenv.env()
    check('env.conf parse BASE', e.get('BASE') == '/etc/momo/auto', e.get('BASE'))
    check('env.conf parse API_PORT', e.int_('API_PORT') == 9090, e.get('API_PORT'))
    check('env.conf alias BASE==MOMO_BASE', e.get('BASE') == e.get('MOMO_BASE'))
    check('env.conf alias PROBE_URLS', 'gstatic' in e.get('PROBE_URLS', ''), e.get('PROBE_URLS', '')[:40])
    check('momoenv fallback', momoenv.Env({'API_PORT': 'x'}).int_('API_PORT', 1) == 1)

    # 2) templates carry all placeholders used by installer
    tmpl_tokens = {
        'ui/momo.rebuild': '__BASE__',
        'ui/momo-status-acl.json': '__STATUS_JSON__',
        'ui/momo-status-menu.json': '__STATUS_PATH__',
        'ui/luci_status.js': '__STATUS_JSON__',
    }
    for rel, tok in tmpl_tokens.items():
        txt = open(os.path.join(ROOT, rel), encoding='utf-8').read()
        check('template token %s' % rel, tok in txt, tok)

    # 3) gen.py imports (yamlmini bundled)
    r = subprocess.run([sys.executable, os.path.join(ROOT, 'core', 'gen.py'), '--help'],
                       capture_output=True, text=True)
    check('gen.py --help loads', r.returncode == 0, (r.stderr or '')[:80])

    # 4) triple-key dedup equivalence (mirror of load_subs key logic)
    nodes = [
        {'type': 'ss', 'server': '1.2.3.4', 'port': 443, 'name': 'A'},
        {'type': 'ss', 'server': '1.2.3.4', 'port': 443, 'name': 'A-backup'},
        {'type': 'vmess', 'server': '1.2.3.4', 'port': 443, 'name': 'B'},
    ]
    seen = {(str(n['type']), str(n['server']), str(n['port'])) for n in nodes}
    check('triple-key dedup count', len(seen) == 2, 'unique=%d' % len(seen))

    # 5) policy structure
    pol = json.load(open(os.path.join(ROOT, 'config', 'pool_policy.json.example'), encoding='utf-8'))
    for k in ('min_bandwidth_kbs', 'urltest', 'udp_urltest_url', 'min_pool_ok_final'):
        check('policy has %s' % k, k in pol, str(pol.get(k))[:40])
    check('urltest url is generate_204', 'generate_204' in pol['urltest']['url'])

    # 6) status.py exposes the documented contract fields
    src = open(os.path.join(ROOT, 'ui', 'status.py'), encoding='utf-8').read()
    for k in ('state', 'guard_state', 'min_bandwidth_kbs', 'pool_hist', 'watch_alive'):
        check("status.py field '%s'" % k, ("'%s'" % k) in src)

    # 7) 一键部署参数三处同源：defaults.sh / env.conf.example / momoenv.py
    sh_defaults = open(os.path.join(ROOT, 'config', 'defaults.sh'), encoding='utf-8').read()
    ex_conf = open(os.path.join(ROOT, 'config', 'env.conf.example'), encoding='utf-8').read()
    deploy_flags = ('DEPLOY_INSTALL_DEPS', 'DEPLOY_BOOTSTRAP', 'DEPLOY_SKIP_VERIFY',
                    'DEPLOY_REBUILD', 'DEPLOY_ROLLBACK_ON_FAIL', 'DEPLOY_FORCE',
                    'DEPLOY_ONCE_LOCK')
    for fl in deploy_flags:
        check('defaults.sh has %s' % fl, fl in sh_defaults)
        check('env.example has MOMO_%s alias' % fl,
              ('MOMO_%s=' % fl) in ex_conf and ('%s=$MOMO_%s' % (fl, fl)) in ex_conf)
        check('momoenv DEFAULTS has %s' % fl, fl in momoenv.DEFAULTS)
    check('momoenv SCHEMA_FALLBACK aligned',
          momoenv.DEFAULTS.get('MOMO_SCHEMA_FALLBACK') == 'v14 v2 conservative')
    check('env.example deploy bootstrap flag value',
          'MOMO_DEPLOY_BOOTSTRAP=0' in ex_conf)

    # 8) 新增插件加固参数三处同源：DEPLOY_PORT_CHECK / DEPLOY_HARDEN / HARDEN_*
    harden_flags = ('DEPLOY_PORT_CHECK', 'DEPLOY_HARDEN', 'HARDEN_DOT_HIJACK',
                    'HARDEN_NOFILE', 'HARDEN_HIJACK_UT', 'HARDEN_SAFE_RESTART')
    for fl in harden_flags:
        check('defaults.sh has %s' % fl, fl in sh_defaults)
        check('env.example has MOMO_%s alias' % fl,
              ('MOMO_%s=' % fl) in ex_conf and ('%s=$MOMO_%s' % (fl, fl)) in ex_conf)
        check('momoenv DEFAULTS has %s' % fl, fl in momoenv.DEFAULTS)
    check('harden nofile default aligned',
          momoenv.DEFAULTS.get('HARDEN_NOFILE') == '16384')
    for script in ('check_ports.sh', 'harden_momo.sh'):
        check('bin/%s exists' % script,
              os.path.isfile(os.path.join(ROOT, 'bin', script)))

    # 9) LuCI 菜单 key 不能带 /cgi-bin/luci/ 前缀，否则菜单不显示
    defaults_path = os.path.join(ROOT, 'config', 'defaults.sh')
    r = subprocess.run(['sh', '-c', '. "$1"; luci_menu_key "$STATUS_URL"',
                        '_', defaults_path], capture_output=True, text=True)
    check('luci menu key from URL', r.stdout.strip() == 'admin/services/momo/status',
          r.stdout.strip() or r.stderr.strip()[:60])
    for script in ('bin/install.sh', 'bin/verify.sh'):
        txt = open(os.path.join(ROOT, script), encoding='utf-8').read()
        check('%s uses shared menu key' % script,
              'luci_menu_key "$STATUS_URL"' in txt)

    # 10) LuCI 兼容自愈脚本必须纳入部署且用 EOF 追加（压缩视图不能靠行首锚点）
    compat = os.path.join(ROOT, 'scripts', 'luci-compat.sh')
    check('scripts/luci-compat.sh exists', os.path.isfile(compat))
    if os.path.isfile(compat):
        txt = open(compat, encoding='utf-8').read()
        check('luci-compat uses EOF append', 'compat appended at EOF' in txt)
        check('luci-compat no line anchor', 'no require line' not in txt)
    inst = open(os.path.join(ROOT, 'bin', 'install.sh'), encoding='utf-8').read()
    check('install.sh installs luci-compat', 'scripts/luci-compat.sh' in inst)
    ver = open(os.path.join(ROOT, 'bin', 'verify.sh'), encoding='utf-8').read()
    check('verify.sh checks luci-compat', 'luci compat self-heal' in ver)

    # 11) DNS 全局出口 + browserleaks 强制代理：端到端生成验证
    gen_py = os.path.join(ROOT, 'core', 'gen.py')
    sub = os.path.join(ROOT, '.verify', 'gensub.yaml')  # 已在生成验证中准备
    if not os.path.isfile(sub):
        sub = os.path.join(tempfile.gettempdir(), 'gensub.yaml')
    outdir = tempfile.mkdtemp(prefix='momo-dns-test-')
    outcfg = os.path.join(outdir, 'out.json')
    if os.path.isfile(sub):
        r = subprocess.run([sys.executable, gen_py, 'build', sub, outcfg,
                            '--no-auto', '--schema', 'v14'],
                           capture_output=True, text=True, cwd=ROOT)
        check('gen build for dns test', r.returncode == 0, r.stderr.strip()[:80])
        if r.returncode == 0 and os.path.isfile(outcfg):
            cfg = json.load(open(outcfg, encoding='utf-8'))
            dns = cfg.get('dns', {})
            tags = [s.get('tag') for s in dns.get('servers', [])]
            check('dns has doh-global server', 'doh-global' in tags, str(tags))
            glob = [s for s in dns.get('servers', []) if s.get('tag') == 'doh-global']
            if glob:
                check('doh-global detours via proxy', glob[0].get('detour') == 'PROXY',
                      str(glob[0].get('detour')))
            check('dns final is doh-global', dns.get('final') == 'doh-global',
                  str(dns.get('final')))
            rules = cfg.get('route', {}).get('rules', [])
            forced = [r for r in rules if 'browserleaks.com' in json.dumps(r, ensure_ascii=False)]
            check('browserleaks forced proxy rule', bool(forced) and
                  forced[0].get('outbound') == 'PROXY', json.dumps(forced, ensure_ascii=False)[:70])
            # geosite-cn DIRECT 必须仍存在且排在强制代理之后
            gidx = [i for i, r in enumerate(rules) if 'geosite-cn' in json.dumps(r)]
            fidx = [i for i, r in enumerate(rules) if 'browserleaks.com' in json.dumps(r)]
            check('force-proxy precedes geosite-cn',
                  bool(gidx) and bool(fidx) and fidx[0] < gidx[0],
                  'forced=%s geosite=%s' % (fidx, gidx))
    # 回退开关：dns_global=false 时 final 应回到 doh-cn
    pol_back = os.path.join(outdir, 'pool.json')
    json.dump({'dns_global': False}, open(pol_back, 'w', encoding='utf-8'))
    if os.path.isfile(sub):
        outcfg2 = os.path.join(outdir, 'out2.json')
        subprocess.run([sys.executable, gen_py, 'build', sub, outcfg2,
                        '--no-auto', '--schema', 'v14', '--policy', pol_back],
                       capture_output=True, text=True, cwd=ROOT)
        if os.path.isfile(outcfg2):
            dns2 = json.load(open(outcfg2, encoding='utf-8')).get('dns', {})
            check('dns_global=false falls back', dns2.get('final') == 'doh-cn',
                  str(dns2.get('final')))

    print('--- summary: PASS=%d FAIL=%d ---' % (PASS, FAIL))
    sys.exit(0 if FAIL == 0 else 1)


if __name__ == '__main__':
    main()
