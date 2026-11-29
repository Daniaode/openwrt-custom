'use strict';
'require view';
'require rpc';
'require ui';
'require dom';

var callStatus = rpc.declare({
	object: 'luci.speedlimit',
	method: 'status'
});

var callSetLimit = rpc.declare({
	object: 'luci.speedlimit',
	method: 'set_limit',
	params: [ 'ip', 'mac', 'name', 'down', 'unit_dn', 'up', 'unit_up', 'prio' ]
});

var callSetName = rpc.declare({
	object: 'luci.speedlimit',
	method: 'set_name',
	params: [ 'ip', 'name' ]
});

var callKick = rpc.declare({
	object: 'luci.speedlimit',
	method: 'kick',
	params: [ 'ip', 'mac', 'minutes' ]
});

var callUnkick = rpc.declare({
	object: 'luci.speedlimit',
	method: 'unkick',
	params: [ 'ip', 'mac' ]
});

var callBlack = rpc.declare({
	object: 'luci.speedlimit',
	method: 'black',
	params: [ 'ip', 'mac' ]
});

var callUnblack = rpc.declare({
	object: 'luci.speedlimit',
	method: 'unblack',
	params: [ 'ip', 'mac' ]
});

var POLL_MS = 2000;
var UNITS = [ 'kbit', 'mbit', 'gbit' ];
var UNIT_LABEL = { kbit: 'Kbps', mbit: 'Mbps', gbit: 'Gbps' };
var PRIO_LABEL = { '0': '高', '1': '中', '2': '低' };

function fmtBytes(n) {
	n = +n || 0;
	var u = [ 'B', 'KB', 'MB', 'GB', 'TB', 'PB' ], i = 0;
	while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
	return (i === 0 ? n.toFixed(0) : n.toFixed(n < 10 ? 2 : 1)) + ' ' + u[i];
}

function fmtBps(bytesPerSec) {
	return fmtBytes((+bytesPerSec || 0) * 8) + '/s';
}

function splitLimit(mbit) {
	mbit = +mbit || 0;
	if (mbit <= 0) return { val: '', unit: 'mbit' };
	if (mbit >= 1000) return { val: String(+(mbit / 1000).toFixed(3)), unit: 'gbit' };
	if (mbit < 1) return { val: String(Math.round(mbit * 1000)), unit: 'kbit' };
	return { val: String(+mbit.toFixed(3)), unit: 'mbit' };
}

function unitSelect(unit) {
	return E('select', { style: 'font-size:12px;width:78px' }, UNITS.map(function(u) {
		return E('option', { value: u, selected: (u === unit) ? '' : null }, [ UNIT_LABEL[u] ]);
	}));
}

function badge(text, color) {
	return E('span', {
		style: 'display:inline-block;padding:1px 6px;border-radius:3px;font-size:11px;color:#fff;background:' + color
	}, [ text ]);
}

