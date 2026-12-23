// render-gate.mjs: the RENDER GATE for Staff 3.10.1 (missing cleaning report notice, release/missing-report-3.10.1, step 0 of Release-3.10.1.ps1). Reads only.
// A real Chromium (Playwright) opens the Cascade-Staff worktree of PR #60 (merged locally onto main) in ?demo mode as cleaner, admin and owner at 390 x 844
// (phone, touch) and saves one full-page PNG per screen, listed in RENDER-GATE.txt.
// The pages are served at the live app's own address (https://cascadereservations-del.github.io/Cascade-Staff/) but every byte comes from the worktree:
// each request under that address is answered from the local files and every other request is aborted. So nothing leaves the machine, and the
// "Send the report" button is built exactly as on the live app (the checklist door, #door/checklist/<date>). The service worker is blocked.
//
// demo.js answers staff_reports_missing_v1 with an empty list (the demo house has every report in). The gate wraps the demo client and answers that one
// call with two made-up rows, in Manila dates: check-out today-2 (check-in today-4) and check-out today (check-in today-2). The app itself is not changed.
//
// CHECKS (a failure stops the release; exit 3):
//   - cleaner #home: the card "2 cleaning reports are not sent yet" with two "Send the report" buttons;
//   - the cleaner taps the first "Send the report": it must go to #door/checklist/<oldest date> (in the demo the door then says it opens in the live
//     app and goes back to Today), or to the checklist address with ?stay=<oldest date>. Nothing is ever submitted;
//   - admin and owner #home: the Needs you rows "Cleaning report not in \u00b7 <d> check-out" for both dates (on Today, or in its See all list).
//
// Usage: node render-gate.mjs --root <cascade-staff worktree> --out <folder>
// Env:   PW_CORE (path of a playwright-core package) and PW_CHROME (a Chromium, Chrome or Edge executable). Both required.
// Exit:  0 every screen saved and every check passed; 1 a screen failed to load or the browser could not start; 2 bad arguments;
//        3 every screen saved but a CHECK failed (listed under Checks failed).
import { createRequire } from 'node:module';
import { readFileSync, existsSync, mkdirSync, writeFileSync, statSync } from 'node:fs';
import { join, extname, resolve, sep, basename } from 'node:path';

const arg = (k) => { const i = process.argv.indexOf(k); return i > 0 ? process.argv[i + 1] : ''; };
const ROOT = arg('--root') ? resolve(arg('--root')) + sep : '';
const OUT = arg('--out') ? resolve(arg('--out')) : '';
if (!ROOT || !OUT || !existsSync(join(ROOT, 'index.html')) || !existsSync(join(ROOT, 'demo.js'))) {
  console.error('usage: node render-gate.mjs --root <cascade-staff worktree> --out <folder>   (the root must hold index.html and demo.js)');
  process.exit(2);
}
const req = createRequire(import.meta.url);
let core = null;
try { core = process.env.PW_CORE ? req(process.env.PW_CORE) : null; } catch { core = null; }
const exe = process.env.PW_CHROME;
if (!core || !exe || !existsSync(exe)) { console.error('RENDER GATE: Playwright (PW_CORE) or a browser (PW_CHROME) was not found.'); process.exit(1); }
mkdirSync(OUT, { recursive: true });

// Manila dates (UTC+8, no daylight time) and the app's own day label ("21 Dec").
const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const manila = (days) => new Date(Date.now() + 8 * 3600000 + days * 86400000).toISOString().slice(0, 10);
const label = (iso) => +iso.slice(8, 10) + ' ' + MON[+iso.slice(5, 7) - 1];
const ROWS = [{ checkout_date: manila(-2), checkin_date: manila(-4), days_late: 2 }, { checkout_date: manila(0), checkin_date: manila(-2), days_late: 0 }];
const FIRST = ROWS[0].checkout_date;
const CARD = '2 cleaning reports are not sent yet';
const NY_ROWS = ROWS.map((r) => 'Cleaning report not in \u00b7 ' + label(r.checkout_date) + ' check-out');

const ORIGIN = 'https://cascadereservations-del.github.io';
const BASE = ORIGIN + '/Cascade-Staff/';
const MIME = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.webmanifest': 'application/manifest+json',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.woff2': 'font/woff2', '.svg': 'image/svg+xml', '.ico': 'image/x-icon' };

