'use strict';
'require view';
'require form';
'require fs';
'require uci';

/*
 * Log black box frontend.
 *
 * The status block is rendered from `logbox.sh status`, so what the page shows
 * is the real on-disk state rather than what the config wishes it were. That
 * distinction matters: an operator who lowers max_size needs to see the effect
 * on the live file, not a number echoed back from UCI.
 */

function parseStatus(out) {
	var r = {};
	(out || '').trim().split('\n').forEach(function (line) {
		var i = line.indexOf('=');
		if (i > 0)
			r[line.substring(0, i)] = line.substring(i + 1);
	});
	return r;
}

function humanKb(kb) {
	kb = parseInt(kb || '0', 10);
	if (isNaN(kb))
		return '?';
	if (kb >= 1024)
		return '%.1f MB'.format(kb / 1024);
	return '%d KB'.format(kb);
}

return view.extend({
	load: function () {
		return Promise.all([
			uci.load('logbox'),
			L.resolveDefault(fs.exec('/usr/bin/logbox.sh', ['status']), { stdout: '' })
		]);
	},

	handleClear: function () {
		return ui.showModal(_('Delete stored logs?'),
			'<p>' + _('Every stored generation and every preserved pre-crash log will be deleted. ' +
			           'The live file is recreated empty and logging continues.') + '</p>', [
			ui.cancelButton,
			ui.dangerButton(_('Delete'), 'logbox-clear', 'button')
		]).then(function (ev) {
			if (ev !== 'logbox-clear')
				return;

			return fs.exec('/usr/bin/logbox.sh', ['clear']).then(function () {
				ui.addNotification(null, E('p', _('Stored logs deleted.')), 'info');
				window.setTimeout(function () { location.reload(); }, 800);
			});
		});
	},

	render: function (data) {
		var st = parseStatus(data[1] && data[1].stdout);
		var m, s, o;

		m = new form.Map('logbox', _('Log Black Box'),
			_('Writes the system log to disk so messages from before a reboot can still be read ' +
			  'afterwards, and flags the boot that follows an unclean shutdown.'));

		s = m.section(form.NamedSection, 'main', 'logbox', _('Storage'));
		s.anonymous = true;
		s.addremove = false;

		/* ---- what it is ---- */
		o = s.option(form.DummyValue, '_about', _('What is recorded'));
		o.rawhtml = true;
		o.cfgvalue = function () {
			return '<div style="max-width:60em;line-height:1.6">' +
				'<p>' + _('Everything that reaches the system log is captured: kernel messages, ' +
				           'service start/stop, interface up/down, DHCP and PPPoE events, firewall ' +
				           'drops, and warnings from LuCI applications. The same stream ' +
				           '<code>logread</code> shows in the terminal is what gets written.') + '</p>' +
				'<p>' + _('On the first boot after an unclean shutdown the previous file is copied ' +
				           'to a <code>crash-&lt;timestamp&gt;.log</code> before it can be overwritten, ' +
				           'so the messages leading up to the crash are still readable.') + '</p>' +
				'</div>';
		};

		o = s.option(form.DummyValue, '_where', _('Storage location'));
		o.rawhtml = true;
		o.cfgvalue = function () {
			return '<code>%s</code>'.format(st.dir || '/overlay/logbox');
		};

		o = s.option(form.DummyValue, '_usage', _('Current usage'));
		o.rawhtml = true;
		o.cfgvalue = function () {
			var total = humanKb(st.total_kb);
			var cap = humanKb(st.cap_kb);
			var pct = (parseInt(st.total_kb, 10) && parseInt(st.cap_kb, 10))
				? Math.min(100, Math.round(st.total_kb * 100 / ((parseInt(st.cap_kb, 10)) * (parseInt(st.keep || '1', 10) + 1))))
				: 0;

			return '<div style="max-width:40em">' +
				'<div style="background:#ddd;height:10px;border-radius:5px;overflow:hidden">' +
				'<div style="background:%s;height:10px;width:%d%%"></div></div>'.format(
					pct > 85 ? '#d9534f' : (pct > 60 ? '#f0ad4e' : '#5cb85c'), pct) +
				'<p style="margin:.4em 0 0">' +
				_('%s in use of a %s budget (%s live, %s generations, %s crash files).')
					.format(total, humanKb(parseInt(st.cap_kb, 10) * (parseInt(st.keep, 10) + 1)),
						humanKb(st.live_kb), st.generations || '0', st.crash_files || '0') +
				'</p>' +
				'<p style="margin:.2em 0 0">' + _('Last boot: %s')
					.format(st.boot_state === 'clean' ? _('shut down cleanly') :
						(st.boot_state === 'dirty' ? _('running (not yet shut down)') : _('unknown'))) +
				'</p>' +
				'</div>';
		};

		/* ---- controls ---- */
		o = s.option(form.Flag, 'enabled', _('Enable'),
			_('Turns the black box on or off. When off, nothing is written to disk and ' +
			  'nothing survives a reboot.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'max_size', _('Maximum size of one log file'),
			_('In kilobytes. When the live file reaches this size it is rotated and a new one ' +
			  'is started. Lower it if storage is tight; raise it if you need more history ' +
			  'per generation. Minimum 64 KB.'));
		o.default = '2048';
		o.datatype = 'and(uinteger,min(64),max(65536))';
		o.rmempty = false;

		o = s.option(form.Value, 'keep', _('Rotated generations to keep'),
			_('How many rotated files to keep alongside the live one. Total disk usage is ' +
			  'roughly <em>maximum size &times; (generations + 1)</em>, so the default is ' +
			  'about 8 MB.'));
		o.default = '3';
		o.datatype = 'and(uinteger,min(1),max(20))';
		o.rmempty = false;

		o = s.option(form.Value, 'crash_keep', _('Pre-crash logs to keep'),
			_('How many preserved pre-crash files to keep. These are only created when a boot ' +
			  'did not shut down cleanly, so the count grows slowly.'));
		o.default = '5';
		o.datatype = 'and(uinteger,min(1),max(20))';
		o.rmempty = false;

		o = s.option(form.Value, 'dir', _('Storage directory'),
			_('Must be on persistent storage. <code>/tmp</code> is a RAM disk and defeats the ' +
			  'purpose, so do not point this there.'));
		o.default = '/overlay/logbox';
		o.datatype = 'directory';
		o.rmempty = false;

		o = s.option(form.Button, '_clear', ' ',
			_('Delete every stored log and every preserved pre-crash file. ' +
			  'The live file is recreated immediately, so logging continues.'));
		o.inputstyle = 'negative';
		o.inputtitle = _('Delete stored logs');
		o.onclick = L.bind(this.handleClear, this);

		o = s.option(form.Button, '_rotate', ' ',
			_('Rotate now instead of waiting for the size limit. Useful before a planned ' +
			  'reboot: the current content is pushed into a numbered generation.'));
		o.inputstyle = 'action';
		o.inputtitle = _('Rotate now');
		o.onclick = function () {
			return fs.exec('/usr/bin/logbox.sh', ['rotate']).then(function () {
				ui.addNotification(null, E('p', _('Log rotated.')), 'info');
				window.setTimeout(function () { location.reload(); }, 800);
			});
		};

		return m.render();
	}
});
