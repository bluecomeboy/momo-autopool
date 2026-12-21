'use strict';
'require view';
'require fs';
'require rpc';

// 自愈：LuCI 把菜单树缓存在 sessionStorage['luci-session-store']，按会话 ID 隔离。
// Ctrl+F5 不会清 sessionStorage；旧会话缓存缺少 status 时标签栏不显示入口。
// 这里检测一次并清掉旧菜单缓存后重载；标记位防止死循环。
(function flushStaleMenuCache() {
    try {
        var sid = (L.env && L.env.sessionid) || '00000000000000000000000000000000';
        var raw = window.sessionStorage.getItem('luci-session-store');
        if (!raw) return;
        var store = JSON.parse(raw);
        var s = store && store[sid];
        if (!s || !s.menu) return;
        var kids = s.menu.children && s.menu.children.admin &&
            s.menu.children.admin.children &&
            s.menu.children.admin.children.services &&
            s.menu.children.admin.children.services.children &&
            s.menu.children.admin.children.services.children.momo &&
            s.menu.children.admin.children.services.children.momo.children;
        if (kids && kids.status) {
            window.sessionStorage.removeItem('momo_menu_flush');
            return;
        }
        delete s.menu;
        window.sessionStorage.setItem('luci-session-store', JSON.stringify(store));
        if (window.sessionStorage.getItem('momo_menu_flush') !== '1') {
            window.sessionStorage.setItem('momo_menu_flush', '1');
            window.location.reload();
        }
    } catch (e) {}
})();

const callRebuild = rpc.declare({
    object: 'momo.rebuild',
    method: 'trigger',
    expect: { '': {} }
});

const callSafeRestart = rpc.declare({
    object: 'momo.rebuild',
    method: 'safe_restart',
    expect: { '': {} }
});

const callSetHeartbeat = rpc.declare({
    object: 'momo.rebuild',
    method: 'set_heartbeat',
    expect: { '': {} }
});

const callSetPolicy = rpc.declare({
    object: 'momo.rebuild',
    method: 'set_policy',
    expect: { '': {} }
});

// ---- card style, scoped to this view -------------------------------------
const CSS = [
    '.mcard-page{--mc-bg:#151515;--mc-line:#30343a;--mc-dim:#8b9096;--mc-txt:#e8eaed}',
    '.mcard-page .mc-btnmsg{font-size:12px;color:#8b9096}',
    '.mcard-grid{display:flex;flex-wrap:wrap;gap:9px;margin:12px 0 10px}',
    '.mcard-box{box-sizing:border-box;flex:1 1 150px;min-width:142px;max-width:250px;',
    '  background:var(--mc-bg);border:1px solid var(--mc-line);border-radius:10px;',
    '  padding:11px 13px;color:var(--mc-txt);box-shadow:0 1px 2px rgba(0,0,0,.25)}',
    '.mcard-box.mc-wide{flex:2 1 250px;max-width:none}',
    '.mcard-box.mc-ok{border-color:#2f7d4f}',
    '.mcard-box.mc-run{border-color:#3b6ea5}',
    '.mcard-box.mc-warn{border-color:#a8791f}',
    '.mcard-box.mc-fail{border-color:#a33b3b}',
    '.mcard-box .mc-k{font-size:11px;color:var(--mc-dim);letter-spacing:.4px}',
    '.mcard-box .mc-v{font-size:21px;font-weight:650;line-height:1.25;margin-top:5px;',
    '  white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-variant-numeric:tabular-nums}',
    '.mcard-box .mc-v.mc-green{color:#4ade80}',
    '.mcard-box .mc-v.mc-blue{color:#60a5fa}',
    '.mcard-box .mc-v.mc-red{color:#f87171}',
    '.mcard-box .mc-v.mc-orange{color:#fbbf24}',
    '.mcard-box .mc-v.mc-sm{font-size:15px;font-family:monospace;letter-spacing:.5px}',
    '.mcard-box .mc-s{font-size:11px;color:var(--mc-dim);margin-top:5px;line-height:1.45}',
    '.mcard-box .mc-spark{height:25px;margin-top:4px}',
    '.mcard-box .mc-bar{height:4px;background:#33383e;border-radius:4px;margin-top:8px;overflow:hidden}',
    '.mcard-box .mc-bar i{display:block;height:100%;width:34%;background:#60a5fa;',
    '  animation:mc-flow 1.6s linear infinite}',
    '@keyframes mc-flow{from{transform:translateX(-110%)}to{transform:translateX(330%)}}',
    '.mcard-detail{background:var(--mc-bg);border:1px solid var(--mc-line);border-radius:10px;',
    '  padding:10px 13px;font-size:12px;line-height:1.7;color:#c7cbd0;white-space:pre-wrap;',
    '  word-break:break-all;margin-top:4px}',
    '.mcard-set{box-sizing:border-box;display:flex;flex-wrap:wrap;align-items:center;gap:8px;',
    '  background:var(--mc-bg);border:1px solid var(--mc-line);border-radius:10px;padding:6px 11px}',
    '.mcard-set .mc-k{font-size:12px;color:#c7cbd0}',
    '.mcard-set .mc-hint{font-size:12px;color:#8b9096}',
    '.mcard-set label{display:inline-flex;align-items:center;gap:4px;font-size:12px;',
    '  color:var(--mc-dim);white-space:nowrap}',
    '.mcard-set input{box-sizing:border-box;width:58px;height:26px;line-height:24px;padding:0 6px;',
    '  background:#222;border:1px solid #3c4249;border-radius:4px;color:var(--mc-txt);font-size:12px}',
    '.mcard-set .btn{box-sizing:border-box;height:26px;line-height:24px;padding:0 12px;font-size:12px}',
    '.mcard-set .mc-msg{font-size:12px;color:#8b9096}',
    '.mcard-set .mc-sep{color:#444;font-size:12px;margin:0 2px}'
].join('\n');

