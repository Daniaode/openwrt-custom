'use strict';
'require view';
'require rpc';
'require ui';
'require poll';


// 这个 LuCI 的签名是 ui.showModal(title, children, ...classes)，第三个参数是
// **class 名**而不是按钮数组。按老写法传 [btn1, btn2] 时 LuCI 会把
// "[object HTMLButtonElement]" 塞进 classList.add()，抛 InvalidCharacterError，
// 弹窗只建出空壳 —— 界面上看不出任何错，点按钮像没反应。
// 所以按钮一律包进 .button-row 当内容传。
function showForm(title, children, buttons) {
	var body = (children || []).slice();

	if (buttons && buttons.length)
		body.push(E('div', { 'class': 'button-row' }, buttons));

	return ui.showModal(title, body);
}

var callWans = rpc.declare({ object: 'wanmgr', method: 'wans' });
var callGet = rpc.declare({ object: 'wanmgr', method: 'balance_get' });
var callSave = rpc.declare({ object: 'wanmgr', method: 'balance_save', params: [ 'data' ] });

var wans = [], members = [], report = [];
var autoRefresh = true;
var rowEls = {};          // wan name -> { el, statusCell }
var renderedKey = null;   // 成员集合 + 权重的快照；null = 必须整表重建

var COLORS = { ok: '#2e7d32', warn: '#ef6c00', fail: '#c62828', none: '#9e9e9e' };
var WORDS  = { ok: '正常', warn: '丢包', fail: '断网', none: '未检测' };

function reportFor(wan, fam) {
	var g = report.filter(function(r) { return r.family === fam; })[0];
	if (!g) return null;
	return g.members.filter(function(m) { return m.wan === wan; })[0] || null;
}

function wanFor(name) {
	return wans.filter(function(w) { return w.name === name; })[0] || null;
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

function statusHtml(fam, wan) {
	var m = reportFor(wan, fam);
	var s = m ? m.status : 'none';
	return '%s %s <span style="color:#666">%s</span>'.format(
		'<span style="display:inline-block;width:9px;height:9px;border-radius:50%;margin-right:3px;background:%s;opacity:%s"></span>'
			.format(COLORS[s] || COLORS.none, (m && m.up) ? 1 : 0.45),
		fam, WORDS[s] || s);
}

function key() {
	// 前缀不能省：成员为空时 join 出来是空串，而空串正好等于「强制重建」
	// 时赋的旧值，整表就再也不会重建，删掉最后一个成员后行会一直留着。
	return 'k:' + members.map(function(m) { return m.wan + ':' + m.weight + ':' + m.enabled; }).join(',');
}

function refresh() {
	return Promise.all([ callWans(), callGet() ]).then(function(r) {
		wans = (r[0] && r[0].wans) || [];
		var d = r[1] || {};
		members = (d.members || []).map(function(m) {
			return { wan: m.wan, weight: Number(m.weight) || 1, enabled: m.enabled !== false };
		});
		report = d.report || [];
		if (!autoRefresh || document.body.classList.contains('modal-overlay-active')) return;
		render();
	}).catch(function() {});
}

function statusCellsOnly() {
	members.forEach(function(m) {
		var r = rowEls[m.wan];
		if (!r) return;
		r.v4.innerHTML = statusHtml('v4', m.wan);
		r.v6.innerHTML = statusHtml('v6', m.wan);
	});
}

function render() {
	var body = document.getElementById('bl-body');
	if (!body) return;

	// 成员集合和权重都没变时，只更新状态文字。
	// 以前每 5 秒整表重建，权重下拉框展开到一半就被销毁，看起来像"自己刷新了"。
	var k = key();
	if (k === renderedKey && body.firstChild) {
		statusCellsOnly();
		return;
	}
	renderedKey = k;
	rowEls = {};

	while (body.firstChild) body.removeChild(body.firstChild);

	if (members.length === 0) {
		body.appendChild(E('tr', {}, [
			E('td', { colspan: 6, style: 'text-align:center;color:#777;padding:1.5em' }, [
				'还没有成员。点上方「添加成员」把 WAN 加进来。'
			])
		]));
		return;
	}

	members.forEach(function(m, idx) {
		var w = wanFor(m.wan) || { name: m.wan, label: m.wan, device: '?' };
		var c4 = E('td', {}, []);
		var c6 = E('td', {}, []);

		c4.innerHTML = statusHtml('v4', m.wan);
		c6.innerHTML = statusHtml('v6', m.wan);
		rowEls[m.wan] = { v4: c4, v6: c6 };

		body.appendChild(E('tr', {}, [
			E('td', {}, [
				E('strong', {}, [ w.label || w.name ]),
				E('div', { style: 'color:#666;font-size:90%' }, [ w.device || '—' ])
			]),
			E('td', {}, [ String(m.weight) ]),
			c4,
			c6,
			E('td', {}, [
				m.enabled
					? E('span', { style: 'color:#2e7d32' }, '参与')
					: E('span', { style: 'color:#9e9e9e' }, '暂停')
			]),
			E('td', { style: 'white-space:nowrap' }, [
				E('button', { 'class': 'btn', click: function() { editMember(idx); } }, [ '编辑' ]),
				' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-remove',
					click: function() {
						if (!confirm('从聚合里移除「%s」？'.format(w.label || m.wan))) return;
						members.splice(idx, 1);
						renderedKey = null;
						render();
						apply();
					}
				}, [ '删除' ])
			])
		]));
	});
}

