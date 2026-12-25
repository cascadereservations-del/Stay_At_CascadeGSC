// dn-wait-pages.mjs: read-only. B.14: waits until the live Staff app serves the release (sw.js holds cs-shell-v163 and app.js 3.11.17), checking every
// 15 seconds for up to 15 minutes. It prints each new answer. When the answer has not changed for 2 minutes it says so once: then look at what is watched
// (the Pages deploy run of Cascade-Staff main: `gh run list -R cascadereservations-del/Cascade-Staff --branch main --limit 3`; the merge commit on main;
// the address), instead of waiting on. Exit 0 when live, 1 at the time limit.
const BASE = process.env.DN_PAGES_BASE || 'https://cascadereservations-del.github.io/Cascade-Staff/'; // DN_PAGES_BASE: local tests only
const WANT = { shell: 'cs-shell-v163', version: '3.11.17' };
const read = async (f) => { try { const r = await fetch(BASE + f + '?t=' + Date.now(), { headers: { 'cache-control': 'no-cache' } }); return r.ok ? await r.text() : `http ${r.status}`; } catch (e) { return 'no answer'; } };
const t0 = Date.now(); let last = '', since = Date.now(), told = false;
while (Date.now() - t0 < 15 * 60e3) {
  const sw = await read('sw.js'), app = await read('app.js');
  const shell = (sw.match(/cs-shell-v\d+/) || ['-'])[0], version = (app.match(/version:\s*'(\d+\.\d+\.\d+)'/) || [, '-'])[1];
  const now = `shell ${shell} app ${version}`;
  if (now !== last) { console.log(`${new Date().toISOString().slice(11, 19)}Z ${now}`); last = now; since = Date.now(); told = false; }
  if (shell === WANT.shell && version === WANT.version) { console.log('LIVE: cs-shell-v163 and 3.11.17'); process.exit(0); }
  if (!told && Date.now() - since >= 120e3) { console.log('same answer for 2 minutes: check what is watched (the Pages run of main, the merge commit, the address) before waiting on'); told = true; }
  await new Promise((r) => setTimeout(r, 15e3));
}
console.log('NOT LIVE after 15 minutes'); process.exit(1);