// Runs in the page before any script: answers staff_reports_missing_v1 with the two rows, and keeps a list of every hash the page went to.
function gateFixtures(rows) {
  window.__gateHashes = [];
  window.addEventListener('hashchange', (e) => { try { window.__gateHashes.push(new URL(e.newURL).hash); } catch { /* ignore */ } });
  for (const k of ['pushState', 'replaceState']) {   // a router that moves by history calls is logged too
    const o = history[k];
    history[k] = function (s, t, u) { try { if (u != null) window.__gateHashes.push(new URL(String(u), location.href).hash); } catch { /* ignore */ } return o.apply(this, arguments); };
  }
  let held;
  Object.defineProperty(window, 'CSDemo', { configurable: true, get() { return held; }, set(v) {
    if (v && typeof v.client === 'function' && !v.__missgate) {
      const make = v.client;
      v.client = function () {
        const c = make.apply(this, arguments), rpc = c && c.rpc;
        if (typeof rpc === 'function') c.rpc = function (name, a) {
          if (name === 'staff_reports_missing_v1') return Promise.resolve({ data: { ok: true, missing: JSON.parse(JSON.stringify(rows)) }, error: null });
          return rpc.call(this, name, a);
        };
        return c;
      };
      v.__missgate = true;
    }
    held = v;
  } });
}

const b = await core.chromium.launch({ executablePath: exe, headless: true });
const list = [], notes = [], bad = [];
let failed = 0;
async function openCtx() {
  const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  await ctx.route('**/*', (r) => {
    const u = r.request().url();
    if (!u.startsWith(BASE)) return r.abort();
    let p = '';
    try { p = decodeURIComponent(new URL(u).pathname.slice('/Cascade-Staff/'.length)); } catch { p = ''; }
    if (p === '' || p.endsWith('/')) p += 'index.html';
    const f = resolve(ROOT, p);
    if (!f.startsWith(ROOT) || !existsSync(f) || statSync(f).isDirectory()) return r.fulfill({ status: 404, body: '' });
    return r.fulfill({ status: 200, contentType: MIME[extname(f)] || 'application/octet-stream', body: readFileSync(f) });
  });
  await ctx.addInitScript(gateFixtures, ROWS);
  const page = await ctx.newPage();
  const errs = []; page.on('pageerror', (e) => errs.push(String(e && e.message || e).slice(0, 160)));
  return { ctx, page, errs };
}
const viewText = (page) => page.evaluate(() => (document.querySelector('.view.on') || document.body).textContent.replace(/\s+/g, ' '));
const shot = async (page, role, name, what) => { const file = join(OUT, role + '-' + name + '.png'); await page.screenshot({ path: file, fullPage: true }); list.push({ file, what }); };

async function openHome(page, role) {
  await page.goto(BASE + 'index.html?demo&role=' + role + '#home', { waitUntil: 'load', timeout: 30000 });
  await page.waitForSelector('.view.on', { timeout: 20000 });
  await page.waitForTimeout(1800);
}

