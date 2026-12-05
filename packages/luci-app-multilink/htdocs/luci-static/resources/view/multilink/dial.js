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
var callList = rpc.declare({ object: 'wanmgr', method: 'dial_list' });
var callSave = rpc.declare({ object: 'wanmgr', method: 'dial_save', params: [ 'data' ] });
var callRemove = rpc.declare({ object: 'wanmgr', method: 'dial_remove', params: [ 'name' ] });
var callApply = rpc.declare({ object: 'wanmgr', method: 'dial_apply' });
var callClean = rpc.declare({ object: 'wanmgr', method: 'dial_clean' });
var callSession = rpc.declare({ object: 'wanmgr', method: 'dial_session',
	params: [ 'iface', 'action' ] });

var wans = [], lines = [], sessions = [];

function refresh() {
	return Promise.all([ callWans(), callList() ]).then(function(r) {
		wans = (r[0] && r[0].wans) || [];
		lines = (r[1] && r[1].lines) || [];
		sessions = (r[1] && r[1].sessions) || [];
		if (document.body.classList.contains('modal-overlay-active')) return;
		render();
	}).catch(function() {});
}

function wanLabel(name) {
	var w = wans.filter(function(x) { return x.name === name; })[0];
	return w ? (w.label || w.name) : (name || '—');
}

function sessionFor(name) {
	return sessions.filter(function(s) { return s.iface === name; })[0] || null;
}

function render() {
	var body = document.getElementById('dl-body');
	var sbody = document.getElementById('ds-body');
	if (!body || !sbody) return;

	while (body.firstChild) body.removeChild(body.firstChild);
	while (sbody.firstChild) sbody.removeChild(sbody.firstChild);

	if (lines.length === 0) {
		body.appendChild(E('tr', {}, [
			E('td', { colspan: 5, style: 'text-align:center;color:#777;padding:1.5em' }, [
				'没有配置多拨。添加一条线路即可在同一根网线上跑多条 PPPoE 会话。'
			])
		]));
	}

	lines.forEach(function(l) {
		body.appendChild(E('tr', {}, [
			E('td', {}, [ E('strong', {}, [ wanLabel(l.wan) ]) ]),
			E('td', {}, [ String(l.count) + ' 条' ]),
			E('td', {}, [ l.username || '—' ]),
			E('td', {}, [
				l.enabled
					? E('span', { style: 'color:#2e7d32' }, '启用')
					: E('span', { style: 'color:#9e9e9e' }, '停用')
			]),
			E('td', { style: 'white-space:nowrap' }, [
				E('button', { 'class': 'btn', click: function() { edit(l); } }, [ '编辑' ]),
				' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-remove',
					click: function() {
						if (!confirm('删除这条多拨线路？已生成的会话会被一起清理。')) return;
						callRemove(l.name).then(refresh);
					}
				}, [ '删除' ])
			])
		]));
	});

	if (sessions.length === 0) {
		sbody.appendChild(E('tr', {}, [
			E('td', { colspan: 5, style: 'text-align:center;color:#777;padding:1em' }, [ '暂无会话' ])
		]));
		return;
	}

	sessions.forEach(function(s) {
		sbody.appendChild(E('tr', {}, [
			E('td', {}, [ E('code', {}, [ s.iface ]) ]),
			E('td', {}, [ s.device || '—' ]),
			E('td', {}, [
				s.up
					? E('span', { style: 'color:#2e7d32' }, '● 在线')
					: E('span', { style: 'color:#c62828' }, '● 未连接')
			]),
			E('td', {}, [
				E('div', {}, [ s.addr4 || '—' ]),
				s.addr6 ? E('div', { style: 'color:#666;font-size:90%' }, [ s.addr6 ]) : ''
			]),
			E('td', { style: 'white-space:nowrap' }, [
				E('button', {
					'class': 'btn',
					click: function() {
						callSession(s.iface, 'reconnect').then(function() {
							ui.addNotification(null, E('p', {}, [ s.iface + ' 正在重连' ]), 'info');
							setTimeout(refresh, 1500);
						});
					}
				}, [ '重连' ]),
				' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-remove',
					click: function() {
						callSession(s.iface, 'down').then(function() {
							ui.addNotification(null, E('p', {}, [
								s.iface + ' 已断开，看门狗不会再自动拨号；点「重连」恢复。'
							]), 'info');
							setTimeout(refresh, 1500);
						});
					}
				}, [ '断开' ])
			])
		]));
	});
}

