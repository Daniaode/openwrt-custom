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
var callList = rpc.declare({ object: 'wanmgr', method: 'policy_list' });
var callSave = rpc.declare({ object: 'wanmgr', method: 'policy_save', params: [ 'data' ] });
var callRemove = rpc.declare({ object: 'wanmgr', method: 'policy_remove', params: [ 'name' ] });

var wans = [], rules = [];

var MATCH = { src: '源地址', dst: '目的地址', domain: '域名' };

function refresh() {
	return Promise.all([ callWans(), callList() ]).then(function(r) {
		wans = (r[0] && r[0].wans) || [];
		rules = (r[1] && r[1].rules) || [];
		render();
	}).catch(function() {});
}

function render() {
	var body = document.getElementById('pl-body');
	if (!body) return;

	while (body.firstChild) body.removeChild(body.firstChild);

	if (rules.length === 0) {
		body.appendChild(E('tr', {}, [
			E('td', { colspan: 6, style: 'text-align:center;color:#777;padding:1.5em' }, [
				'还没有策略。默认情况下所有流量走系统默认路由。'
			])
		]));
		return;
	}

	rules.forEach(function(r) {
		body.appendChild(E('tr', {}, [
			E('td', {}, [ E('strong', {}, [ r.label || r.name ]) ]),
			E('td', {}, [
				E('div', {}, [ r.family.toUpperCase() + ' · ' + (MATCH[r.match] || r.match) ]),
				E('div', { style: 'color:#666;font-size:90%;word-break:break-all' }, [
					(r.value || []).slice(0, 3).join(', ') + ((r.value || []).length > 3 ? ' …' : '')
				])
			]),
			E('td', {}, [
				E('code', {}, [ r.egress || '—' ]),
				r.nexthop ? E('div', { style: 'color:#666;font-size:90%' }, [ '下一跳 ' + r.nexthop ]) : ''
			]),
			E('td', {}, [
				r.enabled
					? E('span', { style: 'color:#2e7d32' }, '启用')
					: E('span', { style: 'color:#9e9e9e' }, '停用')
			]),
			E('td', { style: 'white-space:nowrap' }, [
				E('button', { 'class': 'btn', click: function() { edit(r); } }, [ '编辑' ]),
				' ',
				E('button', {
					'class': 'btn',
					click: function() {
						var copy = Object.assign({}, r);
						copy.name = '';
						copy.family = (r.family === 'v6') ? 'v4' : 'v6';
						copy.label = (r.label || r.name) + ' (IPv' + (copy.family === 'v6' ? '6' : '4') + ')';
						edit(copy);
					}
				}, [ '复制为 IPv' + (r.family === 'v6' ? '4' : '6') ]),
				' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-remove',
					click: function() {
						if (!confirm('删除策略「%s」？'.format(r.label || r.name))) return;
						callRemove(r.name).then(refresh);
					}
				}, [ '删除' ])
			])
		]));
	});
}

function edit(r) {
	r = r || { name: '', label: '', enabled: true, family: 'v4', match: 'dst', egress: '', nexthop: '', value: [] };

	var f = {
		label: E('input', { 'class': 'cbi-input-text', value: r.label || '', style: 'width:20em' }),
		family: E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: 'v4', selected: r.family === 'v4' ? 'selected' : null }, [ 'IPv4' ]),
			E('option', { value: 'v6', selected: r.family === 'v6' ? 'selected' : null }, [ 'IPv6' ])
		]),
		match: E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: 'dst', selected: r.match === 'dst' ? 'selected' : null }, [ '目的地址 / 网段' ]),
			E('option', { value: 'src', selected: r.match === 'src' ? 'selected' : null }, [ '源地址 / 网段' ]),
			E('option', { value: 'domain', selected: r.match === 'domain' ? 'selected' : null }, [ '域名' ])
		]),
		value: E('textarea', {
			rows: 5, style: 'width:100%;font-family:monospace',
			placeholder: r.match === 'domain' ? 'example.com\nwww.example.org' : '1.2.3.4\n10.0.0.0/8'
		}, [ (r.value || []).join('\n') ]),
		egress: E('select', { 'class': 'cbi-input-select' }, wans.map(function(w) {
			return E('option', { value: w.name, selected: r.egress === w.name ? 'selected' : null }, [
				(w.label || w.name) + ' — ' + (w.device || '?')
			]);
		})),
		nexthop: E('input', { 'class': 'cbi-input-text', value: r.nexthop || '', placeholder: '留空则用该链路的默认网关', style: 'width:20em' }),
		enabled: E('input', { type: 'checkbox', checked: r.enabled ? 'checked' : null })
	};

	if (wans.length === 0) f.egress.appendChild(E('option', { value: '' }, [ '（请先在第一页添加 WAN）' ]));

	showForm((r.name ? '编辑策略' : '新建策略'), [
		E('div', { 'class': 'cbi-section' }, [
			E('p', {}, [ '名称 ', f.label ]),
			E('p', {}, [ '协议族 ', f.family, ' 启用 ', f.enabled ]),
			E('p', {}, [ '匹配方式 ', f.match ]),
			E('div', { style: 'margin:.4em 0' }, [ f.value ]),
			E('p', { style: 'color:#666;font-size:90%' }, [
				'一行一个。域名只在 DNS 解析后生效，每 30 分钟刷新一次；',
				'域名规则走 nftables 打标，会绕过 DNS 的直连 IP 不受影响。'
			]),
			E('p', {}, [ '出口 ', f.egress ]),
			E('p', {}, [ '下一跳 ', f.nexthop ])
		])
	], [
		E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]),
		' ',
		E('button', {
			'class': 'btn cbi-button cbi-button-save',
			click: function() {
				var v = f.value.value.split(/[\s,]+/).filter(function(x) { return x.length > 0; });

				if (v.length === 0) {
					alert('匹配内容不能为空');
					return;
				}
				if (!f.egress.value) {
					alert('请选择出口');
					return;
				}

				var data = {
					name: r.name,
					label: f.label.value.trim() || '',
					enabled: f.enabled.checked,
					family: f.family.value,
					match: f.match.value,
					egress: f.egress.value,
					nexthop: f.nexthop.value.trim(),
					value: v
				};

				return callSave(JSON.stringify(data)).then(function(res) {
					ui.hideModal();
					if (res && res.ok === false) ui.addNotification(null, E('p', {}, [ res.error || '保存失败' ]), 'danger');
					return refresh();
				});
			}
		}, [ '保存' ])
	]);
}

return view.extend({
	load: function() { return refresh(); },

	render: function() {
		poll.add(function() { return refresh(); }, 5);

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ '多链路 — 策略路由' ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				'把指定的源/目的/域名固定送到某条 WAN。规则优先级固定为 900 起，',
				'编号越小越先生效；聚合规则在 950，不会抢在策略前面。'
			]),

			E('div', { style: 'margin:1em 0' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-add',
					click: function() { edit(null); }
				}, [ '新建策略' ])
			]),

			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, [ '名称' ]),
					E('th', { 'class': 'th' }, [ '匹配' ]),
					E('th', { 'class': 'th' }, [ '出口' ]),
					E('th', { 'class': 'th' }, [ '状态' ]),
					E('th', { 'class': 'th' }, [ '操作' ])
				]),
				E('tbody', { id: 'pl-body' })
			])
		]);
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