try {
  // ---- cleaner ----
  {
    const { ctx, page, errs } = await openCtx();
    try {
      await openHome(page, 'cleaner');
      const card = page.locator('.view.on section.S_miss');
      await card.first().waitFor({ state: 'visible', timeout: 10000 }).catch(() => {});
      await shot(page, 'cleaner', 'home', 'cleaner Today: the card "' + CARD + '" with two "Send the report" buttons');
      const head = (await card.count()) ? ((await card.first().locator('.S_missHead').textContent()) || '').trim() : '';
      const btns = card.locator('a.S_missGo', { hasText: 'Send the report' });
      const nb = (await card.count()) ? await btns.count() : 0;
      if (head !== CARD) bad.push('cleaner home: the card heading is "' + (head || '(no card)') + '", expected "' + CARD + '"');
      if (nb !== 2) bad.push('cleaner home: ' + nb + ' "Send the report" buttons, expected 2');
      if (nb > 0) {
        const href = (await btns.first().getAttribute('href')) || '';
        notes.push('cleaner: the first "Send the report" goes to ' + href);
        if (href.startsWith('#')) {
          await btns.first().click({ timeout: 5000 });
          await page.waitForTimeout(1500);
          const st = await page.evaluate(() => ({ hash: location.hash, hashes: window.__gateHashes || [], toast: ((document.getElementById('cs-toast') || {}).textContent || '').trim() }));
          await shot(page, 'cleaner', 'send-the-report', 'cleaner after tapping the first "Send the report" (went to ' + (st.hashes.join(' then ') || st.hash) + (st.toast ? '; demo note: ' + st.toast : '') + ')');
          if (!st.hashes.includes('#door/checklist/' + FIRST) && st.hash !== '#door/checklist/' + FIRST) bad.push('cleaner tap: went to ' + (st.hashes.join(', ') || st.hash || '(nowhere)') + ', expected #door/checklist/' + FIRST);
        } else {
          let u = null; try { u = new URL(href); } catch { u = null; }
          const want = page.waitForRequest((r) => r.url().startsWith(href.split('#')[0]), { timeout: 8000 }).then((r) => r.url(), () => '');
          await btns.first().click({ timeout: 5000 }).catch(() => {});
          const went = await want;
          await page.waitForTimeout(800);
          await shot(page, 'cleaner', 'send-the-report', 'cleaner after tapping the first "Send the report" (asked for ' + (went || href) + '; the gate lets no request leave the machine)');
          if (!u || u.protocol !== 'https:' || u.searchParams.get('stay') !== FIRST) bad.push('cleaner tap: the checklist address ' + href + ' does not carry ?stay=' + FIRST);
        }
      }
      if (errs.length) notes.push('cleaner: page errors: ' + [...new Set(errs)].slice(0, 3).join(' | '));
    } catch (e) { failed++; notes.push('cleaner: FAILED to load (' + String(e && e.message || e).split('\n')[0].slice(0, 160) + ')'); }
    await ctx.close();
  }
  // ---- admin and owner ----
  for (const role of ['admin', 'owner']) {
    const { ctx, page, errs } = await openCtx();
    try {
      await openHome(page, role);
      await page.waitForFunction((w) => { const t = (document.querySelector('.view.on') || document.body).textContent.replace(/\s+/g, ' '); return w.every((x) => t.includes(x)) || !!document.querySelector('.view.on [data-act="attn-open"]'); }, NY_ROWS, { timeout: 10000 }).catch(() => {});
      // open Needs you and its fold so the PNG shows the rows
      await page.evaluate(() => { const d = document.getElementById('NY_card'); if (d && !d.open) d.open = true; });
      const fold = page.locator('.view.on #B_h[aria-expanded="false"]');
      if (await fold.count()) { await fold.first().click({ timeout: 5000 }).catch(() => {}); }
      await page.waitForTimeout(900);
      await shot(page, role, 'home', role + ' Today: Needs you open, with the rows "' + NY_ROWS.join('" and "') + '"');
      let txt = await viewText(page);
      let miss = NY_ROWS.filter((x) => !txt.includes(x));
      if (miss.length) {
        const all = page.locator('.view.on [data-act="attn-open"]');
        if (await all.count()) {
          await all.first().click({ timeout: 5000 }).catch(() => {});
          await page.waitForTimeout(1200);
          txt = await page.evaluate(() => document.body.textContent.replace(/\s+/g, ' '));
          await shot(page, role, 'needs-you-all', role + ' Needs you, See all (the rows did not fit on Today)');
          miss = NY_ROWS.filter((x) => !txt.includes(x));
          if (!miss.length) notes.push(role + ': the rows are in the See all list of Needs you (Today shows the first 4 rows)');
        }
      }
      for (const m of miss) bad.push(role + ' home: the Needs you row "' + m + '" is not shown');
      if (errs.length) notes.push(role + ': page errors: ' + [...new Set(errs)].slice(0, 3).join(' | '));
    } catch (e) { failed++; notes.push(role + ': FAILED to load (' + String(e && e.message || e).split('\n')[0].slice(0, 160) + ')'); }
    await ctx.close();
  }
} finally { await b.close(); }

const w = Math.max(...list.map((x) => basename(x.file).length), 10);
const txt = ['RENDER GATE Staff 3.10.1 (PR #60 merged locally onto Cascade-Staff main, ?demo, 390x844, staff_reports_missing_v1 answered with two made-up rows)',
  'Rows given to the app (Manila dates): ' + ROWS.map((r) => 'check-out ' + r.checkout_date + ' (check-in ' + r.checkin_date + ')').join(', '), 'Folder: ' + OUT, '',
  'Screenshot' + ' '.repeat(w - 8) + 'What it must show', ...list.map((x) => '  ' + basename(x.file).padEnd(w + 2) + x.what), '',
  'Notes:', ...(notes.length ? notes.map((n) => '  ' + n) : ['  none']), '',
  'Checks failed (the cleaner card and its two buttons, the tap to the checklist, the admin and owner Needs you rows):', ...(bad.length ? bad.map((n) => '  ' + n) : ['  none'])].join('\n');
writeFileSync(join(OUT, 'RENDER-GATE.txt'), txt + '\n');
console.log(txt);
console.log('RENDER-GATE-RESULT screens=' + list.length + ' failed=' + failed + ' checks_failed=' + bad.length);
process.exit(failed ? 1 : bad.length ? 3 : 0);
