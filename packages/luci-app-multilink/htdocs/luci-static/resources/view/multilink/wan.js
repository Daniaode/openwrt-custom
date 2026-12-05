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

// 检测条件表单比默认弹窗高得多，固定居中时底部的保存按钮会跑到视口外，
// 而且用户经常要一边看链路状态一边改参数。所以让弹窗可以抓着标题栏拖动，
// 内容区自己滚动，横向不超出窗口。
function draggable(modal) {
	// ui.showModal 返回的就是那个 .modal 元素本身（不是遮罩层），
	// 但也兼容拿到遮罩层的情况。
	var box = modal && (modal.classList && modal.classList.contains('modal')
		? modal : modal.querySelector('.modal'));
	if (!box) return modal;

	var head = box.querySelector('h4') || box.firstChild;
	if (!head) return modal;

	box.style.position = 'fixed';
	box.style.margin = '0';
	box.style.width = 'min(56em, 94vw)';
	box.style.maxHeight = '86vh';
	box.style.overflow = 'auto';
	box.style.zIndex = '1100';

	var w = box.offsetWidth, h = box.offsetHeight;
	var x = Math.max(8, (window.innerWidth - w) / 2);
	var y = Math.max(8, (window.innerHeight - h) / 2);
	box.style.left = x + 'px';
	box.style.top = y + 'px';

	head.style.cursor = 'move';
	head.style.userSelect = 'none';
	head.title = '按住拖动';

	var ox = 0, oy = 0, dragging = false;

	function move(ev) {
		if (!dragging) return;
		var nx = ev.clientX - ox, ny = ev.clientY - oy;
		// 不让标题栏被拖出视口，否则就抓不回来了
		nx = Math.min(Math.max(nx, -w + 120), window.innerWidth - 120);
		ny = Math.min(Math.max(ny, 0), window.innerHeight - 40);
		box.style.left = nx + 'px';
		box.style.top = ny + 'px';
		ev.preventDefault();
	}

	function up() {
		dragging = false;
		document.removeEventListener('mousemove', move);
		document.removeEventListener('mouseup', up);
	}

	head.addEventListener('mousedown', function(ev) {
		// 标题栏里没有输入控件，这里不需要过滤
		dragging = true;
		var r = box.getBoundingClientRect();
		ox = ev.clientX - r.left;
		oy = ev.clientY - r.top;
		document.addEventListener('mousemove', move);
		document.addEventListener('mouseup', up);
		ev.preventDefault();
	});

	return modal;
}