function sparkSVG(vals, color) {
    if (!vals || vals.length < 2) return '';
    var a = vals.filter(function (v) { return typeof v === 'number' && isFinite(v); });
    if (a.length < 2) return '';
    var lo = Math.min.apply(null, a), hi = Math.max.apply(null, a);
    var span = (hi - lo) || 1;
    var pts = a.map(function (v, i) {
        var x = (i / (a.length - 1)) * 100;
        var y = 24 - ((v - lo) / span) * 20 - 2;
        return x.toFixed(1) + ',' + y.toFixed(1);
    }).join(' ');
    return '<svg viewBox="0 0 100 25" preserveAspectRatio="none" style="width:100%;height:25px;display:block">' +
        '<polyline points="' + pts + '" fill="none" stroke="' + color +
        '" stroke-width="1.8" vector-effect="non-scaling-stroke" stroke-linejoin="round"/></svg>';
}

function card(label, value, sub, cls, color, vals, sparkColor) {
    var kids = [
        E('div', { 'class': 'mc-k' }, label),
        E('div', { 'class': 'mc-v' + (color ? ' ' + color : '') }, value)
    ];
    if (sub) kids.push(E('div', { 'class': 'mc-s' }, sub));
    if (vals && vals.length > 1) kids.push(E('div', { 'class': 'mc-spark' }));
    var el = E('div', { 'class': 'mcard-box' + (cls ? ' ' + cls : '') }, kids);
    if (vals && vals.length > 1 && el.lastChild)
        el.lastChild.innerHTML = sparkSVG(vals, sparkColor || '#60a5fa');
    return el;
}