return view.extend({
	load: function() {
		return callStatus();
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	render: function(data) {
		this.data = (data && data.live) ? data : { live: { hosts: [] }, lists: { kicked: [], blacked: [] } };
		this.tab = 'hosts';

		this.tabsEl = E('div', { style: 'margin:10px 0' });
		this.bodyEl = E('div');

		var self = this;
		if (this.timer) clearInterval(this.timer);
		this.timer = setInterval(function() { self.refresh(); }, POLL_MS);

		/* 首帧在所有节点挂载后绘制 */
		window.requestAnimationFrame(function() {
			self.renderTabs();
			self.renderBody();
		});

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ '带宽限速' ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				'基于 tc/HTB 实现，与 Turbo ACC 的 flow offload、BBR 同时开启仍然生效。',
				'限速值留空或 0 表示不限速；优先级「高」的主机在链路跑满时优先获得带宽。'
			]),
			this.tabsEl,
			this.bodyEl
		]);
	},

	renderTabs: function() {
		var self = this;
		var tabs = [ [ 'hosts', '在线主机' ], [ 'kicked', '踢出列表' ], [ 'blacked', '黑名单' ] ];
		dom.content(this.tabsEl, tabs.map(function(t) {
			return E('button', {
				'class': 'btn cbi-button' + (self.tab === t[0] ? ' cbi-button-apply' : ''),
				style: 'margin-right:6px',
				click: function() { self.tab = t[0]; self.renderTabs(); self.renderBody(); }
			}, [ t[1] ]);
		}));
	},

	refresh: function() {
		var self = this;
		return callStatus().then(function(res) {
			if (res && res.live) {
				self.data = res;
				/* 只刷新表格，避免打断正在输入的表单 */
				var active = document.activeElement;
				if (active && (active.tagName === 'INPUT' || active.tagName === 'SELECT'))
					return;
				self.renderBody();
			}
		}).catch(function() {});
	},

	renderBody: function() {
		var live = (this.data && this.data.live) || { hosts: [] };
		var lists = (this.data && this.data.lists) || { kicked: [], blacked: [] };
		if (this.tab === 'hosts') dom.content(this.bodyEl, [ this.renderHosts(live) ]);
		else if (this.tab === 'kicked') dom.content(this.bodyEl, [ this.renderKicked(lists.kicked || []) ]);
		else dom.content(this.bodyEl, [ this.renderBlacked(lists.blacked || []) ]);
	},

	/* 主机行内的输入值在刷新时保留 */
	renderHosts: function(live) {
		var hosts = live.hosts || [];
		var self = this;
		var totalDown = 0, totalUp = 0;
		hosts.forEach(function(h) { totalDown += (+h.rate_down || 0); totalUp += (+h.rate_up || 0); });

		var nowrap = { 'class': 'th', style: 'white-space:nowrap' };
		var head = E('tr', { 'class': 'tr table-titles' }, [
			E('th', nowrap, [ '状态' ]),
			E('th', nowrap, [ '主机 / IP / MAC' ]),
			E('th', nowrap, [ '实时下行' ]),
			E('th', nowrap, [ '实时上行' ]),
			E('th', nowrap, [ '累计下行' ]),
			E('th', nowrap, [ '累计上行' ]),
			E('th', nowrap, [ '下行限速' ]),
			E('th', nowrap, [ '上行限速' ]),
			E('th', nowrap, [ '优先级' ]),
			E('th', nowrap, [ '操作' ])
		]);

		var rows = hosts.map(function(h) {
			var dl = splitLimit(h.down), ul = splitLimit(h.up);
			var dlVal = E('input', { type: 'text', style: 'width:52px', value: dl.val, placeholder: '不限' });
			var dlUnit = unitSelect(dl.unit);
			var ulVal = E('input', { type: 'text', style: 'width:52px', value: ul.val, placeholder: '不限' });
			var ulUnit = unitSelect(ul.unit);
			var prio = E('select', { style: 'min-width:58px' }, [ '0', '1', '2' ].map(function(p) {
				return E('option', { value: p, selected: (String(h.prio) === p) ? '' : null }, [ PRIO_LABEL[p] ]);
			}));

			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, [ h.online ? badge('在线', '#2e7d32') : badge('离线', '#9e9e9e') ]),
				E('td', { 'class': 'td', style: 'white-space:nowrap' }, [
					E('div', { style: 'font-weight:600' }, [
						h.name || h.ip, ' ',
						E('button', {
							'class': 'btn cbi-button cbi-button-action',
							style: 'padding:0 6px;font-size:11px;line-height:16px',
							title: '修改主机名',
							click: function() { return self.askRename(h); }
						}, [ '改名' ])
					]),
					E('div', {}, [ h.ip ]),
					(h.ip6 ? E('div', { style: 'color:#666;font-size:11px' }, [ h.ip6 ]) : ''),
					E('div', { style: 'color:#888;font-size:11px' }, [ h.mac || '未知' ])
				]),
				E('td', { 'class': 'td' }, [ fmtBps(h.rate_down) ]),
				E('td', { 'class': 'td' }, [ fmtBps(h.rate_up) ]),
				E('td', { 'class': 'td' }, [ fmtBytes(h.bytes_down) ]),
				E('td', { 'class': 'td' }, [ fmtBytes(h.bytes_up) ]),
				E('td', { 'class': 'td', style: 'white-space:nowrap' }, [
					E('span', { style: 'display:inline-flex;gap:4px;align-items:center' }, [ dlVal, dlUnit ])
				]),
				E('td', { 'class': 'td', style: 'white-space:nowrap' }, [
					E('span', { style: 'display:inline-flex;gap:4px;align-items:center' }, [ ulVal, ulUnit ])
				]),
				E('td', { 'class': 'td' }, [ prio ]),
				E('td', { 'class': 'td', style: 'white-space:nowrap' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: function() {
							return callSetLimit(h.ip, h.mac, h.name,
								dlVal.value, dlUnit.value, ulVal.value, ulUnit.value, prio.value)
								.then(function() {
									ui.addNotification(null, E('p', {}, [ '已保存 ' + h.ip + ' 的限速' ]), 'info');
									return self.refresh();
								}).catch(function(e) {
									ui.addNotification(null, E('p', {}, [ '保存失败: ' + e ]), 'danger');
								});
						}
					}, [ '保存' ]),
					' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-reset',
						click: function() { return self.askKick(h); }
					}, [ '踢下线' ]),
					' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						click: function() { return self.confirmBlack(h); }
					}, [ '拉黑' ])
				])
			]);
		});

		return E('div', {}, [
			E('div', { style: 'margin-bottom:8px;color:#666' }, [
				'当前合计：下行 ' + fmtBps(totalDown) + '　上行 ' + fmtBps(totalUp) +
				'　在线 ' + hosts.filter(function(h) { return h.online; }).length + ' 台' +
				'　线路 ' + (+live.total_down || 0) + ' Mbps ↓ / ' + (+live.total_up || 0) + ' Mbps ↑' +
				(live.up_perip === false ? '　（上行按 IP 限速未启用）' : '') +
				(live.mwan3 ? '　注意：检测到 mwan3，其 mark 策略可能覆盖上行分类标记，建议关闭多线多拨后再用单机上行限速' : '')
			]),
			E('div', { style: 'overflow-x:auto' }, [
				E('table', { 'class': 'table', style: 'min-width:900px;font-size:12px' },
					[ E('thead', {}, [ head ]), E('tbody', {}, rows) ])
			])
		]);
	},

	askRename: function(h) {
		var self = this;
		var nm = E('input', { type: 'text', value: h.name || '', style: 'width:220px', placeholder: h.ip });
		return ui.showModal('修改主机名 ' + h.ip, [
			E('p', {}, [ '名称会同时写入 DHCP 静态租约，方便在设备列表和 DNS 中识别。' ]),
			E('p', {}, [ nm ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					click: function() {
						var v = (nm.value || '').trim();
						ui.hideModal();
						return callSetName(h.ip, v).then(function() {
							ui.addNotification(null, E('p', {}, [ '已更新 ' + h.ip + ' 的名称' ]), 'info');
							return self.refresh();
						});
					}
				}, [ '确定' ])
			])
		]);
	},

	askKick: function(h) {
		var self = this;
		var mins = E('input', { type: 'text', value: '30', style: 'width:80px' });
		ui.showModal('踢下线 ' + h.ip, [
			E('p', {}, [ '该设备的 IP 与 MAC 将在指定时间内无法接入网络（含 DHCP 请求）。' ]),
			E('p', {}, [ '时长（分钟）：', mins ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					click: function() {
						var m = parseInt(mins.value) || 30;
						ui.hideModal();
						return callKick(h.ip, h.mac, String(m)).then(function() {
							ui.addNotification(null, E('p', {}, [ '已踢下线 ' + h.ip + '（' + m + ' 分钟）' ]), 'info');
							return self.refresh();
						});
					}
				}, [ '确定' ])
			])
		]);
	},

	confirmBlack: function(h) {
		var self = this;
		return ui.showModal('拉黑 ' + h.ip, [
			E('p', {}, [ '将永久禁止该 IP 与 MAC 接入内网，可在黑名单里解除。确认？' ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-negative',
					click: function() {
						ui.hideModal();
						return callBlack(h.ip, h.mac).then(function() {
							ui.addNotification(null, E('p', {}, [ '已拉黑 ' + h.ip ]), 'info');
							return self.refresh();
						});
					}
				}, [ '确定拉黑' ])
			])
		]);
	},

	renderKicked: function(list) {
		var self = this;
		if (!list.length) return E('p', {}, [ '当前没有踢出的设备。' ]);
		var rows = list.map(function(k) {
			var left = Math.max(0, Math.round(((+k.until || 0) - Date.now() / 1000) / 60));
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, [ k.ip ]),
				E('td', { 'class': 'td' }, [ k.mac || '未知' ]),
				E('td', { 'class': 'td' }, [ '剩余 ' + left + ' 分钟' ]),
				E('td', { 'class': 'td' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: function() {
							return callUnkick(k.ip, k.mac).then(function() {
								ui.addNotification(null, E('p', {}, [ '已恢复 ' + k.ip + ' 的接入' ]), 'info');
								return self.refresh();
							});
						}
					}, [ '恢复接入' ])
				])
			]);
		});
		return E('table', { 'class': 'table' }, [
			E('thead', {}, [ E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, [ 'IP' ]),
				E('th', { 'class': 'th' }, [ 'MAC' ]),
				E('th', { 'class': 'th' }, [ '剩余时间' ]),
				E('th', { 'class': 'th' }, [ '操作' ])
			]) ]),
			E('tbody', {}, rows)
		]);
	},

	renderBlacked: function(list) {
		var self = this;
		if (!list.length) return E('p', {}, [ '黑名单为空。' ]);
		var rows = list.map(function(b) {
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, [ b.ip ]),
				E('td', { 'class': 'td' }, [ b.mac || '未知' ]),
				E('td', { 'class': 'td' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-apply',
						click: function() {
							return callUnblack(b.ip, b.mac).then(function() {
								ui.addNotification(null, E('p', {}, [ '已移出黑名单 ' + b.ip ]), 'info');
								return self.refresh();
							});
						}
					}, [ '解除拉黑' ])
				])
			]);
		});
		return E('table', { 'class': 'table' }, [
			E('thead', {}, [ E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, [ 'IP' ]),
				E('th', { 'class': 'th' }, [ 'MAC' ]),
				E('th', { 'class': 'th' }, [ '操作' ])
			]) ]),
			E('tbody', {}, rows)
		]);
	}
});
