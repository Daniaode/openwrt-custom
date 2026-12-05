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
var callCandidates = rpc.declare({ object: 'wanmgr', method: 'candidates' });
var callAdd = rpc.declare({ object: 'wanmgr', method: 'add', params: [ 'iface' ] });
var callUpdate = rpc.declare({ object: 'wanmgr', method: 'update', params: [ 'data' ] });
var callRemove = rpc.declare({ object: 'wanmgr', method: 'remove', params: [ 'name' ] });
var callTest = rpc.declare({ object: 'wanmgr', method: 'test',
	params: [ 'device', 'family', 'type', 'target' ] });

var state = { ts: 0, wans: [] };

var COLORS = { ok: '#2e7d32', warn: '#ef6c00', fail: '#c62828', none: '#9e9e9e' };
var WORDS  = { ok: '正常', warn: '丢包', fail: '断网', none: '未检测' };

function dot(status, size) {
	return E('span', {
		style: 'display:inline-block;width:%dpx;height:%dpx;border-radius:50%%;vertical-align:middle;background:%s'
			.format(size || 10, size || 10, COLORS[status] || COLORS.none)
	});
}

function famBadge(fam, st) {
	var s = st ? st.status : 'none';
	return E('span', {
		style: 'margin-right:.6em;color:%s;white-space:nowrap'.format(COLORS[s] || COLORS.none)
	}, [ '● ' + fam.toUpperCase() ]);
}

function bestFamily(w) {
	var f4 = w.status && w.status.families && w.status.families.v4,
	    f6 = w.status && w.status.families && w.status.families.v6,
	    pick = null;

	if (f4 && f4.status !== 'none') pick = f4;
	else if (f6 && f6.status !== 'none') pick = f6;
	return pick;
}

function overall(w) {
	return (w.status && w.status.overall) || 'none';
}

function statusCell(w) {
	var o = overall(w), fams = (w.status && w.status.families) || {};

	return E('div', {}, [
		E('div', { style: 'margin-bottom:2px' }, [ dot(o), ' ', WORDS[o] || o ]),
		E('div', { style: 'font-size:90%' }, [
			famBadge('v4', fams.v4), famBadge('v6', fams.v6)
		])
	]);
}

function metricsCell(w) {
	var f = bestFamily(w);
	if (!f) return E('span', { style: 'color:#9e9e9e' }, '—');
	return E('span', {}, [ '%d ms / %d%%'.format(f.rtt || 0, f.loss || 0) ]);
}

function row(w) {
	return E('tr', { 'data-name': w.name }, [
		E('td', {}, [ E('strong', {}, [ w.label || w.name ]) ]),
		E('td', {}, [
			E('div', {}, [ w.iface || '—' ]),
			E('div', { style: 'color:#666;font-size:90%' }, [ w.device || '—' ])
		]),
		E('td', {}, [ w.primary ? E('span', { style: 'color:#2e7d32' }, '是') : '否' ]),
		E('td', {}, [ statusCell(w) ]),
		E('td', {}, [ metricsCell(w) ]),
		E('td', { style: 'white-space:nowrap' }, [
			E('button', {
				'class': 'btn cbi-button cbi-button-action',
				click: function() { openProbe(w); }
			}, [ '检测条件' ]),
			' ',
			E('button', {
				'class': 'btn cbi-button cbi-button-remove',
				click: function() { removeWan(w); }
			}, [ '删除' ])
		])
	]);
}

function renderTable() {
	var body = document.getElementById('ml-body');
	if (!body) return;

	while (body.firstChild) body.removeChild(body.firstChild);

	if (!state.wans || state.wans.length === 0) {
		body.appendChild(E('tr', {}, [
			E('td', { colspan: 6, style: 'text-align:center;color:#777;padding:1.5em' }, [
				'还没有添加 WAN，点上方「添加 WAN」开始'
			])
		]));
		return;
	}

	state.wans.forEach(function(w) { body.appendChild(row(w)); });
}

function refresh() {
	return callWans().then(function(r) {
		state = r || { ts: 0, wans: [] };
		renderTable();
	}).catch(function() {});
}

