#!/usr/bin/env node
// 浏览器内验证四个页面：登录 → 逐页渲染 → 真实弹窗/表单提交 → 删除。
//
// 无需 puppeteer：直接用 Chrome DevTools Protocol，只因为 Chrome 在机器上
// 已经有了，装 node 依赖反而引入供应链。
//
//   BASE=http://172.16.99.178 USER=root PASS=password node browser-ui-test.js
//
// 退出码 0 = 全过。断言分两类：
//   * 渲染：每个页面标题在 20s 内出现，且页面无 JS 异常
//   * 交互：策略页「新建策略」→ 填 1.1.1.1 → 选出口 → 保存 → 表格出现该行
//           → 删除 → 该行消失（走的是整条 rpc + uci + 刷新链路）
//
// 路由是否真的下发由设备侧的 verify-multilink.sh policy 阶段负责，这里只管
// 界面这一层，两层分开才定位得快。

'use strict';

const { spawn } = require('child_process');
const fs = require('fs');
const http = require('http');

const BASE = (process.env.BASE || 'http://172.16.99.178').replace(/\/+$/, '');
const USER = process.env.USER || 'root';
const PASS = process.env.PASS || 'password';
const PORT = Number(process.env.CDP_PORT || 9222);

let PASSED = 0, FAILED = 0;
const ok = (m) => { PASSED++; console.log('  PASS  ' + m); };
const bad = (m) => { FAILED++; console.log('  FAIL  ' + m); };
const sleep = (ms) => new Promise(r => setTimeout(r, ms));

function getJson(path) {
	return new Promise((resolve, reject) => {
		http.get({ host: '127.0.0.1', port: PORT, path }, (res) => {
			let d = '';
			res.on('data', c => d += c);
			res.on('end', () => { try { resolve(JSON.parse(d)); } catch (e) { reject(e); } });
		}).on('error', reject);
	});
}

// --- 极简 CDP 客户端 ------------------------------------------------------
function connect(url) {
	const ws = new WebSocket(url);
	let id = 0;
	const pending = new Map();
	const events = [];
	ws.addEventListener('message', (ev) => {
		const m = JSON.parse(ev.data);
		if (m.id && pending.has(m.id)) {
			const p = pending.get(m.id);
			pending.delete(m.id);
			if (m.error) p.reject(new Error(JSON.stringify(m.error)));
			else p.resolve(m.result);
			return;
		}
		events.push(m);
	});
	const ready = new Promise((res, rej) => {
		ws.addEventListener('open', res);
		ws.addEventListener('error', rej);
	});
	return {
		ready,
		events,
		send(method, params) {
			return new Promise((resolve, reject) => {
				const i = ++id;
				pending.set(i, { resolve, reject });
				ws.send(JSON.stringify({ id: i, method, params: params || {} }));
			});
		},
		close() { ws.close(); }
	};
}

async function evalIn(page, expr, awaitPromise = true) {
	const r = await page.send('Runtime.evaluate', {
		expression: expr,
		awaitPromise,
		returnByValue: true,
		userGesture: true
	});
	if (r.exceptionDetails) {
		throw new Error(r.exceptionDetails.exception && r.exceptionDetails.exception.description
			|| r.exceptionDetails.text);
	}
	return r.result ? r.result.value : undefined;
}

// 轮询页面里的条件，返回 true/false
async function waitFor(page, expr, ms = 20000) {
	const end = Date.now() + ms;
	while (Date.now() < end) {
		let v = false;
		try { v = await evalIn(page, expr); } catch (e) { v = false; }
		if (v) return true;
		await sleep(400);
	}
	return false;
}

const fmt = (s) => s.length > 200 ? s.slice(0, 200) + '…' : s;