function openForm(title, children, buttons) {
	var m = showForm(title, children, buttons);
	draggable(m);
	return m;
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
	// 弹窗里正在编辑时不要重建表格：弹窗是挂在 body 上的独立节点，重建不会
	// 弄丢它，但表格刷新会让用户看不到自己刚改的那一行之外的变化。
	return callWans().then(function(r) {
		state = r || { ts: 0, wans: [] };
		if (document.body.classList.contains('modal-overlay-active')) return;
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

		openForm('添加 WAN', [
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
	var out = { ping: [], dns: [], arp: false };
	(list || []).forEach(function(p) {
		var i = p.indexOf(':'), k = p.slice(0, i), v = p.slice(i + 1);
		if (k === 'ping') out.ping.push(v);
		else if (k === 'dns') out.dns.push(v);
		else if (k === 'arp') out.arp = true;
	});
	return out;
}

// 一行「目标 + 测试 + 删除」。目标可以是多个 IP 或域名，后端本来就是按
// 空格分隔的 list，所以这里只是让用户不必手写空格。
function targetRow(fam, type, value, res, placeholder, device) {
	var input = E('input', {
		'class': 'cbi-input-text', value: value || '',
		placeholder: placeholder || '', style: 'min-width:18em'
	});

	var rowEl = E('div', { style: 'display:flex;gap:.4em;align-items:center;margin:.2em 0' }, [
		input,
		E('button', {
			'class': 'btn',
			click: function() {
				var t = input.value.trim();
				if (!t) return;
				res.textContent = '测试中…';
				return callTest(device || '', fam, type, t).then(function(r) {
					r = r || {};
					if (type === 'dns') {
						res.textContent = '%s：%s'.format(
							t, r.verdict === 'ok' ? '解析成功' : '解析失败');
					} else {
						res.textContent = '%s：%s，延迟 %s ms，丢包 %s%%'.format(
							fam.toUpperCase(), r.verdict === 'ok' ? '通' : '不通',
							r.rtt || 0, r.loss || 0);
					}
				}).catch(function() { res.textContent = '测试失败'; });
			}
		}, [ '测试' ]),
		E('button', {
			'class': 'btn cbi-button cbi-button-remove',
			click: function() { if (rowEl.parentNode) rowEl.parentNode.removeChild(rowEl); }
		}, [ '×' ])
	]);

	return { el: rowEl, input: input };
}

function targetEditor(fam, type, values, res, placeholder, device) {
	var box = E('div', {}, []);
	var rows = [];

	function add(v) {
		var r = targetRow(fam, type, v, res, placeholder, device);
		rows.push(r);
		box.appendChild(r.el);
	}

	(values || []).forEach(function(v) { add(v); });
	if (rows.length === 0) add('');

	return {
		el: E('div', {}, [
			box,
			E('button', {
				'class': 'btn cbi-button cbi-button-add',
				style: 'margin-top:.3em',
				click: function() { add(''); }
			}, [ '＋ 添加目标' ])
		]),
		values: function() {
			return rows.map(function(r) { return r.input.value.trim(); })
				.filter(function(v) { return v.length > 0; });
		}
	};
}

function openProbe(w) {
	var p4 = parseProbes(w.probe4), p6 = parseProbes(w.probe6);

	var res = E('div', { style: 'margin-top:.6em;min-height:1.4em;color:#444' }, []);

	var f = {
		label: E('input', { 'class': 'cbi-input-text', value: w.label || '' }),
		on4:   E('input', { type: 'checkbox', checked: w.v4 ? 'checked' : null }),
		arp4:  E('input', { type: 'checkbox', checked: p4.arp ? 'checked' : null }),
		on6:   E('input', { type: 'checkbox', checked: w.v6 ? 'checked' : null })
	};

	// 测试按钮需要知道设备名，统一从这里读，避免每个按钮各自闭包
	var ed4p = targetEditor('v4', 'ping', p4.ping, res, '223.5.5.5', w.device);
	var ed4d = targetEditor('v4', 'dns',  p4.dns,  res, 'www.qq.com', w.device);
	var ed6p = targetEditor('v6', 'ping', p6.ping, res, '2400:3200::1', w.device);
	var ed6d = targetEditor('v6', 'dns',  p6.dns,  res, 'www.qq.com', w.device);

	openForm('链路检测 — ' + (w.label || w.name), [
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
			E('div', { style: 'margin:.3em 0' }, [ E('strong', {}, [ 'Ping 目标' ]), ed4p.el ]),
			E('div', { style: 'margin:.3em 0' }, [ E('strong', {}, [ 'DNS 域名' ]), ed4d.el ]),
			E('p', {}, [ E('label', {}, [ f.arp4, ' ARP 检测网关（PPPoE 自动降级为 Ping）' ]) ])
		]),

		E('div', { 'class': 'cbi-section' }, [
			E('h4', {}, [ 'IPv6' ]),
			E('p', {}, [ E('label', {}, [ f.on6, ' 启用 IPv6 检测' ]) ]),
			E('div', { style: 'margin:.3em 0' }, [ E('strong', {}, [ 'Ping 目标' ]), ed6p.el ]),
			E('div', { style: 'margin:.3em 0' }, [ E('strong', {}, [ 'DNS 域名' ]), ed6d.el ]),
			E('p', { style: 'color:#666' }, [ '没有 IPv6 地址的链路会显示为灰色，不算故障。' ])
		]),

		res
	], [
		E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]),
		' ',
		E('button', {
			'class': 'btn cbi-button cbi-button-save',
			click: function() {
				var p4l = [], p6l = [];

				if (f.on4.checked) {
					ed4p.values().forEach(function(v) { p4l.push('ping:' + v); });
					ed4d.values().forEach(function(v) { p4l.push('dns:' + v); });
					if (f.arp4.checked) p4l.push('arp:auto');
				}
				if (f.on6.checked) {
					ed6p.values().forEach(function(v) { p6l.push('ping:' + v); });
					ed6d.values().forEach(function(v) { p6l.push('dns:' + v); });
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