function openAdd() {
	return callCandidates().then(function(r) {
		var list = ((r && r.candidates) || []).filter(function(c) { return !c.used; });

		if (list.length === 0) {
			ui.addNotification(null, E('p', {}, [ '没有可添加的接口。请先在「网络 → 接口」里配置好 WAN。' ]), 'warning');
			return;
		}

		var rows = list.map(function(c, i) {
			var r = E('input', { type: 'radio', name: 'ml-iface', value: c.iface });
			if (i === 0) r.checked = true;
			return E('tr', {}, [
				E('td', {}, [ r ]),
				E('td', {}, [ E('strong', {}, [ c.iface ]) ]),
				E('td', {}, [ c.device ]),
				E('td', {}, [ c.proto ]),
				E('td', {}, [ c.addr4 || '—' ]),
				E('td', {}, [ c.addr6 || '—' ]),
				E('td', {}, [ c.primary ? '是' : '' ])
			]);
		});

		showForm('添加 WAN', [
			E('p', {}, [ '从 netifd 已有的接口里选择一个。IPv6 会自动跟随同名接口检测。' ]),
			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', {}, [ '' ]), E('th', {}, [ '接口' ]), E('th', {}, [ '设备' ]),
					E('th', {}, [ '协议' ]), E('th', {}, [ 'IPv4' ]), E('th', {}, [ 'IPv6' ]),
					E('th', {}, [ '默认路由' ])
				])
			].concat(rows))
		], [
			E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]),
			' ',
			E('button', {
				'class': 'btn cbi-button cbi-button-apply',
				click: function() {
					var picked = document.querySelector('input[name="ml-iface"]:checked');
					if (!picked) return;
					return callAdd(picked.value).then(function(res) {
						ui.hideModal();
						if (res && res.ok === false) {
							ui.addNotification(null, E('p', {}, [ res.error || '添加失败' ]), 'danger');
						} else {
							ui.addNotification(null, E('p', {}, [ '已添加 ' + picked.value ]), 'info');
						}
						return refresh();
					});
				}
			}, [ '添加' ])
		]);
	});
}

function parseProbes(list) {
	var out = { ping: '', dns: '', arp: false };
	(list || []).forEach(function(p) {
		var i = p.indexOf(':'), k = p.slice(0, i), v = p.slice(i + 1);
		if (k === 'ping') out.ping = v;
		else if (k === 'dns') out.dns = v;
		else if (k === 'arp') out.arp = true;
	});
	return out;
}