async function main() {
	const profile = '/tmp/chrome-browser-ui-' + process.pid;
	fs.rmSync(profile, { recursive: true, force: true });

	const chrome = spawn('/usr/bin/google-chrome', [
		'--headless=new', '--no-sandbox', '--disable-gpu',
		'--disable-dev-shm-usage', '--no-first-run', '--no-default-browser-check',
		'--remote-debugging-port=' + PORT,
		'--user-data-dir=' + profile,
		'about:blank'
	], { stdio: ['ignore', 'ignore', 'pipe'] });

	let page, ws;
	let cleanup = () => { try { ws && ws.close(); } catch (e) {} try { chrome.kill('SIGKILL'); } catch (e) {} };

	try {
		// 等 devtools 端口起来
		let list = null;
		for (let i = 0; i < 60; i++) {
			try { list = await getJson('/json/list'); if (list && list.length) break; } catch (e) {}
			await sleep(300);
		}
		if (!list || !list.length) throw new Error('Chrome devtools 端口没起来');

		const target = list.find(t => t.type === 'page') || list[0];
		ws = connect(target.webSocketDebuggerUrl);
		await ws.ready;

		page = ws;
		await page.send('Page.enable');
		await page.send('Runtime.enable');
		await page.send('Log.enable');

		const jsErrors = [];
		page.events.length = 0;

		async function collectErrors() {
			const out = [];
			for (const e of page.events) {
				if (e.method === 'Runtime.exceptionThrown') {
					const d = e.params.exceptionDetails;
					out.push((d.exception && d.exception.description) || d.text);
				}
				if (e.method === 'Log.entryAdded' && e.params.entry.level === 'error') {
					out.push(e.params.entry.text);
				}
			}
			return out;
		}

		// --- 1. 登录 -----------------------------------------------------
		await page.send('Page.navigate', { url: BASE + '/' });
		// 导航刚发出时 readyState 可能还是上一张页面的 complete，必须轮询到
		// 登录表单真的出现，否则会在 about:blank 上做判断。
		const hasLogin = await waitFor(page,
			'document.readyState === "complete" && (!!document.querySelector("input[type=password]") || /Log\\s*in|登录|Authorization/i.test((document.body&&document.body.innerText||"")))', 20000);
		hasLogin ? ok('登录页可访问（Username/Password 表单）') : bad('登录页没有出现登录表单');

		const login = await evalIn(page, `(async () => {
			const body = new URLSearchParams();
			body.set('luci_username', ${JSON.stringify(USER)});
			body.set('luci_password', ${JSON.stringify(PASS)});
			const r = await fetch('/cgi-bin/luci', {
				method: 'POST',
				headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
				body: body.toString(),
				credentials: 'same-origin',
				redirect: 'follow'
			});
			return r.status;
		})()`);
		// sysauth 是 HttpOnly，document.cookie 里看不到；改成看登录后的页面：
		// 认证成功才会渲染出 LuCI 的顶部菜单，否则只有登录表单。
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/network/multilink/wan' });
		const authed = await waitFor(page,
			'(document.body&&document.body.innerText||"").indexOf("Authorization Required") < 0 && (document.body&&document.body.innerText||"").indexOf("多链路") >= 0', 20000);
		authed ? ok('登录成功（状态 ' + login + '，管理页可见）')
			: bad('登录后仍是登录页（status=' + login + '）');

		// --- 2. 逐页渲染 --------------------------------------------------
		const pages = [
			['wan', '多链路 — WAN 与链路检测'],
			['policy', '多链路 — 策略路由'],
			['balance', '多链路 — 链路聚合'],
			['dial', '多链路 — 多线多拨']
		];

		for (const [slug, title] of pages) {
			const before = jsErrors.length;
			page.events.length = 0;
			await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/network/multilink/' + slug });
			const shown = await waitFor(page, `(document.body&&document.body.innerText||"").indexOf(${JSON.stringify(title)}) >= 0`, 25000);
			if (shown) ok(slug + '：标题「' + title + '」已渲染');
			else {
				const txt = fmt(await evalIn(page, '(document.body&&document.body.innerText||"").replace(/\\s+/g," ").slice(0,180)'));
				bad(slug + '：25s 内没渲染出标题，页面开头是：' + txt);
			}
			const errs = await collectErrors();
			if (errs.length) bad(slug + '：页面报错 ' + fmt(errs[0]));
			else ok(slug + '：无 JS 异常');
			jsErrors.push(...errs);
		}

		// --- 3. WAN 页有数据行 --------------------------------------------
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/network/multilink/wan' });
		await waitFor(page, '(document.body&&document.body.innerText||"").indexOf("WAN 与链路检测") >= 0', 25000);
		const hasRow = await waitFor(page, '!!document.querySelector("tr[data-name]")', 20000);
		hasRow ? ok('WAN 页列出至少一条链路（tr[data-name]）')
			: bad('WAN 页没有数据行');

		const wanModal = await evalIn(page, `(() => {
			const b = Array.from(document.querySelectorAll('button')).find(x => x.textContent.trim() === '添加 WAN');
			if (!b) return 'no-button';
			b.click();
			return 'clicked';
		})()`);
		// 候选接口为空时（机器上所有 WAN 都加过了）这个入口只弹提示、不开弹窗，
		// 那也是正确行为。
		let wanOpen = wanModal === 'clicked'
			&& await waitFor(page, 'document.body.classList.contains("modal-overlay-active") && !!document.querySelector(".modal input")', 5000);
		if (!wanOpen && wanModal === 'clicked') {
			const noCand = await evalIn(page, '(document.body&&document.body.innerText||"").indexOf("没有可添加的接口") >= 0');
			if (noCand) { wanOpen = true; ok('「添加 WAN」无候选接口时给出提示（符合预期）'); }
		}
		if (wanOpen && await evalIn(page, 'document.body.classList.contains("modal-overlay-active")'))
			ok('「添加 WAN」弹窗打开并列出候选接口');
		else if (!wanOpen)
			bad('「添加 WAN」弹窗没打开（' + wanModal + '）');
		if (wanOpen) {
			await evalIn(page, `(() => { const b = Array.from(document.querySelectorAll('.modal button')).find(x => x.textContent.trim() === '取消'); if (b) b.click(); })()`);
			const closed = await waitFor(page, '!document.body.classList.contains("modal-overlay-active")', 5000);
			closed ? ok('「添加 WAN」取消后关闭') : bad('「添加 WAN」点取消后没关');
		}

		// --- 3b. 检测条件弹窗：可拖动、多目标、DNS 也有测试按钮 ----------
		const probeOpen = await evalIn(page, `(() => {
			const b = Array.from(document.querySelectorAll('button')).find(x => x.textContent.trim() === '检测条件');
			if (!b) return 'no-button';
			b.click();
			return 'clicked';
		})()`);
		const probeShown = probeOpen === 'clicked'
			&& await waitFor(page, '!!document.querySelector(".modal input[type=checkbox]")', 5000);
		probeShown ? ok('「检测条件」弹窗打开') : bad('「检测条件」弹窗没打开（' + probeOpen + '）');

		if (probeShown) {
			const ctl = await evalIn(page, `(() => {
				const m = document.querySelector('.modal');
				const tests = Array.from(m.querySelectorAll('button')).filter(x => x.textContent.trim() === '测试').length;
				const adds = Array.from(m.querySelectorAll('button')).filter(x => /添加目标/.test(x.textContent)).length;
				const ins = m.querySelectorAll('input.cbi-input-text').length;
				return { tests: tests, adds: adds, ins: ins };
			})()`);
			ctl.tests >= 4 ? ok('Ping/DNS 每行都有测试按钮（' + ctl.tests + ' 个）')
				: bad('测试按钮只有 ' + ctl.tests + ' 个，DNS 行可能缺测试');
			ctl.adds >= 4 ? ok('每类目标都能「添加目标」（' + ctl.adds + ' 个入口）')
				: bad('「添加目标」入口只有 ' + ctl.adds + ' 个');
			ctl.ins >= 4 ? ok('目标输入框可多行（' + ctl.ins + ' 个）')
				: bad('目标输入框只有 ' + ctl.ins + ' 个');

			const dragged = await evalIn(page, `(() => {
				const m = document.querySelector('.modal');
				const h = m.querySelector('h4');
				if (!h) return 'no-h4:' + m.style.left;
				const before = m.style.left;
				const r = m.getBoundingClientRect();
				h.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, clientX: r.left + 20, clientY: r.top + 10 }));
				document.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, clientX: r.left + 140, clientY: r.top + 90 }));
				document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }));
				return before + '|' + m.style.left + '|' + m.style.top;
			})()`);
			const parts = String(dragged).split('|');
			(parts.length === 3 && parts[0] !== parts[1] && parts[1] !== '')
				? ok('弹窗可拖动（left ' + parts[0] + ' → ' + parts[1] + '）')
				: bad('弹窗拖不动（' + dragged + '）');

			await evalIn(page, `(() => { const b = Array.from(document.querySelectorAll('.modal button')).find(x => x.textContent.trim() === '取消'); if (b) b.click(); })()`);
			await waitFor(page, '!document.body.classList.contains("modal-overlay-active")', 5000);
		}

		// --- 4. 策略页：新建 → 保存 → 出现 → 删除 -------------------------
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/network/multilink/policy' });
		await waitFor(page, '(document.body&&document.body.innerText||"").indexOf("多链路 — 策略路由") >= 0', 25000);

		// confirm() 在无头环境里会返回 false，直接替换掉，否则删除按钮走不下去
		await evalIn(page, 'window.confirm = function(){ return true; }; window.alert = function(){};');

		const opened = await evalIn(page, `(() => {
			const b = Array.from(document.querySelectorAll('button')).find(x => x.textContent.trim() === '新建策略');
			if (!b) return 'no-button';
			b.click();
			return 'clicked';
		})()`);
		const modal = opened === 'clicked'
			&& await waitFor(page, '!!document.querySelector(".modal textarea")', 5000);
		modal ? ok('「新建策略」弹窗打开') : bad('「新建策略」弹窗没打开（' + opened + '）');

		if (modal) {
			const filled = await evalIn(page, `(() => {
				const m = document.querySelector('.modal');
				// 第一栏是「源地址/网段」，第二栏才是「目的地址/网段」。
				// 这里走目的侧，顺带验证两侧分栏后的表单仍然可用。
				const ta = m.querySelectorAll('textarea')[1] || m.querySelector('textarea');
				if (!ta) return 'no-field';
				ta.value = '198.51.100.7';
				ta.dispatchEvent(new Event('input', { bubbles: true }));
				// 出口那个 select 的选项文案是 "<label> — <device>"，按这个特征找，
				// 不能取第一个（那是协议族 v4/v6）。
				const eg = Array.from(m.querySelectorAll('select'))
					.find(s => Array.from(s.options).some(o => / — /.test(o.textContent)));
				if (!eg) return 'no-egress';
				eg.value = eg.options[0].value;
				eg.dispatchEvent(new Event('change', { bubbles: true }));
				return 'ok:' + eg.value;
			})()`);
			String(filled).startsWith('ok:')
				? ok('填入匹配值并选中出口 ' + String(filled).slice(3))
				: bad('弹窗里填不进去（' + filled + '）');

			const saved = await evalIn(page, `(() => {
				const m = document.querySelector('.modal');
				if (!m) return 'no-modal';
				const b = Array.from(m.querySelectorAll('button')).find(x => x.textContent.trim() === '保存');
				if (!b) return 'no-save';
				b.click();
				return 'clicked';
			})()`);
			saved === 'clicked' ? ok('点击「保存」') : bad('找不到弹窗里的保存按钮（' + saved + '）');

			const rowAppeared = await waitFor(page,
				'!document.body.classList.contains("modal-overlay-active") && (document.body&&document.body.innerText||"").indexOf("198.51.100.7") >= 0', 25000);
			rowAppeared ? ok('保存后表格出现 198.51.100.7（rpc + uci + 刷新整条链路通）')
				: bad('保存后表格里没有 198.51.100.7');

			if (rowAppeared) {
				// 保存后表格是整表重建的，等一轮渲染落定再点删除，
				// 否则可能点到马上被替换掉的那个节点。
				await sleep(1500);
				const del = await evalIn(page, `(() => {
					const row = Array.from(document.querySelectorAll('tr')).find(r => r.innerText.indexOf('198.51.100.7') >= 0);
					if (!row) return 'no-row';
					const b = Array.from(row.querySelectorAll('button')).find(x => x.textContent.trim() === '删除');
					if (!b) return 'no-button';
					b.click();
					return 'clicked';
				})()`);
				const gone = del === 'clicked'
					&& await waitFor(page, '(document.body&&document.body.innerText||"").indexOf("198.51.100.7") < 0', 25000);
				gone ? ok('删除后该行从表格消失') : bad('删除后该行还在（' + del + '）');
			}
		}

		// --- 5. 聚合页：成员增删改 ----------------------------------------
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/network/multilink/balance' });
		await waitFor(page, '(document.body&&document.body.innerText||"").indexOf("多链路 — 链路聚合") >= 0', 25000);
		await evalIn(page, 'window.confirm = function(){ return true; }; window.alert = function(){};');

		// 标题同步渲染，成员表要等 wanmgr.wans 回来；等状态列出现，别数控件。
		const ready = await waitFor(page, '!!document.getElementById("bl-body")', 20000);
		ready ? ok('聚合页渲染出成员表格') : bad('聚合页没有成员表格');

		const addBtn = await evalIn(page,
			'!!Array.from(document.querySelectorAll("button")).find(x => x.textContent.trim() === "添加成员")');
		addBtn ? ok('聚合页有「添加成员」按钮') : bad('聚合页没有「添加成员」按钮');

		if (ready && addBtn) {
			// 先记录当前成员数，添加后应 +1（或提示没有可加的 WAN）
			// 空表里有一行「还没有成员」提示，加进第一个成员时行数不变，
			// 所以用「带按钮的成员行」计数。
			const beforeN = await evalIn(page, 'document.querySelectorAll("#bl-body tr button").length');
			await evalIn(page, `(() => {
				const b = Array.from(document.querySelectorAll('button')).find(x => x.textContent.trim() === '添加成员');
				b.click();
			})()`);
			const addOpen = await waitFor(page, '!!document.querySelector(".modal select")', 5000);
			if (addOpen) {
				ok('「添加成员」弹窗打开（可选 WAN + 权重）');
				await evalIn(page, `(() => {
					const b = Array.from(document.querySelectorAll('.modal button')).find(x => x.textContent.trim() === '添加');
					if (b) b.click();
				})()`);
				const added = await waitFor(page,
					'document.querySelectorAll("#bl-body tr button").length > ' + beforeN, 20000);
				added ? ok('添加后成员表出现新行并已下发')
					: bad('添加后成员表没有变化');

				if (added) {
					// 编辑权重
					const edited = await evalIn(page, `(() => {
						const row = Array.from(document.querySelectorAll('#bl-body tr')).find(r => r.querySelector('button'));
						if (!row) return 'no-row';
						const b = Array.from(row.querySelectorAll('button')).find(x => x.textContent.trim() === '编辑');
						if (!b) return 'no-edit';
						b.click();
						return 'clicked';
					})()`);
					const editOpen = edited === 'clicked'
						&& await waitFor(page, '!!document.querySelector(".modal select")', 5000);
					editOpen ? ok('成员「编辑」弹窗打开')
						: bad('成员「编辑」弹窗没打开（' + edited + '）');
					if (editOpen) {
						await evalIn(page, `(() => {
							const sel = document.querySelector('.modal select');
							sel.value = sel.options[sel.options.length - 1].value;
							sel.dispatchEvent(new Event('change', { bubbles: true }));
							const b = Array.from(document.querySelectorAll('.modal button')).find(x => x.textContent.trim() === '保存');
							if (b) b.click();
						})()`);
						const weightApplied = await waitFor(page,
							'!document.body.classList.contains("modal-overlay-active")', 10000);
						weightApplied ? ok('保存权重后弹窗关闭且已提交')
							: bad('保存权重后弹窗没关');
					}

					// 删除刚才加的那一行，恢复到测试前状态
					const removed = await evalIn(page, `(() => {
						const row = Array.from(document.querySelectorAll('#bl-body tr')).find(r => r.querySelector('button'));
						if (!row) return 'no-row';
						const b = Array.from(row.querySelectorAll('button')).find(x => x.textContent.trim() === '删除');
						if (!b) return 'no-del';
						b.click();
						return 'clicked';
					})()`);
					// 删空了以后 bl-body 里还会剩一行「还没有成员」提示，
					// 所以不能数 <tr>，要数带按钮的成员行。
					const gone = removed === 'clicked' && await waitFor(page,
						'document.querySelectorAll("#bl-body tr button").length === 0', 20000);
					gone ? ok('删除成员后该行消失') : bad('删除成员后该行还在（' + removed + '）');
				}
			} else {
				const noWan = await evalIn(page,
					'(document.body&&document.body.innerText||"").indexOf("没有可添加的 WAN") >= 0');
				if (noWan) ok('没有可加的 WAN 时给出提示（符合预期）');
				else bad('「添加成员」弹窗没打开且无提示');
			}
		}

		// --- 6. 多拨页：线路表单 ------------------------------------------
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/network/multilink/dial' });
		await waitFor(page, '(document.body&&document.body.innerText||"").indexOf("多链路 — 多线多拨") >= 0', 25000);
		const hasDial = await evalIn(page,
			'!!Array.from(document.querySelectorAll("button")).find(x => x.textContent.trim() === "新建线路")');
		hasDial ? ok('多拨页有「新建线路」入口') : bad('多拨页没有「新建线路」入口');

		// 真正打开弹窗：这是 showModal 签名不兼容时唯一能发现的地方
		const dialModal = await evalIn(page, `(() => {
			const b = Array.from(document.querySelectorAll('button')).find(x => x.textContent.trim() === '新建线路');
			if (!b) return 'no-button';
			b.click();
			return 'clicked';
		})()`);
		const dialOpen = dialModal === 'clicked'
			&& await waitFor(page, '!!document.querySelector(".modal input")', 5000);
		dialOpen ? ok('「新建线路」弹窗打开并带输入框') : bad('「新建线路」弹窗没打开（' + dialModal + '）');
		if (dialOpen) {
			// 会话数的含义必须写在界面上，不然只能靠猜
			const explained = await evalIn(page,
				'/同时拨号/.test((document.querySelector(".modal")||{}).innerText || "")');
			explained ? ok('弹窗里写清了「会话数 = 同时拨号的 PPPoE 会话数量」')
				: bad('弹窗没有解释会话数的含义');

			await evalIn(page, `(() => { const b = Array.from(document.querySelectorAll('.modal button')).find(x => x.textContent.trim() === '取消'); if (b) b.click(); })()`);
			const closed = await waitFor(page, '!document.body.classList.contains("modal-overlay-active")', 5000);
			closed ? ok('取消能关掉弹窗') : bad('点取消后弹窗没关');
		}

		// 会话表：有会话时必须能手动重连/断开
		const sessCols = await evalIn(page, `(() => {
			const tables = Array.from(document.querySelectorAll('table'));
			const t = tables[tables.length - 1];
			if (!t) return 'no-table';
			const ths = Array.from(t.querySelectorAll('th')).map(x => x.textContent.trim());
			const rows = t.querySelectorAll('tbody tr').length;
			const btns = Array.from(t.querySelectorAll('button')).map(x => x.textContent.trim());
			return JSON.stringify({ ths: ths, rows: rows, btns: btns });
		})()`);
		let sess = {};
		try { sess = JSON.parse(sessCols); } catch (e) {}
		(sess.ths || []).indexOf('操作') >= 0
			? ok('会话表有「操作」列')
			: bad('会话表没有「操作」列（' + sessCols + '）');
		if ((sess.btns || []).length > 0) {
			((sess.btns || []).indexOf('重连') >= 0 && (sess.btns || []).indexOf('断开') >= 0)
				? ok('每个会话都有「重连 / 断开」按钮')
				: bad('会话行缺少重连/断开按钮（' + sessCols + '）');
		} else {
			// 没有会话时表格里只有一行「暂无会话」
			ok('当前没有多拨会话，跳过重连按钮断言');
		}
		// --- 7. 系统 → 备份/刷写固件：恢复出厂设置按钮 -------------------
		// ext4 组合镜像没有 /overlay，也没有 /rom，上游的 has_rootfs_data 判据
		// 两个都不满足，所以按钮原来从不渲染。这里断言它真的出现。
		page.events.length = 0;
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/system/flash' });
		const flashShown = await waitFor(page,
			'/备份|Flash|刷写/.test((document.body&&document.body.innerText||""))', 25000);
		flashShown ? ok('备份/刷写固件页可打开') : bad('备份/刷写固件页没渲染');

		const resetBtn = await evalIn(page, `(() => {
			const bs = Array.from(document.querySelectorAll('button'));
			const b = bs.find(x => /恢复出厂设置|Perform reset|执行重置/.test(x.textContent));
			if (!b) return JSON.stringify({ found: false, all: bs.map(x => x.textContent.trim()).slice(0, 12) });
			const sec = b.closest('.cbi-section');
			return JSON.stringify({
				found: true,
				label: b.textContent.trim(),
				style: b.className,
				section: (sec && sec.textContent || '').replace(/\\s+/g, ' ').slice(0, 90)
			});
		})()`);
		let rj = {};
		try { rj = JSON.parse(resetBtn); } catch (e) {}
		rj.found ? ok('「恢复出厂设置」按钮已渲染（' + rj.label + '）')
			: bad('「恢复出厂设置」按钮没有渲染，页面按钮：' + (rj.all || []).join(' / '));
		if (rj.found) {
			rj.section && /备份|Restore|恢复/.test(rj.section)
				? ok('按钮位于「恢复」分区内')
				: bad('按钮不在恢复分区（' + rj.section + '）');
		}

		const flashErrs = (await collectErrors());
		flashErrs.length ? bad('备份页报错 ' + fmt(flashErrs[0])) : ok('备份页无 JS 异常');

		// --- 8. 系统 → 在线更新 -------------------------------------------
		// 这个页面整整丢了两个月：包的可执行位没了、menu.d 和 acl.d 从来没进仓库。
		page.events.length = 0;
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/system/online-update' });
		const ouShown = await waitFor(page,
			'/在线更新|Online Update/.test((document.body&&document.body.innerText||""))', 25000);
		ouShown ? ok('在线更新页可打开') : bad('在线更新页没渲染');

		if (ouShown) {
			/* load() 里会真的查一次仓库（走代理时十几秒），版本行是查完才渲染的，
			   侧栏的「在线更新」却立刻就在，所以必须等到标签出现再断言。 */
			const hasTag = await waitFor(page,
				'/v\\d+-\\d{8}/.test(document.body.innerText||"")', 45000);
			const ouText = await evalIn(page,
				'(document.body&&document.body.innerText||"").replace(/\\s+/g," ")');
			hasTag ? ok('页面显示当前版本标签')
				: bad('页面没有版本标签，开头：' + fmt(ouText.slice(0, 160)));
			/检查|Check/.test(ouText) || /更新|Update/.test(ouText)
				? ok('页面有检查/更新入口')
				: bad('页面没有检查/更新入口');
		}
		const menuEntry = await evalIn(page, `(() => {
			const t = (document.body&&document.body.innerText||'');
			return /在线更新|Online Update/.test(t);
		})()`);
		menuEntry ? ok('侧栏/页面出现「在线更新」入口') : bad('找不到「在线更新」入口');

		const ouErrs = (await collectErrors());
		ouErrs.length ? bad('在线更新页报错 ' + fmt(ouErrs[0])) : ok('在线更新页无 JS 异常');

		// --- 9. 系统 → 内存释放 -------------------------------------------
		page.events.length = 0;
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/system/memrelease' });
		const mrShown = await waitFor(page,
			'/内存释放|Memory Release/.test((document.body&&document.body.innerText||""))', 25000);
		mrShown ? ok('内存释放页可打开') : bad('内存释放页没渲染');
		if (mrShown) {
			const mrTxt = await evalIn(page,
				'(document.body&&document.body.innerText||"").replace(/\\s+/g," ")');
			/总内存|Total memory/.test(mrTxt) ? ok('内存释放页显示内存数据')
				: bad('内存数据没显示: ' + fmt(mrTxt.slice(0, 160)));
			const hasSel = await evalIn(page,
				'!!document.querySelector("select[name=interval], select#interval") || Array.from(document.querySelectorAll("select")).length > 0');
			hasSel ? ok('有释放间隔选择') : bad('没有释放间隔选择');
			const clicked = await evalIn(page, `(() => {
				const b = Array.from(document.querySelectorAll('button')).find(x => /立即释放|Release memory now/.test(x.textContent));
				if (!b) return JSON.stringify({ found: false });
				b.click();
				return JSON.stringify({ found: true });
			})()`);
			let cj = {};
			try { cj = JSON.parse(clicked); } catch (e) {}
			if (cj.found) {
				const rel = await waitFor(page,
					'/已释放缓存|Caches released/.test((document.body&&document.body.innerText||""))', 15000);
				rel ? ok('「立即释放内存」点击后出现结果提示') : bad('点击立即释放没有结果提示');
			} else {
				bad('找不到「立即释放内存」按钮');
			}
		}
		const mrErrs = await collectErrors();
		mrErrs.length ? bad('内存释放页报错 ' + fmt(mrErrs[0])) : ok('内存释放页无 JS 异常');

		// --- 10. 网络 → 带宽限速（删除按钮 + 自适应宽度） -------------------
		page.events.length = 0;
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/network/speedlimit' });
		const slShown = await waitFor(page,
			'/带宽限速|在线主机/.test((document.body&&document.body.innerText||""))', 25000);
		slShown ? ok('带宽限速页可打开') : bad('带宽限速页没渲染');
		if (slShown) {
			// 等表格渲染出来（live.json 拉回来才有行）
			await waitFor(page, 'document.querySelectorAll("table.table").length > 0', 20000);
			const slInfo = await evalIn(page, `(() => {
				const btns = Array.from(document.querySelectorAll('button'));
				const del = btns.filter(b => /^\\s*删除\\s*$/.test(b.textContent.trim()));
				const tbl = document.querySelector('table.table');
				const r = tbl ? tbl.getBoundingClientRect() : null;
				return JSON.stringify({
					delCount: del.length,
					tableW: r ? Math.round(r.width) : 0,
					winW: window.innerWidth,
					overRight: r ? (r.right > window.innerWidth + 2) : false,
					docScroll: document.documentElement.scrollWidth
				});
			})()`);
			let si = {};
			try { si = JSON.parse(slInfo); } catch (e) {}
			si.delCount > 0 ? ok('操作栏有「删除」按钮（' + si.delCount + ' 行）')
				: bad('操作栏没有「删除」按钮');
			(si.winW > 0 && si.tableW > 0 && si.tableW <= si.winW + 2 && !si.overRight)
				? ok('表格宽度自适应窗口（表 ' + si.tableW + 'px / 窗 ' + si.winW + 'px）')
				: bad('表格超出窗口：表 ' + si.tableW + ' / 窗 ' + si.winW + ' / 横滚 ' + si.docScroll);
		}
		const slErrs = await collectErrors();
		slErrs.length ? bad('带宽限速页报错 ' + fmt(slErrs[0])) : ok('带宽限速页无 JS 异常');

	} finally {
		cleanup();
	}

	console.log('');
	console.log('== 浏览器界面: PASS=' + PASSED + ' FAIL=' + FAILED + ' ==');
	process.exit(FAILED === 0 ? 0 : 1);
}

main().catch((e) => {
	console.error('  FAIL  脚本异常: ' + (e && e.stack || e));
	console.log('');
	console.log('== 浏览器界面: PASS=' + PASSED + ' FAIL=' + (FAILED + 1) + ' ==');
	process.exit(1);
});
