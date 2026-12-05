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

var INTERVALS = [
	[ 300,   '5 分钟' ],
	[ 1800,  '30 分钟' ],
	[ 3600,  '1 小时' ],
	[ 21600, '6 小时' ],
	[ 86400, '24 小时' ]
];

function refresh() {
	return Promise.all([ callWans(), callList() ]).then(function(r) {
		wans = (r[0] && r[0].wans) || [];
		rules = (r[1] && r[1].rules) || [];
		if (document.body.classList.contains('modal-overlay-active')) return;
		render();
	}).catch(function() {});
}

function shortList(list, n) {
	list = list || [];
	if (list.length === 0) return '—';
	var head = list.slice(0, n || 3).join(', ');
	return list.length > (n || 3) ? head + ' …' : head;
}

// 一条规则的两侧是独立的：源侧只放地址，目的侧可以是地址、域名、文件、链接。
function srcText(r) {
	return shortList(r.src);
}

function dstText(r) {
	var parts = [];

	if ((r.dst || []).length) parts.push('地址 ' + (r.dst || []).length + ' 项');
	if ((r.domain || []).length) parts.push('域名 ' + (r.domain || []).length + ' 项');
	if (r.file) parts.push('文件 ' + r.file);
	if (r.url) {
		var iv = INTERVALS.filter(function(x) { return x[0] === Number(r.url_interval); })[0];
		parts.push('链接（' + (iv ? iv[1] : (r.url_interval || 3600) + ' 秒') + '刷新）');
	}
	return parts.length ? parts.join(' + ') : '—';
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
				E('div', { style: 'color:#666;font-size:90%' }, [ r.family.toUpperCase() ]),
				E('div', { style: 'word-break:break-all' }, [ srcText(r) ])
			]),
			E('td', {}, [
				E('div', { style: 'word-break:break-all' }, [ dstText(r) ]),
				(r.dst || []).length
					? E('div', { style: 'color:#666;font-size:90%;word-break:break-all' }, [
						shortList(r.dst, 2) ])
					: ''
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
						var copy = JSON.parse(JSON.stringify(r));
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

// 多行文本 <-> 数组。逗号、空白都当分隔符，方便从别处粘贴。
function lines(v) {
	return String(v || '').split(/[\s,]+/).filter(function(x) { return x.length > 0; });
}

function area(placeholder, value, rows) {
	return E('textarea', {
		rows: rows || 4, style: 'width:100%;font-family:monospace',
		placeholder: placeholder
	}, [ (value || []).join('\n') ]);
}

function edit(r) {
	r = r || {
		name: '', label: '', enabled: true, family: 'v4',
		src: [], dst: [], domain: [], file: '', url: '', url_interval: 3600,
		egress: '', nexthop: ''
	};

	// 兼容老规则：match/value 还留在配置里的，展示时折进对应的框
	var legacy = function(side) { return (r.match === side) ? (r.value || []) : []; };
	var srcInit = (r.src || []).concat(legacy('src'));
	var dstInit = (r.dst || []).concat(legacy('dst'));
	var domInit = (r.domain || []).concat(legacy('domain'));

	var f = {
		label: E('input', { 'class': 'cbi-input-text', value: r.label || '', style: 'width:20em' }),
		family: E('select', { 'class': 'cbi-input-select' }, [
			E('option', { value: 'v4', selected: r.family === 'v4' ? 'selected' : null }, [ 'IPv4' ]),
			E('option', { value: 'v6', selected: r.family === 'v6' ? 'selected' : null }, [ 'IPv6' ])
		]),
		src: area('192.168.1.0/24\n192.168.2.100', srcInit),
		dst: area('1.2.3.4\n10.0.0.0/8', dstInit),
		domain: area('example.com\nwww.example.org', domInit, 3),
		file: E('input', { 'class': 'cbi-input-text', value: r.file || '',
			placeholder: '/etc/multilink/sets/mylist.txt', style: 'width:28em' }),
		url: E('input', { 'class': 'cbi-input-text', value: r.url || '',
			placeholder: 'https://example.com/list.txt', style: 'width:28em' }),
		url_interval: E('select', { 'class': 'cbi-input-select' }, INTERVALS.map(function(x) {
			return E('option', {
				value: x[0],
				selected: Number(r.url_interval || 3600) === x[0] ? 'selected' : null
			}, [ x[1] ]);
		})),
		egress: E('select', { 'class': 'cbi-input-select' }, wans.map(function(w) {
			return E('option', { value: w.name, selected: r.egress === w.name ? 'selected' : null }, [
				(w.label || w.name) + ' — ' + (w.device || '?')
			]);
		})),
		nexthop: E('input', { 'class': 'cbi-input-text', value: r.nexthop || '',
			placeholder: '留空则用该链路的默认网关', style: 'width:20em' }),
		enabled: E('input', { type: 'checkbox', checked: r.enabled ? 'checked' : null })
	};

	if (wans.length === 0) f.egress.appendChild(E('option', { value: '' }, [ '（请先在第一页添加 WAN）' ]));

	showForm((r.name ? '编辑策略' : '新建策略'), [
		E('div', { 'class': 'cbi-section' }, [
			E('p', {}, [ '名称 ', f.label, ' 协议族 ', f.family, ' 启用 ', f.enabled ]),
			E('p', {}, [ '出口 ', f.egress ]),
			E('p', {}, [ '下一跳 ', f.nexthop ])
		]),

		E('div', { 'class': 'cbi-section' }, [
			E('h4', {}, [ '源地址 / 网段' ]),
			f.src,
			E('p', { style: 'color:#666;font-size:90%' }, [
				'一批内网地址单独走某个出口时只填这里就够了。留空表示不限来源。'
			])
		]),

		E('div', { 'class': 'cbi-section' }, [
			E('h4', {}, [ '目的' ]),
			E('div', { style: 'margin:.3em 0' }, [ E('strong', {}, [ '目的地址 / 网段' ]), f.dst ]),
			E('div', { style: 'margin:.3em 0' }, [ E('strong', {}, [ '域名' ]), f.domain ]),
			E('p', {}, [ '本地文件 ', f.file ]),
			E('p', {}, [ '远程链接 ', f.url, ' 每 ', f.url_interval, ' 拉取一次' ]),
			E('p', { style: 'color:#666;font-size:90%;line-height:1.6' }, [
				'四个框可以同时用，也可以只填一个。文件和链接里一行一个，IP/CIDR 直接下发，',
				'其余当域名解析；远程链接的副本存在 /etc/multilink/remote/ 下，',
				'拉取失败继续用旧副本。',
				'源和目的同时有内容时走 nftables 打标（ip rule from 表达不了"只对某些目的"）。'
			])
		])
	], [
		E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]),
		' ',
		E('button', {
			'class': 'btn cbi-button cbi-button-save',
			click: function() {
				var data = {
					name: r.name,
					label: f.label.value.trim() || '',
					enabled: f.enabled.checked,
					family: f.family.value,
					src: lines(f.src.value),
					dst: lines(f.dst.value),
					domain: lines(f.domain.value),
					file: f.file.value.trim(),
					url: f.url.value.trim(),
					url_interval: Number(f.url_interval.value),
					egress: f.egress.value,
					nexthop: f.nexthop.value.trim()
				};

				if (!data.src.length && !data.dst.length && !data.domain.length &&
				    !data.file && !data.url) {
					alert('至少要填一侧的匹配内容');
					return;
				}
				if (!f.egress.value) {
					alert('请选择出口');
					return;
				}

				return callSave(JSON.stringify(data)).then(function(res) {
					ui.hideModal();
					if (res && res.ok === false)
						ui.addNotification(null, E('p', {}, [ res.error || '保存失败' ]), 'danger');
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
					E('th', { 'class': 'th' }, [ '源' ]),
					E('th', { 'class': 'th' }, [ '目的' ]),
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