return view.extend({
    render: function () {
        var btn = E('button', { 'class': 'btn', 'id': 'momo-rebuild-btn' }, _('手动重建'));
        var btnMsg = E('span', {
            'id': 'momo-rebuild-btn-msg',
            'class': 'mc-msg'
        }, '');

        var srBtn = E('button', { 'class': 'btn', 'id': 'momo-safe-restart-btn' }, _('安全重启'));
        var srMsg = E('span', {
            'id': 'momo-safe-restart-btn-msg',
            'class': 'mc-msg'
        }, '');

        var grid = E('div', { 'id': 'momo-status-grid', 'class': 'mcard-grid' }, _('读取中…'));

        var staleInput = E('input', {
            'type': 'number', 'id': 'momo-hb-stale',
            'min': '60', 'max': '3600', 'step': '30', 'value': '300'
        });
        var cronInput = E('input', {
            'type': 'number', 'id': 'momo-hb-cron',
            'min': '1', 'max': '60', 'step': '1', 'value': '2'
        });
        var saveBtn = E('button', { 'class': 'btn', 'id': 'momo-hb-save' }, _('保存设置'));
        var saveMsg = E('span', { 'id': 'momo-hb-msg', 'class': 'mc-msg' }, '');
        var settingsCard = E('div', { 'class': 'mcard-set' }, [
            E('span', { 'class': 'mc-k' }, _('心跳设置')),
            E('span', { 'class': 'mc-hint' }, _('无心跳多久判异常 / 自愈巡检频率')),
            E('label', {}, [ _('过期'), staleInput, '秒' ]),
            E('label', {}, [ _('巡检'), cronInput, '分钟' ]),
            saveBtn, saveMsg
        ]);

        var bwInput = E('input', {
            'type': 'number', 'id': 'momo-policy-bw',
            'min': '0', 'max': '100000', 'step': '50', 'value': '300'
        });
        var bwSaveBtn = E('button', { 'class': 'btn', 'id': 'momo-policy-save' }, _('保存门槛'));
        var bwMsg = E('span', { 'id': 'momo-policy-msg', 'class': 'mc-msg' }, '');
        var policyCard = E('div', { 'class': 'mcard-set' }, [
            E('span', { 'class': 'mc-k' }, _('探测门槛')),
            E('span', { 'class': 'mc-hint' }, _('节点带宽低于此值不入池，0 表示关闭门槛')),
            E('label', {}, [ _('下限'), bwInput, 'KB/s' ]),
            bwSaveBtn, bwMsg,
            E('span', { 'class': 'mc-sep' }, '|'),
            btn, btnMsg,
            E('span', { 'class': 'mc-sep' }, '|'),
            srBtn, srMsg
        ]);

        var detail = E('div', {
            'id': 'momo-status-detail',
            'class': 'mcard-detail'
        }, '');

        var node = E('div', { 'id': 'momo-rebuild-page', 'class': 'mcard-page' }, [
            E('style', {}, CSS),
            grid,
            settingsCard,
            policyCard,
            detail
        ]);

        var settingsLoaded = false;

        function dur(sec) {
            sec = Math.max(0, Math.floor(sec));
            if (sec >= 3600)
                return Math.floor(sec / 3600) + '小时' + Math.floor((sec % 3600) / 60) + '分';
            return Math.floor(sec / 60) + '分' + (sec % 60) + '秒';
        }

        function update() {
            fs.read('__STATUS_JSON__')
                .then(function (raw) { return JSON.parse(raw); })
                .then(function (d) {
                    var g = document.getElementById('momo-status-grid');
                    var det = document.getElementById('momo-status-detail');
                    if (!g || !det) return;

                    if (!settingsLoaded) {
                        var si = document.getElementById('momo-hb-stale');
                        var ci = document.getElementById('momo-hb-cron');
                        var bi = document.getElementById('momo-policy-bw');
                        if (si && ci) {
                            si.value = d.guard_stale_sec || 300;
                            ci.value = d.guard_cron_min || 2;
                            if (bi && typeof d.min_bandwidth_kbs === 'number')
                                bi.value = d.min_bandwidth_kbs;
                            settingsLoaded = true;
                        }
                    }

                    var st = d.state;
                    var stCls = { running: 'mc-run', ok: 'mc-ok', warn: 'mc-warn', fail: 'mc-fail' }[st] || '';
                    var stCol = { running: 'mc-blue', ok: 'mc-green', warn: 'mc-orange', fail: 'mc-red' }[st] || '';
                    var stVal = { running: '⟳ 重建中', ok: '✓ 已完成', warn: '⚠ 守望者停', fail: '✕ 失败回滚' }[st] || '? 未知';
                    var stSub;
                    if (st === 'running')
                        stSub = (d.phase || '准备中') + ' · 已运行 ' + dur(d.elapsed || 0);
                    else if (st === 'ok')
                        stSub = '完成于 ' + d.last_run + ' · AUTO ' + (d.pool == null ? '—' : d.pool) + ' / UDP ' + (d.udp_pool == null ? '—' : d.udp_pool);
                    else
                        stSub = '上次 ' + (d.last_run || '无记录');

                    var watchVal = d.watch_alive ? '运行中' : '未运行';
                    var watchSub = d.watch_alive
                        ? 'PID ' + (d.watch_pid || '—') + ' · ' + (d.watch_uptime_text || '')
                        : '订阅变化不会自动重建';
                    var guardVal = { ok: '正常', stale: '过期', unknown: '无心跳' }[d.guard_state] || (d.guard_state || '未知');
                    var guardCol = d.guard_state === 'ok' ? 'mc-green' : (d.guard_state === 'unknown' ? 'mc-orange' : 'mc-red');
                    var guardSub = '心跳 ' + (d.guard_age_text || '—') + (d.guard_cron ? ' · cron 2分' : ' · cron 未配');

                    var hp = d.pool_hist || [], hu = d.udp_hist || [];
                    var peakP = hp.length ? Math.max.apply(null, hp.filter(function (x) { return typeof x === 'number'; })) : null;

                    var statusCard = card('重建状态', stVal, stSub, 'mc-wide ' + stCls, stCol);
                    if (st === 'running') {
                        statusCard.appendChild(E('div', { 'class': 'mc-bar' }, E('i', {})));
                    }

                    var lr = (d.last_run || '').split(' ');
                    var lrTime = lr.length > 1 ? lr[1] : (d.last_run || '—');
                    var lrDate = lr.length > 1 ? lr[0] : '';

                    g.innerHTML = '';
                    g.appendChild(statusCard);
                    g.appendChild(card('守望者', watchVal, watchSub, '', d.watch_alive ? 'mc-green' : 'mc-red'));
                    g.appendChild(card('自愈程序', guardVal, guardSub, '', guardCol));
                    g.appendChild(card('AUTO 池', d.pool == null ? '—' : String(d.pool),
                        (peakP != null ? '峰值 ' + peakP + ' · ' : '') + '候选 ' + (d.candidates == null ? '—' : d.candidates),
                        '', 'mc-green', hp, '#4ade80'));
                    g.appendChild(card('UDP 池', d.udp_pool == null ? '—' : String(d.udp_pool),
                        '实测 ' + (d.measure_lines == null ? '—' : d.measure_lines) + ' 条',
                        '', 'mc-blue', hu, '#60a5fa'));
                    g.appendChild(card('上次完成', lrTime,
                        (lrDate ? lrDate + ' · ' : '') + (d.last_result || ''), '', 'mc-blue'));
                    g.appendChild(card('订阅签名', (d.sig || '—').slice(0, 10),
                        '标记 ' + (d.tag || '—'), '', 'mc-sm'));

                    det.textContent = [
                        '当前步骤: ' + (d.phase_raw || '—'),
                        '重建 PID: ' + (d.build_pid || '无') + '   本次启动: ' + (d.started_at || '—'),
                        '自愈心跳: ' + (d.guard_heartbeat || '无') + ' (' + (d.guard_age_text || '—') +
                            ') · 过期阈值 ' + (d.guard_stale_sec || '—') + '秒 · 巡检 ' + (d.guard_cron_min || '—') + '分钟',
                        '自愈上次重启: ' + (d.guard_last_restart || '无记录'),
                        '自愈上次动作: ' + (d.guard_last_action || '无'),
                        '完整签名: ' + (d.sig || '—'),
                        '探测门槛: ' + (typeof d.min_bandwidth_kbs === 'number' ? d.min_bandwidth_kbs + ' KB/s' : '—') + '（下次重建生效）',
                        '状态更新: ' + d.updated_at
                    ].join('\n');
                })
                .catch(function (e) {
                    var g = document.getElementById('momo-status-grid');
                    if (g) g.textContent = '? 状态读取失败：' + e;
                });
        }

        bwSaveBtn.addEventListener('click', function () {
            var bw = document.getElementById('momo-policy-bw').value;
            if (!/^\d+$/.test(bw)) {
                bwMsg.textContent = '请输入整数';
                return;
            }
            bwSaveBtn.disabled = true;
            bwMsg.textContent = '保存中…';
            callSetPolicy({ min_bw: bw }).then(function (res) {
                bwSaveBtn.disabled = false;
                bwMsg.textContent = (res && res.success)
                    ? '✓ 已保存，下次重建生效'
                    : '未保存：' + ((res && res.message) || '未知原因');
                settingsLoaded = false;
                update();
            }).catch(function (e) {
                bwSaveBtn.disabled = false;
                bwMsg.textContent = '调用失败：' + e;
            });
        });

        saveBtn.addEventListener('click', function () {
            var stale = document.getElementById('momo-hb-stale').value;
            var minutes = document.getElementById('momo-hb-cron').value;
            if (!/^\d+$/.test(stale) || !/^\d+$/.test(minutes)) {
                saveMsg.textContent = '请输入整数';
                return;
            }
            saveBtn.disabled = true;
            saveMsg.textContent = '保存中…';
            callSetHeartbeat({ stale: stale, minutes: minutes }).then(function (res) {
                saveBtn.disabled = false;
                saveMsg.textContent = (res && res.success)
                    ? '✓ ' + (res.message || '已保存') + '（下一次心跳生效）'
                    : '未保存：' + ((res && res.message) || '未知原因');
                settingsLoaded = false;
                update();
            }).catch(function (e) {
                saveBtn.disabled = false;
                saveMsg.textContent = '调用失败：' + e;
            });
        });

        btn.addEventListener('click', function () {
            if (!confirm('确定立即重新构建 AUTO 池？\n\n预计 20–40 分钟；期间仍走当前稳定的节点配置。')) return;
            btn.disabled = true;
            btnMsg.textContent = '正在提交…';
            callRebuild().then(function (res) {
                btn.disabled = false;
                if (res && res.success) {
                    btnMsg.textContent = '已触发，重建 PID ' + res.pid + '；状态会自动刷新。';
                } else {
                    btnMsg.textContent = '未触发：' + ((res && res.message) || '未知原因');
                }
                update();
            }).catch(function (e) {
                btn.disabled = false;
                btnMsg.textContent = '调用失败：' + e;
            });
        });

        srBtn.addEventListener('click', function () {
            if (!confirm('确定安全重启核心？\n\n【会影响】\n• 全部联网设备断网约 1 分钟，当前连接（视频/下载/游戏）会中断\n• 强制终止当前 sing-box 进程后重新拉起\n\n【不会影响】\n• 节点池、订阅配置、cache.db（fakeip 状态）均保留\n• 重启后自动验证 API 与 YouTube\n\n【互斥保护】\n• 重建或部署进行中会自动拒绝，不会叠加执行\n\n请确认此刻没有其他设备在进行重要连接。')) return;
            srBtn.disabled = true;
            srMsg.textContent = '正在提交…';
            callSafeRestart().then(function (res) {
                srBtn.disabled = false;
                if (res && res.success) {
                    srMsg.textContent = '已触发，重启 PID ' + res.pid + '；约 1 分钟后恢复。';
                    srBtn.disabled = true;
                    setTimeout(function () {
                        srBtn.disabled = false;
                        srMsg.textContent = '重启完成，状态已刷新。';
                        update();
                    }, 75000);
                } else {
                    srMsg.textContent = '未触发：' + ((res && res.message) || '未知原因');
                }
                update();
            }).catch(function (e) {
                srBtn.disabled = false;
                srMsg.textContent = '调用失败：' + e;
            });
        });

        update();
        if (!node._momoStatusTimer)
            node._momoStatusTimer = setInterval(update, 5000);

        return node;
    }
});
