'use strict';
'require view';
'require rpc';
'require ui';
'require dom';
'require network';
'require fs';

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

var callDelHost = rpc.declare({
	object: 'luci.speedlimit',
	method: 'del_host',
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

var callGetConfig = rpc.declare({
	object: 'luci.speedlimit',
	method: 'get_config'
});

var callSetConfig = rpc.declare({
	object: 'luci.speedlimit',
	method: 'set_config',
	params: [ 'downline', 'upline', 'interval', 'enabled' ]
});

var callScheduleList = rpc.declare({
	object: 'luci.speedlimit',
	method: 'schedule_list'
});

var callScheduleSave = rpc.declare({
	object: 'luci.speedlimit',
	method: 'schedule_save',
	params: [ 'id', 'enabled', 'days', 'start_hour', 'end_hour', 'day_from', 'day_to', 'line_down', 'line_up' ]
});

var callScheduleDelete = rpc.declare({
	object: 'luci.speedlimit',
	method: 'schedule_delete',
	params: [ 'id' ]
});

/* Same data sources the Status -> Overview "Online Hosts" module uses, so the
   two pages agree on hostnames, addresses, rates and connection counts
   instead of each inventing its own. */
var callDHCPLeases = rpc.declare({
	object: 'luci-rpc',
	method: 'getDHCPLeases',
	expect: { '': {} }
});

var callClientRates = rpc.declare({
	object: 'luci.client-rates',
	method: 'get',
	params: [ 'addresses' ],
	expect: { '': {} }
});

var callHSchedList = rpc.declare({
	object: 'luci.speedlimit',
	method: 'hsched_list',
	params: [ 'ip', 'mac' ]
});

var callHSchedSave = rpc.declare({
	object: 'luci.speedlimit',
	method: 'hsched_save',
	params: [ 'id', 'ip', 'mac', 'enabled', 'days', 'start_hour', 'end_hour', 'down', 'up' ]
});

var callHSchedDelete = rpc.declare({
	object: 'luci.speedlimit',
	method: 'hsched_delete',
	params: [ 'id' ]
});

var POLL_MS = 2000;
var UNITS = [ 'kbit', 'mbit', 'gbit' ];
var UNIT_LABEL = { kbit: 'Kbps', mbit: 'Mbps', gbit: 'Gbps' };
var PRIO_LABEL = { '0': '高', '1': '中', '2': '低' };
var DAYS = [ [ 'mon', '一' ], [ 'tue', '二' ], [ 'wed', '三' ], [ 'thu', '四' ], [ 'fri', '五' ], [ 'sat', '六' ], [ 'sun', '日' ] ];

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
	return E('select', { style: 'font-size:12px;width:74px' }, UNITS.map(function(u) {
		return E('option', { value: u, selected: (u === unit) ? '' : null }, [ UNIT_LABEL[u] ]);
	}));
}

function badge(text, color) {
	return E('span', {
		style: 'display:inline-block;padding:1px 6px;border-radius:3px;font-size:11px;color:#fff;background:' + color
	}, [ text ]);
}

function daysText(days) {
	if (!days || days === 'all') return '每天';
	var m = {};
	DAYS.forEach(function(d) { m[d[0]] = d[1]; });
	return String(days).split(',').map(function(d) { return '周' + (m[d] || d); }).join(' ');
}

function hourRange(sh, eh) {
	sh = (sh === '' || sh == null) ? '0' : sh;
	eh = (eh === '' || eh == null) ? '24' : eh;
	return sh + ':00 - ' + eh + ':00' + ((+eh <= +sh) ? '（跨夜）' : '');
}

function dayChecks(selected) {
	var sel = (!selected || selected === 'all') ? DAYS.map(function(d) { return d[0]; }) : String(selected).split(',');
	return DAYS.map(function(d) {
		return E('label', { style: 'margin-right:10px;white-space:nowrap' }, [
			E('input', {
				type: 'checkbox', 'class': 'rule-day', value: d[0],
				checked: (sel.indexOf(d[0]) >= 0) ? '' : null
			}), ' 周' + d[1]
		]);
	});
}

function hourSelect(value, max) {
	var opts = [];
	for (var i = 0; i <= max; i++)
		opts.push(E('option', { value: String(i), selected: (String(value) === String(i)) ? '' : null }, [ String(i) ]));
	return E('select', { style: 'width:70px' }, opts);
}

return view.extend({
	load: function() {
		return Promise.all([
			callStatus(), callGetConfig(), callScheduleList(),
			L.resolveDefault(callDHCPLeases(), {}),
			L.resolveDefault(network.getHostHints(), {}),
			L.resolveDefault(fs.read('/tmp/luci-client-history.json').then(JSON.parse), {})
		]).then(function(r) {
			return { status: r[0], cfg: r[1], schedules: r[2], leases: r[3], hints: r[4], history: r[5] };
		});
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	render: function(data) {
		this.data = (data && data.status && data.status.live) ? data.status : { live: { hosts: [] }, lists: { kicked: [], blacked: [] } };
		this.cfg = (data && data.cfg) || {};
		this.leases = (data && data.leases) || {};
		this.hints = (data && data.hints) || {};
		this.history = (data && data.history) || {};
		this.rates = {};
		this.schedules = (data && data.schedules && data.schedules.rules) || [];
		this.tab = 'hosts';
		this.cfgOpen = false;

		this.tabsEl = E('div', { style: 'margin:10px 0' });
		this.cfgEl = E('div');
		this.bodyEl = E('div');

		var self = this;
		if (this.timer) clearInterval(this.timer);
		this.timer = setInterval(function() { self.refresh(); }, POLL_MS);

		window.requestAnimationFrame(function() {
			self.renderTabs();
			self.renderCfg();
			self.renderBody();
			/* first rate sample arrives one tick later; fetch it now so the
			   table is not empty for the first two seconds */
			self.refresh();
		});

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ '带宽限速' ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				'基于 tc/HTB 实现，与 Turbo ACC 的 flow offload、BBR 同时开启仍然生效。',
				'限速值留空或 0 表示不限速；优先级「高」的主机在链路跑满时优先获得带宽。'
			]),
			this.cfgEl,
			this.tabsEl,
			this.bodyEl
		]);
	},

	/* ---------------------------------------------------------------- 线路与时间规则 */
	renderCfg: function() {
		var self = this, cfg = this.cfg || {};
		var dl = splitLimit(cfg.downline), ul = splitLimit(cfg.upline);
		var dlVal = E('input', { type: 'text', style: 'width:70px', value: dl.val || '', placeholder: '1000' });
		var dlUnit = unitSelect(dl.unit);
		var ulVal = E('input', { type: 'text', style: 'width:70px', value: ul.val || '', placeholder: '1000' });
		var ulUnit = unitSelect(ul.unit);
		var iv = E('input', { type: 'text', style: 'width:60px', value: String(cfg.interval || 3) });

		var head = E('div', {
			style: 'cursor:pointer;user-select:none;font-weight:600;padding:6px 0',
			click: function() {
				self.cfgOpen = !self.cfgOpen;
				self.renderCfg();
			}
		}, [ (this.cfgOpen ? '▾ ' : '▸ ') + '线路与时间规则（实际带宽 / 定时降低线路速率）' ]);

		var body = this.cfgOpen ? E('div', { style: 'padding:4px 0 10px' }, [
			E('div', { style: 'display:flex;flex-wrap:wrap;gap:18px;align-items:center' }, [
				E('span', {}, [ '下行 ', dlVal, ' ', dlUnit ]),
				E('span', {}, [ '上行 ', ulVal, ' ', ulUnit ]),
				E('span', {}, [ '采样周期 ', iv, ' 秒' ]),
				E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					click: function() {
						return callSetConfig(dlVal.value, ulVal.value, iv.value, '1').then(function() {
							ui.addTimeLimitedNotification(null, E('p', {}, [ '线路带宽已保存，限速已重建' ]), 3000, 'info');
							return callGetConfig().then(function(c) { self.cfg = c; self.renderCfg(); });
						}).catch(function(e) {
							ui.addTimeLimitedNotification(null, E('p', {}, [ '保存失败: ' + e ]), 5000, 'danger');
						});
					}
				}, [ '保存线路' ]),
				E('span', { style: 'color:#888;font-size:12px' }, [
					'限速按填写值的 120% 下发，避免 HTB 自身成为瓶颈'
				])
			]),
			E('div', { style: 'margin-top:10px' }, [ this.renderLineRules() ])
		]) : '';

		dom.content(this.cfgEl, [
			E('div', { 'class': 'cbi-section', style: 'margin-bottom:6px' }, [ head, body ])
		]);
	},

	renderLineRules: function() {
		var self = this;
		var rules = this.schedules || [];
		var rows = rules.map(function(r) {
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, [ daysText(r.days) ]),
				E('td', { 'class': 'td' }, [ hourRange(r.start_hour, r.end_hour) ]),
				E('td', { 'class': 'td' }, [ (r.line_down || 0) + ' / ' + (r.line_up || 0) + ' Mbps' ]),
				E('td', { 'class': 'td' }, [ r.enabled === '1' ? badge('启用', '#2e7d32') : badge('停用', '#9e9e9e') ]),
				E('td', { 'class': 'td', style: 'white-space:normal' }, [
					E('button', { 'class': 'btn cbi-button', click: function() { return self.askLineRule(r); } }, [ '编辑' ]),
					' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						click: function() {
							return callScheduleDelete(r.id).then(function() {
								return callScheduleList().then(function(x) {
									self.schedules = x.rules || []; self.renderCfg();
								});
							});
						}
					}, [ '删除' ])
				])
			]);
		});

		return E('div', {}, [
			E('div', { style: 'margin-bottom:6px;color:#666;font-size:12px' }, [
				'规则命中时整条线路降到该值；未命中时用上面的带宽。'
			]),
			E('table', { 'class': 'table', style: 'font-size:12px' }, [
				E('thead', {}, [ E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, [ '星期' ]),
					E('th', { 'class': 'th' }, [ '时段' ]),
					E('th', { 'class': 'th' }, [ '下行 / 上行' ]),
					E('th', { 'class': 'th' }, [ '状态' ]),
					E('th', { 'class': 'th' }, [ '操作' ])
				]) ]),
				E('tbody', {}, rows)
			]),
			E('button', {
				'class': 'btn cbi-button cbi-button-add',
				style: 'margin-top:8px',
				click: function() { return self.askLineRule(null); }
			}, [ '添加线路规则' ])
		]);
	},

	askLineRule: function(rule) {
		var self = this;
		rule = rule || {};
		var checks = dayChecks(rule.days);
		var sh = hourSelect(rule.start_hour === undefined ? 0 : rule.start_hour, 23);
		var eh = hourSelect(rule.end_hour === undefined ? 24 : rule.end_hour, 24);
		var dn = E('input', { type: 'text', style: 'width:80px', value: rule.line_down || '' });
		var up = E('input', { type: 'text', style: 'width:80px', value: rule.line_up || '' });

		ui.showModal(rule.id ? '编辑线路规则' : '添加线路规则', [
			E('div', { style: 'margin:8px 0' }, checks),
			E('div', { style: 'margin:8px 0' }, [ '从 ', sh, ' 点 到 ', eh, ' 点（结束小于开始表示跨夜）' ]),
			E('div', { style: 'margin:8px 0' }, [ '下行 ', dn, ' Mbps　上行 ', up, ' Mbps' ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					click: function() {
						var sel = [];
						document.querySelectorAll('.rule-day').forEach(function(c) { if (c.checked) sel.push(c.value); });
						var days = (sel.length === 7) ? 'all' : sel.join(',');
						ui.hideModal();
						/* Keep the monthly range a rule may already carry; the panel
						   only edits weekday/hour, so resetting it would silently
						   widen an existing rule to every day of the month. */
						return callScheduleSave(rule.id || '', '1', days, sh.value, eh.value,
							rule.day_from || '1', rule.day_to || '31', dn.value, up.value)
							.then(function() {
								return callScheduleList().then(function(x) {
									self.schedules = x.rules || []; self.renderCfg();
								});
							});
					}
				}, [ '保存' ])
			])
		]);
	},

	/* ---------------------------------------------------------------- 页签 */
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
		return Promise.all([
			callStatus(),
			L.resolveDefault(callClientRates(this.collectAddresses()), {})
		]).then(function(r) {
			var res = r[0];
			if (res && res.live) {
				self.data = res;
				self.rates = r[1] || {};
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

	/* Merge DHCP leases, host hints and our own limit config into one row per
	   client, exactly like view/status/include/40_dhcp.js does for the overview:
	   leases give the hostname, hints fill in addresses the lease does not list,
	   and client-rates gives the live rate and connection count. Our backend only
	   contributes the limits, priority and cumulative usage. */
	collectAddresses: function() {
		var set = {}, live = (this.data && this.data.live) || { hosts: [] };
		(live.hosts || []).forEach(function(h) {
			if (h.ip) set[h.ip] = 1;
			if (h.ip6) String(h.ip6).split(',').forEach(function(a) { if (a) set[a] = 1; });
		});
		((this.leases || {}).dhcp_leases || []).forEach(function(l) { if (l.ipaddr) set[l.ipaddr] = 1; });
		((this.leases || {}).dhcp6_leases || []).forEach(function(l) {
			(l.ip6addrs || (l.ip6addr ? [ l.ip6addr ] : [])).forEach(function(a) {
				a = String(a).replace(/\/\d+$/, '');
				if (a) set[a] = 1;
			});
		});
		return Object.keys(set).slice(0, 1024);
	},

	buildClients: function() {
		var byKey = {}, order = [], self = this;
		var hints = (this.hints && (this.hints.hosts || this.hints)) || {};
		var cidr = ((this.data && this.data.live) || {}).lan_cidr || '';

		/* Only addresses that belong to the LAN may appear in this table.
		   host hints cover every interface, so without this the WAN neighbour
		   and the upstream IPv6 address show up as if they were clients. */
		function inLan(ip) {
			if (!cidr) return true;
			var p = cidr.split('/');
			var base = p[0].split('.').map(Number);
			var bits = parseInt(p[1] || '24', 10);
			var a = String(ip).split('.').map(Number);
			if (a.length !== 4 || a.some(isNaN)) return false;
			var toInt = function(x) {
				return ((((x[0] << 24) >>> 0) + (x[1] << 16) + (x[2] << 8) + x[3]) >>> 0);
			};
			var mask = bits <= 0 ? 0 : ((0xFFFFFFFF << (32 - bits)) >>> 0);
			return ((toInt(a) & mask) >>> 0) === ((toInt(base) & mask) >>> 0);
		}

		/* Link-local and loopback IPv6 are not client addresses. */
		function good6(ip) {
			var x = String(ip).toLowerCase();
			return x.indexOf('fe80') !== 0 && x !== '::1' && x.indexOf('::') !== 0;
		}

		/* Devices that were seen recently but have no live lease (static IPv4,
		   or the lease simply expired) keep their hostname in the client history
		   the overview page also merges. Without this a host shows as its IP
		   while the overview still calls it by name. */
		var hist = this.history || {};
		var histLeases = (Array.isArray(hist.dhcp_leases) ? hist.dhcp_leases : [])
			.concat(Array.isArray(hist.dhcp6_leases) ? hist.dhcp6_leases : []);
		var revDns = hist.reverse_dns || {};

		function histName(mac, ip) {
			if (!mac) return '';
			var u = String(mac).toUpperCase();
			for (var i = 0; i < histLeases.length; i++) {
				var l = histLeases[i];
				if (l && l.hostname && String(l.macaddr || '').toUpperCase() === u)
					return l.hostname;
			}
			var rd = revDns[u + '@' + (ip || '')] || revDns[mac + '@' + (ip || '')];
			return (rd && rd.hostname) ? rd.hostname : '';
		}

		function hintFor(mac) {
			if (!mac || mac === '?') return null;
			var u = String(mac).toUpperCase();
			if (hints[u]) return hints[u];
			var k = Object.keys(hints).filter(function(x) { return x.toUpperCase() === u; })[0];
			return k ? hints[k] : null;
		}

		function key(mac, ip) {
			if (mac && mac !== '?' && mac !== '00:00:00:00:00:00') return String(mac).toUpperCase();
			return 'ip:' + (ip || '');
		}
		function ensure(k, mac) {
			if (!byKey[k]) {
				byKey[k] = { mac: mac || '', ips: [], ip6s: [], name: '', host: null, kicked: false };
				order.push(k);
			}
			return byKey[k];
		}
		function addV4(c, ip) {
			if (!ip || !inLan(ip)) return;
			if (c.ips.indexOf(ip) < 0) c.ips.push(ip);
		}
		function addV6(c, ip) {
			ip = String(ip || '').replace(/\/\d+$/, '');
			if (!ip || !good6(ip)) return;
			if (c.ip6s.indexOf(ip) < 0) c.ip6s.push(ip);
		}

		/* Rows come from DHCP leases and from our own host list (which is
		   ARP/lease based and already LAN-scoped). Hints never create a row;
		   they only fill in the name and extra addresses for a known MAC. */
		((this.leases || {}).dhcp_leases || []).forEach(function(l) {
			if (!inLan(l.ipaddr)) return;
			var c = ensure(key(l.macaddr, l.ipaddr), l.macaddr);
			if (l.hostname && !c.name) c.name = l.hostname;
			addV4(c, l.ipaddr);
		});

		((this.leases || {}).dhcp6_leases || []).forEach(function(l) {
			var h = hintFor(l.macaddr);
			/* A DHCPv6 lease without a MAC and without an LAN-side address is
			   not necessarily a LAN client; only accept it when its address is
			   link-local-free and either the MAC is known or the hint exists. */
			var as = (l.ip6addrs || (l.ip6addr ? [ l.ip6addr ] : [])).filter(good6);
			if (!as.length) return;
			if (!l.macaddr && !h) return;
			var c = ensure(key(l.macaddr, null), l.macaddr);
			if (l.hostname && !c.name) c.name = l.hostname;
			as.forEach(function(ip) { addV6(c, ip); });
		});

		((this.data && this.data.live && this.data.live.hosts) || []).forEach(function(h) {
			var c = byKey[key(h.mac, h.ip)] || byKey['ip:' + h.ip];
			if (!c) c = ensure(key(h.mac, h.ip), h.mac);
			c.host = h;
			c.kicked = (h.kicked === true);
			if (h.name && (!c.name || c.name === h.ip)) c.name = h.name;
			addV4(c, h.ip);
			if (h.ip6) String(h.ip6).split(',').forEach(function(a) { addV6(c, a); });
		});

		/* Enrich with history (name) and hints (name + addresses), still
		   without adding rows. Precedence matches the overview: live lease,
		   then history, then hints, then the address itself. */
		order.forEach(function(k) {
			var c = byKey[k];
			var placeholder = !c.name || c.name === (c.ips[0] || '') || c.name === c.mac;
			if (placeholder) {
				var hn = histName(c.mac, c.ips[0] || '');
				if (hn) c.name = hn;
			}
			var h = hintFor(c.mac);
			if (!h) return;
			placeholder = !c.name || c.name === (c.ips[0] || '') || c.name === c.mac;
			if (placeholder && h.name) c.name = h.name;
			(h.ipaddrs || []).forEach(function(ip) { addV4(c, ip); });
			(h.ip6addrs || []).forEach(function(ip) { addV6(c, ip); });
		});

		/* live rates / connections from luci.client-rates */
		var rates = this.rates || {}, conns = rates.connections || {};
		order.forEach(function(k) {
			var c = byKey[k], up = 0, down = 0, ready = false;
			c.ips.concat(c.ip6s).forEach(function(ip) {
				var r = rates.rates && rates.rates[ip];
				if (r && r.ready) { ready = true; up += (+r.upload || 0); down += (+r.download || 0); }
			});
			c.rateUp = ready ? up : null;
			c.rateDown = ready ? down : null;
			c.online = !c.kicked && ((c.host && c.host.online === true) || ready);
			c.conn = (c.mac && conns[c.mac.toUpperCase()] != null)
				? +conns[c.mac.toUpperCase()]
				: (c.host ? (+c.host.conn || 0) : 0);
		});

		var list = order.map(function(k) { return byKey[k]; });

		list.sort(function(a, b) {
			var ra = (a.rateUp || 0) + (a.rateDown || 0);
			var rb = (b.rateUp || 0) + (b.rateDown || 0);
			if (ra !== rb) return rb - ra;
			return String(a.name || '').localeCompare(String(b.name || ''));
		});
		return list;
	},

	renderHosts: function(live) {
		var self = this;
		var clients = this.buildClients();
		var totalDown = 0, totalUp = 0, onlineCount = 0;
		clients.forEach(function(c) {
			var h = c.host;
			totalDown += (c.rateDown != null ? c.rateDown : (+h && +h.rate_down) || 0);
			totalUp += (c.rateUp != null ? c.rateUp : (+h && +h.rate_up) || 0);
			if (c.online) onlineCount++;
		});

		var th = { 'class': 'th', style: 'white-space:normal;word-break:keep-all' };
		var head = E('tr', { 'class': 'tr table-titles' }, [
			E('th', th, [ '状态' ]),
			E('th', th, [ '主机 / IP / MAC' ]),
			E('th', th, [ '上下行' ]),
			E('th', th, [ '总速率 / 连接数' ]),
			E('th', th, [ '累计上下行' ]),
			E('th', th, [ '下行限速' ]),
			E('th', th, [ '上行限速' ]),
			E('th', th, [ '定时限速' ]),
			E('th', th, [ '优先级' ]),
			E('th', th, [ '操作' ])
		]);

		var rows = clients.map(function(c) {
			var h = c.host || { ip: c.ips[0] || '', mac: c.mac, name: c.name, down: 0, up: 0, prio: 1, bytes_down: 0, bytes_up: 0, online: c.rateDown != null, sched: 0 };
			var dl = splitLimit(h.down), ul = splitLimit(h.up);
			var dlVal = E('input', { type: 'text', style: 'width:52px', value: dl.val, placeholder: '不限' });
			var dlUnit = unitSelect(dl.unit);
			var ulVal = E('input', { type: 'text', style: 'width:52px', value: ul.val, placeholder: '不限' });
			var ulUnit = unitSelect(ul.unit);
			var prio = E('select', { style: 'min-width:58px' }, [ '0', '1', '2' ].map(function(p) {
				return E('option', { value: p, selected: (String(h.prio) === p) ? '' : null }, [ PRIO_LABEL[p] ]);
			}));

			var online = c.online;
			var name = c.name || h.name || h.ip || '?';
			var ipv4 = c.ips.length ? c.ips.join(', ') : '-';
			var ipv6 = c.ip6s.length ? c.ip6s.join(', ') : '-';
			var mac = c.mac || h.mac || '-';

			var upRate = (c.rateUp != null) ? c.rateUp : (+h.rate_up || 0);
			var downRate = (c.rateDown != null) ? c.rateDown : (+h.rate_down || 0);

			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, [ c.kicked ? badge('已踢出', '#e65100') : (online ? badge('在线', '#2e7d32') : badge('离线', '#9e9e9e')) ]),
				E('td', { 'class': 'td', style: 'max-width:260px;word-break:break-all' }, [
					E('div', { style: 'font-weight:600' }, [ name ]),
					E('div', { style: 'color:#666;font-size:11px' }, [ ipv4 ]),
					E('div', { style: 'color:#666;font-size:11px;overflow-wrap:anywhere' }, [ ipv6 ]),
					E('div', { style: 'color:#888;font-size:11px' }, [ mac ]),
					h.ip ? E('button', {
						'class': 'btn cbi-button cbi-button-action',
						style: 'padding:0 6px;font-size:11px;line-height:16px;margin-top:2px',
						title: '修改主机名',
						click: function() { return self.askRename(h); }
					}, [ '改名' ]) : ''
				]),
				E('td', { 'class': 'td', style: 'white-space:normal' }, [
					E('div', {}, [ '↑ ' + fmtBps(upRate) ]),
					E('div', {}, [ '↓ ' + fmtBps(downRate) ])
				]),
				E('td', { 'class': 'td', style: 'white-space:normal' }, [
					E('div', {}, [ fmtBps(upRate + downRate) ]),
					E('div', { style: 'color:#666' }, [ (c.conn || 0) + ' 条' ])
				]),
				E('td', { 'class': 'td', style: 'white-space:normal' }, [
					E('div', {}, [ '↓ ' + fmtBytes(h.bytes_down) ]),
					E('div', {}, [ '↑ ' + fmtBytes(h.bytes_up) ])
				]),
				E('td', { 'class': 'td', style: 'white-space:normal' }, [
					E('span', { style: 'display:inline-flex;flex-wrap:wrap;gap:4px;align-items:center' }, [ dlVal, dlUnit ])
				]),
				E('td', { 'class': 'td', style: 'white-space:normal' }, [
					E('span', { style: 'display:inline-flex;flex-wrap:wrap;gap:4px;align-items:center' }, [ ulVal, ulUnit ])
				]),
				E('td', { 'class': 'td', style: 'white-space:normal' }, [
					E('button', {
						'class': 'btn cbi-button' + (h.sched ? ' cbi-button-apply' : ''),
						title: '设置该主机的定时限速',
						click: function() { return self.askHostSchedule(h); }
					}, [ h.sched ? '定时中' : '定时限速' ])
				]),
				E('td', { 'class': 'td' }, [ prio ]),
				E('td', { 'class': 'td', style: 'white-space:normal' }, [
					E('div', { style: 'display:flex;flex-wrap:wrap;gap:4px' }, [
						E('button', {
							'class': 'btn cbi-button cbi-button-apply',
							disabled: h.ip ? null : '',
							click: function() {
								return callSetLimit(h.ip, h.mac, name,
									dlVal.value, dlUnit.value, ulVal.value, ulUnit.value, prio.value)
									.then(function() {
										ui.addTimeLimitedNotification(null, E('p', {}, [ '已保存 ' + h.ip + ' 的限速' ]), 3000, 'info');
										return self.refresh();
									}).catch(function(e) {
										ui.addTimeLimitedNotification(null, E('p', {}, [ '保存失败: ' + e ]), 5000, 'danger');
									});
							}
						}, [ '保存' ]),
						E('button', {
							'class': 'btn cbi-button cbi-button-reset',
							disabled: h.ip ? null : '',
							click: function() { return self.askKick(h); }
						}, [ '踢下线' ]),
						E('button', {
							'class': 'btn cbi-button cbi-button-negative',
							disabled: h.ip ? null : '',
							click: function() { return self.confirmBlack(h); }
						}, [ '拉黑' ]),
						E('button', {
							'class': 'btn cbi-button',
							disabled: (h.ip || h.mac) ? null : '',
							title: '删除该终端记录并释放 IP',
							click: function() { return self.confirmDelete(h); }
						}, [ '删除' ])
					])
				])
			]);
		});

		return E('div', {}, [
			E('div', { style: 'margin-bottom:8px;color:#666' }, [
				'当前合计：下行 ' + fmtBps(totalDown) + '　上行 ' + fmtBps(totalUp) +
				'　在线 ' + onlineCount + ' 台' +
				'　线路 ' + (+live.total_down || 0) + ' Mbps ↓ / ' + (+live.total_up || 0) + ' Mbps ↑' +
				(live.up_perip === false ? '　（上行按 IP 限速未启用）' : '') +
				(live.mwan3 ? '　注意：检测到 mwan3，其 mark 策略可能覆盖上行分类标记，建议关闭多线多拨后再用单机上行限速' : '')
			]),
			E('div', {},
				[ E('table', { 'class': 'table', style: 'width:100%;font-size:12px' },
					[ E('thead', {}, [ head ]), E('tbody', {}, rows) ]) ])
		]);
	},

	/* ---------------------------------------------------------------- 每主机定时规则 */
	askHostSchedule: function(h) {
		var self = this;
		return callHSchedList(h.ip, h.mac).then(function(res) {
			var rules = (res && res.rules) || [];
			var body = [];

			if (rules.length) {
				body.push(E('table', { 'class': 'table', style: 'font-size:12px;margin-bottom:8px' }, [
					E('thead', {}, [ E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, [ '星期' ]),
						E('th', { 'class': 'th' }, [ '时段' ]),
						E('th', { 'class': 'th' }, [ '下行 / 上行' ]),
						E('th', { 'class': 'th' }, [ '状态' ]),
						E('th', { 'class': 'th' }, [ '操作' ])
					]) ]),
					E('tbody', {}, rules.map(function(r) {
						return E('tr', { 'class': 'tr' }, [
							E('td', { 'class': 'td' }, [ daysText(r.days) ]),
							E('td', { 'class': 'td' }, [ hourRange(r.start_hour, r.end_hour) ]),
							E('td', { 'class': 'td' }, [ (r.down || 0) + ' / ' + (r.up || 0) + ' Mbps' ]),
							E('td', { 'class': 'td' }, [ r.enabled === '1' ? badge('启用', '#2e7d32') : badge('停用', '#9e9e9e') ]),
							E('td', { 'class': 'td', style: 'white-space:normal' }, [
								E('button', {
									'class': 'btn cbi-button',
									click: function() {
										ui.hideModal();
										return self.hostRuleForm(h, r);
									}
								}, [ '编辑' ]),
								' ',
								E('button', {
									'class': 'btn cbi-button cbi-button-negative',
									click: function() {
										return callHSchedDelete(r.id).then(function() {
											ui.hideModal();
											return self.askHostSchedule(h);
										});
									}
								}, [ '删除' ])
							])
						]);
					}))
				]));
			}
			else {
				body.push(E('p', { style: 'color:#888' }, [ '该主机还没有定时规则。' ]));
			}

			body.push(E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, [ '关闭' ]), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-add',
					click: function() { ui.hideModal(); return self.hostRuleForm(h, null); }
				}, [ '添加规则' ])
			]));

			ui.showModal('定时限速 - ' + (h.name || h.ip), body);
		});
	},

	hostRuleForm: function(h, rule) {
		var self = this;
		rule = rule || {};
		var checks = dayChecks(rule.days);
		var sh = hourSelect(rule.start_hour === undefined ? 0 : rule.start_hour, 23);
		var eh = hourSelect(rule.end_hour === undefined ? 24 : rule.end_hour, 24);
		var dn = E('input', { type: 'text', style: 'width:80px', value: rule.down || '' });
		var up = E('input', { type: 'text', style: 'width:80px', value: rule.up || '' });
		var en = E('input', { type: 'checkbox', checked: (rule.enabled === '0') ? null : '' });

		ui.showModal((rule.id ? '编辑' : '添加') + '定时规则 - ' + (h.name || h.ip), [
			E('div', { style: 'margin:8px 0' }, checks),
			E('div', { style: 'margin:8px 0' }, [ '从 ', sh, ' 点 到 ', eh, ' 点（结束小于开始表示跨夜）' ]),
			E('div', { style: 'margin:8px 0' }, [ '下行 ', dn, ' Mbps　上行 ', up, ' Mbps' ]),
			E('div', { style: 'margin:8px 0' }, [ E('label', {}, [ en, ' 启用' ]) ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					click: function() {
						var sel = [];
						document.querySelectorAll('.rule-day').forEach(function(c) { if (c.checked) sel.push(c.value); });
						var days = (sel.length === 7) ? 'all' : sel.join(',');
						var id = rule.id || '';
						ui.hideModal();
						return callHSchedSave(id, h.ip, h.mac, en.checked ? '1' : '0', days,
							sh.value, eh.value, dn.value, up.value)
							.then(function() {
								ui.addTimeLimitedNotification(null, E('p', {}, [ '定时规则已保存' ]), 3000, 'info');
								return self.refresh();
							});
					}
				}, [ '保存' ])
			])
		]);
	},

	/* ---------------------------------------------------------------- 其它操作 */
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
							ui.addTimeLimitedNotification(null, E('p', {}, [ '已更新 ' + h.ip + ' 的名称' ]), 3000, 'info');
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
						return callKick(h.ip, h.mac, String(m)).then(function() { return self.refresh(); });
					}
				}, [ '确定' ])
			])
		]);
	},

	confirmBlack: function(h) {
		var self = this;
		ui.showModal('拉黑 ' + h.ip, [
			E('p', {}, [ '该设备将被禁止联网，直到在「黑名单」里解除。' ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-negative',
					click: function() {
						ui.hideModal();
						return callBlack(h.ip, h.mac).then(function() { return self.refresh(); });
					}
				}, [ '拉黑' ])
			])
		]);
	},

	confirmDelete: function(h) {
		var self = this;
		ui.showModal('删除终端 ' + (h.ip || h.mac || ''), [
			E('p', {}, [ '删除该终端的限速配置、主机记录与 DHCP 租约，释放 IP ' + (h.ip || '') + '。' ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, [ '取消' ]), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-negative',
					click: function() {
						ui.hideModal();
						return callDelHost(h.ip, h.mac).then(function() { return self.refresh(); });
					}
				}, [ '删除' ])
			])
		]);
	},

	renderKicked: function(list) {
		var self = this;
		if (!list.length) return E('p', {}, [ '没有被踢出的设备。' ]);
		return E('table', { 'class': 'table' }, [
			E('thead', {}, [ E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, [ 'IP' ]), E('th', { 'class': 'th' }, [ 'MAC' ]),
				E('th', { 'class': 'th' }, [ '到期' ]), E('th', { 'class': 'th' }, [ '操作' ])
			]) ]),
			E('tbody', {}, list.map(function(e) {
				return E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, [ e.ip ]),
					E('td', { 'class': 'td' }, [ e.mac ]),
					E('td', { 'class': 'td' }, [ e.until || '' ]),
					E('td', { 'class': 'td' }, [ E('button', {
						'class': 'btn cbi-button', click: function() { return callUnkick(e.ip, e.mac).then(function() { return self.refresh(); }); }
					}, [ '解除' ]) ])
				]);
			}))
		]);
	},

	renderBlacked: function(list) {
		var self = this;
		if (!list.length) return E('p', {}, [ '黑名单为空。' ]);
		return E('table', { 'class': 'table' }, [
			E('thead', {}, [ E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, [ 'IP' ]), E('th', { 'class': 'th' }, [ 'MAC' ]),
				E('th', { 'class': 'th' }, [ '操作' ])
			]) ]),
			E('tbody', {}, list.map(function(e) {
				return E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, [ e.ip ]),
					E('td', { 'class': 'td' }, [ e.mac ]),
					E('td', { 'class': 'td' }, [ E('button', {
						'class': 'btn cbi-button', click: function() { return callUnblack(e.ip, e.mac).then(function() { return self.refresh(); }); }
					}, [ '解除' ]) ])
				]);
			}))
		]);
	}
});
