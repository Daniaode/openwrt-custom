'use strict';
'require view';
'require rpc';
'require ui';
'require poll';

var callWans = rpc.declare({ object: 'wanmgr', method: 'wans' });
var callGet = rpc.declare({ object: 'wanmgr', method: 'balance_get' });
var callSave = rpc.declare({ object: 'wanmgr', method: 'balance_save', params: [ 'data' ] });

var wans = [], conf = { members: [] }, report = [];

var COLORS = { ok: '#2e7d32', warn: '#ef6c00', fail: '#c62828', none: '#9e9e9e' };
var WORDS  = { ok: '正常', warn: '丢包', fail: '断网', none: '未检测' };

function reportFor(wan, fam) {
	var g = report.filter(function(r) { return r.family === fam; })[0];
	if (!g) return null;
	return g.members.filter(function(m) { return m.wan === wan; })[0] || null;
}

function memberFor(wan) {
	return conf.members.filter(function(m) { return m.wan === wan; })[0] || null;
}

function refresh() {
	return Promise.all([ callWans(), callGet() ]).then(function(r) {
		wans = (r[0] && r[0].wans) || [];
		conf = r[1] || { members: [] };
		report = (r[1] && r[1].report) || [];
		render();
	}).catch(function() {});
}

function dot(fam, wan) {
	var m = reportFor(wan, fam);
	var s = m ? m.status : 'none';
	var on = m ? m.up : false;
	return E('span', {
		style: 'display:inline-block;width:9px;height:9px;border-radius:50%;margin-right:3px;background:%s;opacity:%s'
			.format(COLORS[s] || COLORS.none, on ? 1 : 0.45)
	});
}

function render() {
	var body = document.getElementById('bl-body');
	if (!body) return;

	while (body.firstChild) body.removeChild(body.firstChild);

	if (wans.length === 0) {
		body.appendChild(E('tr', {}, [
			E('td', { colspan: 6, style: 'text-align:center;color:#777;padding:1.5em' }, [
				'还没有 WAN。先去第一页添加。'
			])
		]));
		return;
	}

	wans.forEach(function(w) {
		var m = memberFor(w.name);
		var on = m ? m.enabled !== false : false;

		var cb = E('input', { type: 'checkbox', 'data-wan': w.name, checked: on ? 'checked' : null });

		var weights = E('select', { 'class': 'cbi-input-select', 'data-wan': w.name, disabled: on ? null : 'disabled' });
		for (var i = 1; i <= 10; i++) {
			weights.appendChild(E('option', {
				value: i,
				selected: (m && Number(m.weight) === i) || (!m && i === 1) ? 'selected' : null
			}, [ String(i) ]));
		}

		cb.addEventListener('change', function() {
			weights.disabled = !cb.checked;
		});

		body.appendChild(E('tr', {}, [
			E('td', {}, [ cb ]),
			E('td', {}, [
				E('strong', {}, [ w.label || w.name ]),
				E('div', { style: 'color:#666;font-size:90%' }, [ w.device || '—' ])
			]),
			E('td', {}, [ weights ]),
			E('td', {}, [
				dot('v4', w.name), 'v4 ', E('span', { style: 'color:#666' }, [
					(reportFor(w.name, 'v4') ? WORDS[reportFor(w.name, 'v4').status] : '未启用')
				])
			]),
			E('td', {}, [
				dot('v6', w.name), 'v6 ', E('span', { style: 'color:#666' }, [
					(reportFor(w.name, 'v6') ? WORDS[reportFor(w.name, 'v6').status] : '未启用')
				])
			]),
			E('td', {}, [ w.primary ? E('span', { style: 'color:#2e7d32' }, '默认路由') : '' ])
		]));
	});
}

function collect() {
	var members = [], disabled = [];

	wans.forEach(function(w) {
		var cb = document.querySelector('input[data-wan="%s"]'.format(w.name));
		var sel = document.querySelector('select[data-wan="%s"]'.format(w.name));
		if (!cb) return;
		if (cb.checked) members.push({ wan: w.name, weight: Number(sel ? sel.value : 1) });
		else disabled.push(w.name);
	});

	return { members: members, disabled: disabled };
}

function save() {
	var d = collect();

	if (d.members.length === 0) {
		if (!confirm('没有勾选任何成员，聚合会被清空。继续？')) return Promise.resolve();
	}

	return callSave(JSON.stringify(d)).then(function() {
		ui.addNotification(null, E('p', {}, [ '已应用' ]), 'info');
		return refresh();
	});
}

return view.extend({
	load: function() { return refresh(); },

	render: function() {
		poll.add(function() { return refresh(); }, 5);

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ '多链路 — 链路聚合' ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				'按连接分发：内核按五元组哈希选路，所以多客户端、多连接能叠加带宽，',
				'单条 TCP 流仍然只走一条线路（协议限制，不是实现问题）。'
			]),

			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, [ '参与' ]),
					E('th', { 'class': 'th' }, [ 'WAN' ]),
					E('th', { 'class': 'th' }, [ '权重' ]),
					E('th', { 'class': 'th' }, [ 'IPv4' ]),
					E('th', { 'class': 'th' }, [ 'IPv6' ]),
					E('th', { 'class': 'th' }, [ '备注' ])
				]),
				E('tbody', { id: 'bl-body' })
			]),

			E('div', { style: 'margin-top:1em' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-save',
					click: function() { return save(); }
				}, [ '保存并应用' ])
			]),

			E('div', { style: 'margin-top:1em;color:#666;font-size:90%;line-height:1.7' }, [
				E('div', {}, [ '• 权重 1–10 决定选中概率，例如 3:1 大约是 3 倍流量。' ]),
				E('div', {}, [ '• 断网的成员会被自动剔出，恢复后按阈值重新加入，不需要手动干预。' ]),
				E('div', {}, [ '• 只有从 LAN 进来的转发流量参与聚合；路由器自身流量仍走主路由表。' ]),
				E('div', {}, [ '• IPv6 的哈希策略由内核固定为三层，不跟随 IPv4 的按连接设置。' ])
			])
		]);
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