function edit(l) {
	l = l || { name: '', enabled: true, wan: '', count: 3, metric: 40, v6: false, username: '', has_password: false };

	var f = {
		wan: E('select', { 'class': 'cbi-input-select' }, wans.map(function(w) {
			return E('option', { value: w.name, selected: l.wan === w.name ? 'selected' : null }, [
				(w.label || w.name) + ' — ' + (w.device || '?')
			]);
		})),
		count: E('input', { 'class': 'cbi-input-text', type: 'number', min: 1, max: 16, value: l.count, style: 'width:6em' }),
		metric: E('input', { 'class': 'cbi-input-text', type: 'number', min: 1, max: 250, value: l.metric, style: 'width:6em' }),
		username: E('input', { 'class': 'cbi-input-text', value: l.username || '', style: 'width:20em' }),
		password: E('input', { 'class': 'cbi-input-text', type: 'password', value: '',
			placeholder: l.has_password ? '已保存，留空则不修改' : '宽带密码', style: 'width:20em' }),
		v6: E('input', { type: 'checkbox', checked: l.v6 ? 'checked' : null }),
		enabled: E('input', { type: 'checkbox', checked: l.enabled !== false ? 'checked' : null })
	};

	if (wans.length === 0) f.wan.appendChild(E('option', { value: '' }, [ '（请先在第一页添加 WAN）' ]));

	showForm(l.name ? '编辑多拨线路' : '新建多拨线路', [
		E('div', { 'class': 'cbi-section' }, [
			E('p', {}, [ '承载网口 ', f.wan, ' 启用 ', f.enabled ]),
			E('p', {}, [ '会话数（同时拨号的 PPPoE 会话数量） ', f.count, ' 起始跃点 ', f.metric ]),
			E('p', { style: 'color:#666;font-size:90%;line-height:1.6' }, [
				'填 3 会生成 3 张 macvlan 网卡、各跑一条独立会话，每条都有自己的 IP，'
				+ '所以带宽能叠加；填 1 就是普通单拨。需要运营商允许同一账号多拨。'
			]),
			E('p', {}, [ '账号 ', f.username ]),
			E('p', {}, [ '密码 ', f.password ]),
			E('p', {}, [ E('label', {}, [ f.v6, ' 同时请求 IPv6 前缀' ]) ]),
			E('p', { style: 'color:#666;font-size:90%;line-height:1.6' }, [
				'每条会话会建一张独立的 macvlan 网卡（MAC 递增），所以需要运营商允许同一账号多拨。',
				'生成的接口会自动注册成 WAN，可在前两页直接用于检测、策略和聚合。'
			])
		])
	], [
		E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]),
		' ',
		E('button', {
			'class': 'btn cbi-button cbi-button-save',
			click: function() {
				var data = {
					name: l.name,
					enabled: f.enabled.checked,
					wan: f.wan.value,
					count: Number(f.count.value),
					metric: Number(f.metric.value),
					v6: f.v6.checked,
					username: f.username.value.trim(),
					password: f.password.value
				};

				if (!data.wan) { alert('请选择承载网口'); return; }

				return callSave(JSON.stringify(data)).then(function(res) {
					ui.hideModal();
					if (res && res.ok === false) ui.addNotification(null, E('p', {}, [ res.error || '保存失败' ]), 'danger');
					return refresh();
				});
			}
		}, [ '保存并应用' ])
	]);
}

return view.extend({
	load: function() { return refresh(); },

	render: function() {
		poll.add(function() { return refresh(); }, 5);

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ '多链路 — 多线多拨' ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				'在一根网线上跑多条 PPPoE 会话。功能上替代原来的多线多拨插件，不再依赖 mwan3。'
			]),

			E('div', { style: 'margin:1em 0' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-add',
					click: function() { edit(null); }
				}, [ '新建线路' ]),
				' ',
				E('button', {
					'class': 'btn',
					click: function() {
						callApply().then(function() {
							ui.addNotification(null, E('p', {}, [ '已重新应用' ]), 'info');
							return refresh();
						});
					}
				}, [ '立即应用' ]),
				' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-remove',
					click: function() {
						if (!confirm('清理所有生成的多拨接口？线路配置会保留，会话全部下线。')) return;
						callClean().then(function() {
							ui.addNotification(null, E('p', {}, [ '已清理' ]), 'info');
							return refresh();
						});
					}
				}, [ '停止全部' ])
			]),

			E('h3', {}, [ '线路配置' ]),
			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, [ '承载 WAN' ]),
					E('th', { 'class': 'th' }, [ '会话数' ]),
					E('th', { 'class': 'th' }, [ '账号' ]),
					E('th', { 'class': 'th' }, [ '状态' ]),
					E('th', { 'class': 'th' }, [ '操作' ])
				]),
				E('tbody', { id: 'dl-body' })
			]),

			E('h3', { style: 'margin-top:1.5em' }, [ '当前会话' ]),
			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, [ '接口' ]),
					E('th', { 'class': 'th' }, [ '设备' ]),
					E('th', { 'class': 'th' }, [ '连接' ]),
					E('th', { 'class': 'th' }, [ '地址' ]),
					E('th', { 'class': 'th' }, [ '操作' ])
				]),
				E('tbody', { id: 'ds-body' })
			])
		]);
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