function apply() {
	return callSave(JSON.stringify({ members: members.filter(function(m) { return m.enabled; })
		.map(function(m) { return { wan: m.wan, weight: m.weight }; }),
		disabled: members.filter(function(m) { return !m.enabled; }).map(function(m) { return m.wan; })
	})).then(function() {
		ui.addNotification(null, E('p', {}, [ '已应用' ]), 'info');
		renderedKey = null;
		return refresh();
	});
}

function weightSelect(v) {
	var sel = E('select', { 'class': 'cbi-input-select' }, []);
	for (var i = 1; i <= 10; i++) {
		sel.appendChild(E('option', { value: i, selected: Number(v) === i ? 'selected' : null }, [
			String(i) ]));
	}
	return sel;
}

function editMember(idx) {
	var m = members[idx];
	var w = wanFor(m.wan) || { label: m.wan, device: '?' };
	var weight = weightSelect(m.weight);
	var enabled = E('input', { type: 'checkbox', checked: m.enabled ? 'checked' : null });

	showForm('编辑成员 — ' + (w.label || m.wan), [
		E('div', { 'class': 'cbi-section' }, [
			E('p', {}, [ '权重 1–10 决定选中概率，3 比 1 大约是 3 倍流量。' ]),
			E('p', {}, [ '权重 ', weight ]),
			E('p', {}, [ E('label', {}, [ enabled, ' 参与聚合' ]) ]),
			E('p', { style: 'color:#666;font-size:90%' }, [
				'暂停不删除：保留权重，方便临时摘掉一条线路。'
			])
		])
	], [
		E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]),
		' ',
		E('button', {
			'class': 'btn cbi-button cbi-button-save',
			click: function() {
				members[idx].weight = Number(weight.value);
				members[idx].enabled = enabled.checked;
				ui.hideModal();
				renderedKey = null;
				render();
				return apply();
			}
		}, [ '保存' ])
	]);
}

function addMember() {
	var taken = members.map(function(m) { return m.wan; });
	var avail = wans.filter(function(w) { return taken.indexOf(w.name) < 0; });

	if (avail.length === 0) {
		ui.addNotification(null, E('p', {}, [
			'没有可添加的 WAN。先在「WAN 与链路检测」页添加，或编辑已有成员的权重。'
		]), 'warning');
		return;
	}

	var sel = E('select', { 'class': 'cbi-input-select' }, avail.map(function(w) {
		return E('option', { value: w.name }, [ (w.label || w.name) + ' — ' + (w.device || '?') ]);
	}));
	var weight = weightSelect(1);

	showForm('添加成员', [
		E('div', { 'class': 'cbi-section' }, [
			E('p', {}, [ 'WAN ', sel ]),
			E('p', {}, [ '权重 ', weight ])
		])
	], [
		E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]),
		' ',
		E('button', {
			'class': 'btn cbi-button cbi-button-add',
			click: function() {
				members.push({ wan: sel.value, weight: Number(weight.value), enabled: true });
				ui.hideModal();
				renderedKey = null;
				render();
				return apply();
			}
		}, [ '添加' ])
	]);
}

return view.extend({
	load: function() { return refresh(); },

	render: function() {
		var toggle = E('input', {
			type: 'checkbox', checked: 'checked',
			change: function(ev) { autoRefresh = ev.target.checked; }
		});

		// 状态刷新可以慢一点：成员表本身只在配置变化时重建。
		poll.add(function() {
			return Promise.all([ callWans(), callGet() ]).then(function(r) {
				wans = (r[0] && r[0].wans) || [];
				var d = r[1] || {};
				report = d.report || [];
				if (!autoRefresh || document.body.classList.contains('modal-overlay-active')) return;
				render();
			}).catch(function() {});
		}, 10);

		render();

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ '多链路 — 链路聚合' ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				'按连接分发：内核按五元组哈希选路，所以多客户端、多连接能叠加带宽，',
				'单条 TCP 流仍然只走一条线路（协议限制，不是实现问题）。'
			]),

			E('div', { style: 'margin:1em 0;display:flex;gap:.6em;align-items:center' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-add',
					click: function() { addMember(); }
				}, [ '添加成员' ]),
				E('span', { style: 'margin-left:auto;color:#666;font-size:90%' }, [
					E('label', {}, [ toggle, ' 自动刷新状态' ])
				])
			]),

			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, [ 'WAN' ]),
					E('th', { 'class': 'th' }, [ '权重' ]),
					E('th', { 'class': 'th' }, [ 'IPv4' ]),
					E('th', { 'class': 'th' }, [ 'IPv6' ]),
					E('th', { 'class': 'th' }, [ '参与' ]),
					E('th', { 'class': 'th' }, [ '操作' ])
				]),
				E('tbody', { id: 'bl-body' })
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
