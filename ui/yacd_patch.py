#!/usr/bin/env python3
# Inject a small rebuild-status chip into yacd's index.html and refresh the
# Workbox precache revision so existing PWA clients pick it up.
import hashlib
import os
import re

try:
    import momoenv
    _ENV = momoenv.load()
except Exception:
    _ENV = {}

UI = _ENV.get('UI', '/etc/momo/ui')
STATUS_URL = _ENV.get('STATUS_URL', '/cgi-bin/luci/admin/services/momo/status')
INDEX = os.path.join(UI, 'index.html')
SW = os.path.join(UI, 'sw.js')

CHIP = r'''<div id="momo-rebuild-chip" style="position:fixed;right:12px;bottom:12px;z-index:2147483647;max-width:min(92vw,430px);padding:6px 10px;border-radius:999px;background:rgba(17,24,39,.88);color:#fff;font:12px/1.4 system-ui,-apple-system,sans-serif;box-shadow:0 2px 10px rgba(0,0,0,.28);cursor:pointer;display:flex;align-items:center;gap:7px">
  <span id="momo-rebuild-dot" style="width:8px;height:8px;border-radius:50%;background:#9ca3af;flex:none"></span>
  <span id="momo-rebuild-text">重建状态加载中…</span>
</div>
<script>
(function () {
  var chip = document.getElementById('momo-rebuild-chip');
  var dot = document.getElementById('momo-rebuild-dot');
  var text = document.getElementById('momo-rebuild-text');
  var cur = null, baseAt = Date.now();
  chip.addEventListener('click', function () {
    window.open('http://' + location.hostname + __STATUS_URL__, '_blank');
  });
  function dur(sec) {
    sec = Math.max(0, Math.floor(sec));
    return Math.floor(sec / 60) + '分' + (sec % 60) + '秒';
  }
  function render() {
    if (!cur) return;
    var d = cur;
    var color = { running: '#f59e0b', ok: '#22c55e', fail: '#ef4444', warn: '#f97316', unknown: '#9ca3af' }[d.state] || '#9ca3af';
    dot.style.background = color;
    var extra = d.state === 'running' ? (Date.now() - baseAt) / 1000 : 0;
    var s;
    if (d.state === 'running') {
      s = '⟳ 重建中' + (d.phase ? ' · ' + d.phase : '') + ' · ' + dur((d.elapsed || 0) + extra);
    } else if (d.state === 'ok') {
      s = '✓ 池 ' + d.pool + '/' + d.udp_pool + ' · 完成于 ' + d.last_run;
    } else if (d.state === 'fail') {
      s = '✕ 上次失败 ' + d.last_run;
    } else if (d.state === 'warn') {
      s = '⚠ 守望者未运行 · 上次 ' + d.last_run;
    } else {
      s = '? 状态未知';
    }
    var wm = d.watch_alive ? '守✓' : '守✗';
    var gm = d.guard_state === 'ok' ? '愈✓' : (d.guard_state === 'stale' ? '愈!' : '愈?');
    if (d.state !== 'running') s += ' · ' + wm + gm;
    text.textContent = s;
    chip.title = [
      '更新时间 ' + d.updated_at,
      d.phase_raw ? '当前步骤: ' + d.phase_raw : '',
      '守望者: ' + (d.watch_alive ? '运行中 PID ' + d.watch_pid + ' (' + d.watch_uptime_text + ')' : '未运行'),
      '自愈: ' + ({ ok: '正常', stale: '心跳过期', unknown: '无心跳' }[d.guard_state] || d.guard_state) +
        ' · 心跳 ' + d.guard_age_text + ' · cron ' + (d.guard_cron ? '每2分钟' : '未配置'),
      '自愈上次动作: ' + (d.guard_last_action || '无'),
      '点击打开路由后台状态页'
    ].filter(Boolean).join('\n');
  }
  function load() {
    fetch('./status.json?t=' + Date.now(), { cache: 'no-store' })
      .then(function (r) { return r.json(); })
      .then(function (d) { cur = d; baseAt = Date.now(); render(); })
      .catch(function () { text.textContent = '? 重建状态暂不可用'; dot.style.background = '#9ca3af'; });
  }
  load();
  setInterval(render, 1000);
  setInterval(load, 10000);
})();
</script>'''


def main():
    chip = CHIP.replace('__STATUS_URL__', repr(STATUS_URL))
    with open(INDEX, encoding='utf-8') as f:
        html = f.read()
    start = html.find('<div id="momo-rebuild-chip"')
    if start >= 0:
        end = html.find('</script>', start)
        if end < 0:
            raise SystemExit('index.html: chip script end not found')
        html = html[:start] + chip + html[end + len('</script>'):]
        with open(INDEX, 'w', encoding='utf-8') as f:
            f.write(html)
        print('index.html: chip replaced')
    else:
        if '</body>' not in html:
            raise SystemExit('index.html: no </body> marker')
        html = html.replace('</body>', chip + '\n  </body>')
        with open(INDEX, 'w', encoding='utf-8') as f:
            f.write(html)
        print('index.html: chip injected')

    digest = hashlib.md5(open(INDEX, 'rb').read()).hexdigest()
    with open(SW, encoding='utf-8') as f:
        sw = f.read()
    new = re.sub(
        r'(\{"revision":")[0-9a-f]{32}(",\s*"url":"index\.html"\})',
        lambda m: m.group(1) + digest + m.group(2),
        sw,
    )
    if new == sw:
        new = re.sub(
            r'("revision":")[^"]+(",\s*"url":"index\.html")',
            lambda m: m.group(1) + digest + m.group(2),
            sw,
        )
    if 'momo-status-skipwaiting' not in new:
        new = new.rstrip() + '\n/* momo-status-skipwaiting */\nself.skipWaiting();clients.claim();\n'
    if new != sw:
        with open(SW, 'w', encoding='utf-8') as f:
            f.write(new)
        print('sw.js: precache revision=' + digest + ', skipWaiting added')
    else:
        print('sw.js: unchanged')


if __name__ == '__main__':
    main()
