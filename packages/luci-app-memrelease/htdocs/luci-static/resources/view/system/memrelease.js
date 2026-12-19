'use strict';
'require view';
'require dom';
'require poll';
'require rpc';
'require ui';

var callStatus = rpc.declare({ object: 'luci.memrelease', method: 'status', expect: {} });
var callConfig = rpc.declare({ object: 'luci.memrelease', method: 'config', expect: {} });
var callRelease = rpc.declare({ object: 'luci.memrelease', method: 'release', expect: {} });
var callSetConfig = rpc.declare({
	object: 'luci.memrelease', method: 'set_config',
	params: [ 'enabled', 'interval' ], expect: {}
});

var INTERVALS = [ 1, 2, 4, 6, 8, 12, 24 ];

function fmtKb(kb) {
	kb = parseInt(kb, 10) || 0;
	if (kb >= 1048576) return '%.2f GB'.format(kb / 1048576);
	if (kb >= 1024) return '%.1f MB'.format(kb / 1024);
	return '%d KB'.format(kb);
}

function row(label, valEl) {
	return E('tr', { 'class': 'tr' }, [
		E('td', { 'class': 'td', style: 'width:40%' }, label),
		E('td', { 'class': 'td' }, [ valEl || '—' ])
	]);
}

return view.extend({
	load: function() {
		return Promise.all([ callStatus(), callConfig() ]);
	},

	setVals: function(st) {
		st = st || {};
		dom.content(this.vals, [
			row(_('Total memory'), fmtKb(st.total)),
			row(_('Available'), fmtKb(st.avail)),
			row(_('Free'), fmtKb(st.free)),
			row(_('Buffers'), fmtKb(st.buffers)),
			row(_('Cached'), fmtKb(st.cached)),
			row(_('Swap used'), fmtKb((st.swaptotal || 0) - (st.swapfree || 0)))
		]);
	},

	render: function(data) {
		var st = data[0] || {};
		var cfg = data[1] || { enabled: 0, interval: 4 };
		var view = this;

		this.vals = E('tbody');
		this.setVals(st);

		var enabled = E('input', {
			type: 'checkbox', name: 'enabled',
			checked: (parseInt(cfg.enabled, 10) === 1) ? '' : null
		});
		var interval = E('select', { 'class': 'cbi-input-select', name: 'interval' },
			INTERVALS.map(function(h) {
				return E('option', {
					value: h,
					selected: (parseInt(cfg.interval, 10) === h) ? '' : null
				}, [ h + ' ' + _('hours') ]);
			}));

		var releaseBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			'click': function() {
				releaseBtn.disabled = true;
				return callRelease().then(function(r) {
					view.setVals(r);
					ui.addNotification(null, E('p', {},
						_('Caches released. Available memory: ') + fmtKb(r.avail)), 'info');
				}).catch(function(e) {
					ui.addNotification(null, E('p', {}, _('Release failed: ') + e), 'danger');
				}).finally(function() { releaseBtn.disabled = false; });
			}
		}, [ _('Release memory now') ]);

		var saveCfg = function() {
			return callSetConfig(enabled.checked ? 1 : 0, parseInt(interval.value, 10)).then(function(r) {
				ui.addNotification(null, E('p', {},
					(r.enabled == 1)
						? _('Scheduled release enabled, every ') + r.interval + _(' hours')
						: _('Scheduled release disabled')), 'info');
			});
		};

		poll.add(function() {
			return callStatus().then(function(s) { view.setVals(s); });
		}, 5);

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Memory Release')),
			E('div', { 'class': 'cbi-map-descr' },
				_('Drop page cache, dentries and inodes to reclaim memory. Safe: it only clears caches, running services are not touched.')),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Memory')),
				E('table', { 'class': 'table' }, [ this.vals ]),
				E('div', { style: 'margin-top:8px' }, [ releaseBtn ])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Scheduled release')),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Enable')),
					E('div', { 'class': 'cbi-value-field' }, [ enabled ])
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Interval')),
					E('div', { 'class': 'cbi-value-field' }, [ interval ])
				]),
				E('div', {}, [ E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					'click': saveCfg
				}, [ _('Save') ]) ])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