function openProbe(w) {
	var p4 = parseProbes(w.probe4), p6 = parseProbes(w.probe6);

	var f = {
		label:  E('input', { 'class': 'cbi-input-text', value: w.label || '' }),
		on4:    E('input', { type: 'checkbox', checked: w.v4 ? 'checked' : null }),
		ping4:  E('input', { 'class': 'cbi-input-text', placeholder: '223.5.5.5', value: p4.ping }),
		dns4:   E('input', { 'class': 'cbi-input-text', placeholder: 'www.qq.com', value: p4.dns }),
		arp4:   E('input', { type: 'checkbox', checked: p4.arp ? 'checked' : null }),
		on6:    E('input', { type: 'checkbox', checked: w.v6 ? 'checked' : null }),
		ping6:  E('input', { 'class': 'cbi-input-text', placeholder: '2400:3200::1', value: p6.ping }),
		dns6:   E('input', { 'class': 'cbi-input-text', placeholder: 'www.qq.com', value: p6.dns }),
		res:    E('div', { style: 'margin-top:.6em;min-height:1.4em' }, [])
	};

	function testBtn(fam, input) {
		return E('button', {
			'class': 'btn',
			click: function() {
				var target = input.value.trim();
				if (!target) return;
				f.res.textContent = '测试中…';
				return callTest(w.device, fam, 'ping', target).then(function(r) {
					r = r || {};
					f.res.textContent = '%s：%s，延迟 %s ms，丢包 %s%%'.format(
						fam.toUpperCase(), r.verdict === 'ok' ? '通' : '不通',
						r.rtt || 0, r.loss || 0);
				});
			}
		}, [ '测试' ]);
	}

	showForm('链路检测 — ' + (w.label || w.name), [
		E('div', { 'class': 'cbi-section' }, [
			E('label', {}, [ '名称 ', f.label ]),
			E('p', { style: 'color:#666' }, [
				'接口 ', E('code', {}, [ w.iface || '—' ]), ' / 设备 ',
				E('code', {}, [ w.device || '—' ])
			])
		]),

		E('div', { 'class': 'cbi-section' }, [
			E('h4', {}, [ 'IPv4' ]),
			E('p', {}, [ E('label', {}, [ f.on4, ' 启用 IPv4 检测' ]) ]),
			E('p', {}, [ 'Ping 目标 ', f.ping4, ' ', testBtn('v4', f.ping4) ]),
			E('p', {}, [ 'DNS 域名 ', f.dns4 ]),
			E('p', {}, [ E('label', {}, [ f.arp4, ' ARP 检测网关（PPPoE 自动降级为 Ping）' ]) ])
		]),

		E('div', { 'class': 'cbi-section' }, [
			E('h4', {}, [ 'IPv6' ]),
			E('p', {}, [ E('label', {}, [ f.on6, ' 启用 IPv6 检测' ]) ]),
			E('p', {}, [ 'Ping 目标 ', f.ping6, ' ', testBtn('v6', f.ping6) ]),
			E('p', {}, [ 'DNS 域名 ', f.dns6 ]),
			E('p', { style: 'color:#666' }, [ '没有 IPv6 地址的链路会显示为灰色，不算故障。' ])
		]),

		f.res
	], [
		E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]),
		' ',
		E('button', {
			'class': 'btn cbi-button cbi-button-save',
			click: function() {
				var p4l = [], p6l = [];

				if (f.on4.checked) {
					if (f.ping4.value.trim()) p4l.push('ping:' + f.ping4.value.trim());
					if (f.dns4.value.trim())  p4l.push('dns:' + f.dns4.value.trim());
					if (f.arp4.checked)       p4l.push('arp:auto');
				}
				if (f.on6.checked) {
					if (f.ping6.value.trim()) p6l.push('ping:' + f.ping6.value.trim());
					if (f.dns6.value.trim())  p6l.push('dns:' + f.dns6.value.trim());
				}

				var data = {
					name: w.name,
					label: f.label.value.trim() || w.label,
					primary: w.primary ? 1 : 0,
					v4: f.on4.checked ? 1 : 0,
					v6: f.on6.checked ? 1 : 0,
					arp: (f.on4.checked && f.arp4.checked) ? 1 : 0,
					probe4: p4l,
					probe6: p6l
				};

				return callUpdate(JSON.stringify(data)).then(function() {
					ui.hideModal();
					return refresh();
				});
			}
		}, [ '保存' ])
	]);
}

function removeWan(w) {
	if (!confirm('删除 WAN「%s」？只会移除监控配置，不影响网络接口本身。'.format(w.label || w.name)))
		return Promise.resolve();

	return callRemove(w.name).then(function() { return refresh(); });
}

return view.extend({
	load: function() {
		return refresh();
	},

	render: function() {
		var self = this;

		var table = E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, [ '名称' ]),
				E('th', { 'class': 'th' }, [ '接口 / 设备' ]),
				E('th', { 'class': 'th' }, [ '默认路由' ]),
				E('th', { 'class': 'th' }, [ '状态' ]),
				E('th', { 'class': 'th' }, [ '延迟 / 丢包' ]),
				E('th', { 'class': 'th' }, [ '操作' ])
			]),
			E('tbody', { id: 'ml-body' })
		]);

		poll.add(function() { return refresh(); }, 3);

		renderTable();

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ '多链路 — WAN 与链路检测' ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				'这里只管理检测与出口选择，不改动「网络 → 接口」里的拨号配置。',
				' 状态每 3 秒刷新；绿=正常，橙=丢包，红=断网，灰=未配置。'
			]),

			E('div', { style: 'margin:1em 0' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-add',
					click: function() { openAdd(); }
				}, [ '添加 WAN' ])
			]),

			table,

			E('div', { style: 'margin-top:1em;color:#666;font-size:90%' }, [
				'默认路由指当前持有默认网关的那个 WAN。其它 WAN 需要靠策略路由或聚合使用，',
				'不会自动接管默认出口。'
			])
		]);
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
