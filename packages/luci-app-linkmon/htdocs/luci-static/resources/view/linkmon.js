'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require uci';

/*
 * Link supervisor (custom linkmon) frontend.
 *
 * Two things differ from the upstream LuCI app and both are deliberate:
 *
 *  1. The WAN interface is discovered, not picked from a device list. A
 *     PPPoE/DHCP WAN is not a fixed device, and `ifup <logical name>` is what
 *     the recovery actually needs, so the picker lists logical interfaces with
 *     their proto/device/gateway as evidence of what was detected.
 *
 *  2. IPv4 and IPv6 probes are configured separately with their own host
 *     lists. Upstream has one shared host list, which forced an operator to
 *     mix families in a single list where a v4-only resolver silently made
 *     every v6 probe fail.
 */

return view.extend({
	load: function () {
		return Promise.all([
			uci.load('linkmon'),
			L.resolveDefault(fs.exec('/usr/bin/linkmon.sh', ['list-wan']), { stdout: '' })
		]);
	},

	render: function (data) {
		var wanRows = (data[1] && data[1].stdout ? data[1].stdout : '').trim().split('\n')
			.filter(function (l) { return l.trim() !== ''; })
			.map(function (l) {
				var p = l.split('\t');
				return {
					name: p[0], proto: p[1], device: p[2], gateway: p[3], up: p[4],
					addr4: p[5], addr6: p[6], gateway6: p[7]
				};
			});

		var m, s, o;

		m = new form.Map('linkmon', _('Link Supervisor'),
			_('Probes upstream reachability and recovers a broken WAN in stages. ' +
			  'Recovery escalates: <em>bring the interface up</em> &rarr; <em>reload the network</em> &rarr; ' +
			  '<em>reboot</em>. Each stage has its own grace period, so a short outage can never reach the reboot stage.'));

		s = m.section(form.NamedSection, 'main', 'linkmon', _('Supervisor'));
		s.anonymous = true;
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('Enable'),
			_('Master switch. When off, nothing is probed and nothing is restarted.'));
		o.default = '1';
		o.rmempty = false;

		/* ---- detection result ---- */
		var rows = wanRows.length
			? wanRows.map(function (r) {
				var v4 = (r.addr4 && r.addr4 !== '-') ? r.addr4 : _('none');
				var v6 = (r.addr6 && r.addr6 !== '-') ? r.addr6 : _('none');
				var line = '<li><b>%s</b> &mdash; proto %s, device %s, gateway %s, %s'
					.format(r.name, r.proto, r.device, r.gateway,
						r.up === 'true' ? _('up') : _('down'));
				line += '<br><span style="color:#666">IPv4: %s'.format(v4);
				if (r.gateway6 && r.gateway6 !== '-')
					line += ' &nbsp; IPv6: %s (gw %s)'.format(v6, r.gateway6);
				else
					line += ' &nbsp; IPv6: %s'.format(v6);
				line += '</span></li>';
				return line;
			}).join('')
			: '<li>' + _('No WAN interface detected right now.') + '</li>';

		o = s.option(form.DummyValue, '_detected', _('Detected WAN'),
			_('Read from <code>ubus</code> at page load, so it reflects the live state. ' +
			  'The first entry with a default route is the one that gets healed.'));
		o.rawhtml = true;
		o.cfgvalue = function () { return '<ul style="margin:0;padding-left:1.2em">' + rows + '</ul>'; };

		o = s.option(form.Value, 'wan_override', _('Override WAN interface'),
			_('Leave empty to auto-detect. Set this only when auto-detection picks the wrong ' +
			  'interface (for example with two uplinks). Use the <em>logical</em> name, ' +
			  'e.g. <code>wan</code>, not the device name <code>eth1</code>.'));
		o.placeholder = _('auto');
		o.optional = true;

		/* ---- timing ---- */
		o = s.option(form.Value, 'period', _('Outage grace period'),
			_('How long the link must stay unreachable before the first recovery step runs. ' +
			  'Accepts <code>60</code>, <code>5m</code>, <code>1h</code>. ' +
			  'The reload step waits twice this long, the reboot step four times.'));
		o.default = '60';
		o.datatype = 'and(uinteger,min(10))';
		o.rmempty = false;

		o = s.option(form.Value, 'pingperiod', _('Probe interval'),
			_('How often to probe. Must not exceed the grace period.'));
		o.default = '20';
		o.datatype = 'and(uinteger,min(5))';
		o.rmempty = false;

		/* ---- IPv4 ---- */
		o = s.option(form.Flag, 'ipv4_enable', _('Probe IPv4'),
			_('On by default.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.DynamicList, 'ipv4_hosts', _('IPv4 targets'),
			_('Any single target answering counts as "up". Mixing resolvers and hostnames ' +
			  'catches both routing and DNS failures. Ali and Tencent resolvers are pre-filled ' +
			  'because they answer ICMP reliably from mainland China.'));
		o.datatype = 'or(host,ip4addr)';
		o.depends('ipv4_enable', '1');
		o.rmempty = false;

		/* ---- IPv6 ---- */
		o = s.option(form.Flag, 'ipv6_enable', _('Probe IPv6'),
			_('Off by default. Turning this on when the WAN has no working IPv6 would make ' +
			  'every probe fail and the supervisor would keep healing a healthy link. ' +
			  'It is refused automatically when the kernel has no IPv6 support.'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.DynamicList, 'ipv6_hosts', _('IPv6 targets'),
			_('IPv6 is only consulted when IPv4 looks healthy, so a v6-only hiccup never ' +
			  'triggers an IPv4 recovery.'));
		o.datatype = 'or(host,ip6addr)';
		o.depends('ipv6_enable', '1');
		o.rmempty = false;

		/* ---- reboot ---- */
		o = s.option(form.Flag, 'reboot_enable', _('Allow reboot as the last resort'),
			_('<b>Off by default.</b> When enabled, a link that stays down for four grace ' +
			  'periods triggers a reboot. Only turn this on for a device you cannot reach ' +
			  'any other way &mdash; a wrong setting here causes reboot loops.'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Value, 'forcedelay', _('Forced reboot delay'),
			_('Seconds to wait after requesting a reboot before forcing it. ' +
			  'Only used when reboot escalation is enabled.'));
		o.default = '60';
		o.datatype = 'uinteger';
		o.depends('reboot_enable', '1');

		return m.render();
	}
});
