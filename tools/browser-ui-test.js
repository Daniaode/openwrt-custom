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
				const ta = m.querySelector('textarea');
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

		// --- 5. 聚合页：成员表格 ------------------------------------------
		await page.send('Page.navigate', { url: BASE + '/cgi-bin/luci/admin/network/multilink/balance' });
		await waitFor(page, '(document.body&&document.body.innerText||"").indexOf("多链路 — 链路聚合") >= 0', 25000);
		// 标题是同步渲染的，成员表格要等 wanmgr.wans 回来才有，所以必须等。
		// 之前的写法一导航就数勾选框，rpc 稍慢就误报「没有成员」。
		const hasMembers = await waitFor(page,
			'Array.from(document.querySelectorAll("input[type=checkbox]")).length > 0', 20000);
		if (hasMembers) {
			ok('聚合页渲染出成员勾选框');
		} else {
			const why = await evalIn(page,
				'((document.body&&document.body.innerText||"").replace(/\\s+/g," ")).slice(0,160)');
			bad('聚合页没有成员勾选框：' + fmt(String(why)));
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
			await evalIn(page, `(() => { const b = Array.from(document.querySelectorAll('.modal button')).find(x => x.textContent.trim() === '取消'); if (b) b.click(); })()`);
			const closed = await waitFor(page, '!document.body.classList.contains("modal-overlay-active")', 5000);
			closed ? ok('取消能关掉弹窗') : bad('点取消后弹窗没关');
		}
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
