// render-gate.mjs: the RENDER GATE for Staff 3.10.0 (go-live 2, release/r6b-3.10.0, step 0 of Release-R6b.ps1). Reads only.
// A real Chromium (Playwright) opens the Cascade-Staff worktree of PR #55, served from a local port, in ?demo mode as owner, admin, finance,
// cleaner and supplies at 390 x 844 (phone, touch), and saves one full-page PNG per screen, each listed in RENDER-GATE.txt beside the board
// it must match on the round 6 canvas, set B (https://claude.ai/artifact/TWeWwxzTdrz1Edd84iEZLj; boards R6Merges, R6MTodayAdmin, R6MMoney,
// R6MMore, R6MHub, R6MCassy, R6MCassyTpl, R6MHelp, R6MGuest, R6MGuestEdit, R6MCalendar, R6MCleaner, R6MProblem, R6MSupplies, R6MPayFor,
// R6MKpis, R6MKpisInv, R6MKpisAdmin). R6Merges is the overview of the 13 merges: every PNG belongs to one of its rows.
// Nothing leaves the machine: the app runs on demo.js (no Supabase client, no network, no storage), the service worker is blocked and every
// request outside the local port is aborted.
//
// demo.js does not answer staff_pay_history_v1, and its staff_pay_admin_list_v1 lines carry no stay dates. The gate wraps the demo client and
// answers those two with made-up rows ("Demo" names only), so Pay and expenses shows what each line pays for (board R6MPayFor). The app itself
// is not changed.
//
// CHECKS (a failure stops the release; exit 3):
//   - no screen of any role shows a real person's name: the registered names read from production by Release-R6b.ps1 (--names, one per
//     line) and the household names the app must never type in. The demo shows only made-up names, so a real name on a demo screen is a
//     name typed into the app;
//   - no screen shows the word "laundry" (the role is "supplies"; the weather advice "bring in the laundry before the rain" is about clothes
//     and is not counted);
//   - the tab bar has exactly 5 tabs for owner, admin and finance (cleaner 4 and supplies 2, the app's own tab rule, CS.tabKeys);
//   - on the owner and admin Today, Unit status is not above Coming up;
//   - the old addresses land on their new homes: owner and admin #manage -> #money, #manage/inquiries -> #bookings, #manage/money ->
//     #money/review, #manage/ops -> #money/ops, #templates -> #reply/templates; finance never stays on a retired Manage address;
//   - a cleaner or supplies account sent to a screen it does not have (#reports, #payrates; supplies also #kpis and #more) lands on Today.
// Screens that need a tap (guest page and its Edit, Report a problem, the KPIs Inventory and Admin segments) are saved when the tap works;
// when it does not, the screen is listed under MISSING (compare it by hand in ?demo) and the run is not stopped for it.
//
// Usage: node render-gate.mjs --root <cascade-staff worktree> --out <folder> [--names <file>]
// Env:   PW_CORE (path of a playwright-core package) and PW_CHROME (a Chromium, Chrome or Edge executable). Both required.
// Exit:  0 every screen saved and every check passed; 1 a screen failed to load or the browser could not start; 2 bad arguments;
//        3 every screen saved but a CHECK failed (listed under Checks failed).
import http from 'node:http';
import { createRequire } from 'node:module';
import { readFileSync, existsSync, mkdirSync, writeFileSync } from 'node:fs';
import { join, extname, resolve, sep, basename } from 'node:path';

const BOARD = 'https://claude.ai/artifact/TWeWwxzTdrz1Edd84iEZLj';
const arg = (k) => { const i = process.argv.indexOf(k); return i > 0 ? process.argv[i + 1] : ''; };
const ROOT = arg('--root') ? resolve(arg('--root')) + sep : '';
const OUT = arg('--out') ? resolve(arg('--out')) : '';
const NAMES_FILE = arg('--names') ? resolve(arg('--names')) : '';
if (!ROOT || !OUT || !existsSync(join(ROOT, 'index.html')) || !existsSync(join(ROOT, 'demo.js'))) {
  console.error('usage: node render-gate.mjs --root <cascade-staff worktree> --out <folder> [--names <file>]   (the root must hold index.html and demo.js)');
  process.exit(2);
}
if (NAMES_FILE && !existsSync(NAMES_FILE)) { console.error('render gate: the names file was not found.'); process.exit(2); }
const req = createRequire(import.meta.url);
let core = null;
try { core = process.env.PW_CORE ? req(process.env.PW_CORE) : null; } catch { core = null; }
const exe = process.env.PW_CHROME;
if (!core || !exe || !existsSync(exe)) { console.error('RENDER GATE: Playwright (PW_CORE) or a browser (PW_CHROME) was not found.'); process.exit(1); }
mkdirSync(OUT, { recursive: true });

// Real names. Whole-name match, and the first word alone when it is 4+ letters and not a demo word. HOUSEHOLD: the names the Staff tests
// already forbid in the app code (tests/s162-r6b.test.mjs); they come from registered accounts only, never from the code.
const DEMO_WORDS = new Set(['demo', 'sample', 'maria', 'ana', 'jun', 'rene', 'mia', 'leo', 'rosa', 'lina', 'owner', 'admin', 'cleaner', 'supplies', 'finance', 'staff', 'cassy', 'mama', 'ate', 'kuya', 'tita', 'tito', 'lola', 'lolo', 'nanay', 'tatay']);
const HOUSEHOLD = ['Honey', 'Lloyd', 'Marifel', 'Saning'];
const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const nameRes = [];
{
  const seen = new Set();
  const raws = HOUSEHOLD.slice();
  if (NAMES_FILE) raws.push(...readFileSync(NAMES_FILE, 'utf8').split(/\r?\n/));
  for (const raw of raws) {
    const n = raw.trim().replace(/\s+/g, ' '); if (!n) continue;
    const forms = [n]; const first = n.split(' ').find((w) => !DEMO_WORDS.has(w.toLowerCase().replace(/\.$/, ''))) || '';
    if (first && first.length >= 4 && first !== n) forms.push(first);
    for (const f of forms) { const k = f.toLowerCase(); if (seen.has(k) || DEMO_WORDS.has(k)) continue; seen.add(k); nameRes.push(new RegExp('(^|[^\\p{L}])' + esc(f) + '($|[^\\p{L}])', 'iu')); }
  }
}

const MIME = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.webmanifest': 'application/manifest+json',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.woff2': 'font/woff2', '.svg': 'image/svg+xml', '.ico': 'image/x-icon' };
const server = http.createServer((rq, rs) => {
  const p = decodeURIComponent(rq.url.split('?')[0]);
  const f = join(ROOT, p === '/' ? 'index.html' : p);
  if (!f.startsWith(ROOT) || !existsSync(f) || f === ROOT) { rs.writeHead(404); rs.end(); return; }
  rs.writeHead(200, { 'content-type': MIME[extname(f)] || 'application/octet-stream' }); rs.end(readFileSync(f));
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const base = 'http://127.0.0.1:' + server.address().port + '/';

// The two pay reads, answered with made-up rows that carry the set B line keys (transport, receipt_path, checkin_date, checkout_date).
// Runs in the page before any script (addInitScript).
function r6bFixtures() {
  const now = Date.now();
  const at = (days, hh, mm) => { const d = new Date(now); d.setUTCDate(d.getUTCDate() + days); d.setUTCHours(hh - 8, mm, 0, 0); return d.toISOString(); }; // hh:mm Manila
  const day = (days) => at(days, 12, 0).slice(0, 10);
  const MGR = ['owner', 'admin', 'finance'];
  const lines = [
    { kind: 'clean', date: day(-1), type: 'turnover', description: 'Turnover clean', amount: 500, transport: 75, checkin_date: day(-4), checkout_date: day(-1) },
    { kind: 'clean', date: day(-2), type: 'mid_stay', description: 'Mid-stay clean', amount: 500, transport: 0, checkin_date: null, checkout_date: null },
    { kind: 'claim', date: day(-1), description: 'Demo: dish soap and sponges', amount: 75, receipt_path: 'demo/receipt.jpg' }];
  const reqOpen = { id: 'demo-req-1', ref: 'PR-DEMO-1', status: 'requested', payee_name: 'Demo Cleaner', total: 1150, created_at: at(0, 9, 40), paying_by_name: null, paying_by_user_id: null, paying_at: null,
    sent_said_at: null, paid_at: null, paid_by_name: null, has_proof: false, bank_reference: null, proof_path: null, has_qr: true, lines };
  const reqPaid = { id: 'demo-req-2', ref: 'PR-DEMO-2', status: 'paid', payee_name: 'Demo Cleaner', total: 500, created_at: at(-6, 15, 10), paying_by_name: 'Demo Admin', paying_by_user_id: null, paying_at: at(-6, 18, 0),
    sent_said_at: at(-6, 18, 5), paid_at: at(-6, 18, 6), paid_by_name: 'Demo Admin', has_proof: true, bank_reference: 'DEMO-0001', proof_path: 'demo/proof.jpg', has_qr: true,
    lines: [{ kind: 'clean', date: day(-7), type: 'turnover', description: 'Turnover clean', amount: 500, transport: 0, checkin_date: day(-9), checkout_date: day(-7) }] };
  const answers = {
    staff_pay_history_v1: (a, role) => MGR.includes(role) ? { ok: true, month: String(a.p_month || day(0)).slice(0, 7) + '-01', requests: [reqPaid], open: [reqOpen] } : { ok: false, reason: 'not_authorized' },
    staff_pay_admin_list_v1: (a, role) => MGR.includes(role) ? { ok: true, requests: [reqOpen, reqPaid],
      unrequested: [{ payee_user_id: '00000000-0000-4000-8000-000000000101', payee_name: 'Demo Supplies', staff_name: 'Demo Supplies', total: 250, sessions: [{ id: 'demo-s9', date: day(-2), type: 'supplies', base: 250, transport: 0 }], claims: [] }] } : { ok: false, error: 'forbidden' },
  };
  let held;
  Object.defineProperty(window, 'CSDemo', { configurable: true, get() { return held; }, set(v) {
    if (v && typeof v.client === 'function' && !v.__r6bgate) {
      const make = v.client;
      v.client = function (role) {
        const c = make.apply(this, arguments), rpc = c && c.rpc;
        if (typeof rpc === 'function') c.rpc = function (name, a) {
          if (Object.prototype.hasOwnProperty.call(answers, name)) return Promise.resolve({ data: answers[name](a || {}, role), error: null });
          return rpc.call(this, name, a);
        };
        return c;
      };
      v.__r6bgate = true;
    }
    held = v;
  } });
}

// Screens. kind: 'route' (open the hash), or a tap after the hash: 'guest', 'guest-edit', 'problem', 'seg'. land: the hash the address must end on.
// mustHome: the role must land on Today. landNotManage: the role must not stay on a retired Manage address.
const S = (name, hash, board, extra) => Object.assign({ name, hash, board, kind: 'route' }, extra || {});
const MGR_SCREENS = [
  S('today', '#home', 'R6MTodayAdmin'),
  S('bookings', '#bookings', 'R6MTodayAdmin (booking rows: Confirm / Review) and R6MMore (Bookings)'),
  S('money', '#money', 'R6MMoney'), S('money-review', '#money/review', 'R6MMoney (Transactions to review)'), S('money-ops', '#money/ops', 'R6MMoney (Ops)'),
  S('payex', '#payex', 'R6MPayFor'),
  S('more', '#more', 'R6MMore'), S('hub', '#hub', 'R6MHub'),
  S('cassy', '#reply', 'R6MCassy'), S('cassy-templates', '#reply/templates', 'R6MCassyTpl'), S('help', '#help', 'R6MHelp'),
  S('calendar-card', '#calendar/house', 'R6MCalendar'),
  S('guest', '#calendar/house', 'R6MGuest', { kind: 'guest' }), S('guest-edit', '#calendar/house', 'R6MGuestEdit', { kind: 'guest-edit' }),
  S('kpis', '#kpis', 'R6MKpis'), S('kpis-inventory', '#kpis', 'R6MKpisInv', { kind: 'seg', seg: 'inventory' }), S('kpis-admin', '#kpis', 'R6MKpisAdmin', { kind: 'seg', seg: 'admin' }),
  S('old-manage', '#manage', 'R6MMoney (old #manage)', { land: '#money' }),
  S('old-manage-inquiries', '#manage/inquiries', 'R6MMore Bookings (old #manage/inquiries)', { land: '#bookings' }),
  S('old-manage-money', '#manage/money', 'R6MMoney Transactions to review (old #manage/money)', { land: '#money/review' }),
  S('old-manage-ops', '#manage/ops', 'R6MMoney Ops (old #manage/ops)', { land: '#money/ops' }),
  S('old-templates', '#templates', 'R6MCassyTpl (old #templates)', { land: '#reply/templates' }),
];
const PLAN = {
  owner: MGR_SCREENS, admin: MGR_SCREENS,
  finance: [S('today', '#home', 'R6MTodayAdmin (finance)'), S('money', '#money', 'R6MMoney (finance: no Transactions to review, no Ops)'), S('payex', '#payex', 'R6MPayFor (finance)'),
    S('more', '#more', 'R6MMore (finance)'), S('help', '#help', 'R6MHelp (finance)'), S('kpis', '#kpis', 'R6MKpis (finance)'),
    S('old-manage', '#manage', 'old #manage (finance)', { landNotManage: true }), S('old-manage-inquiries', '#manage/inquiries', 'old #manage/inquiries (finance)', { landNotManage: true }),
    S('old-manage-money', '#manage/money', 'old #manage/money (finance)', { landNotManage: true }), S('old-manage-ops', '#manage/ops', 'old #manage/ops (finance)', { landNotManage: true }),
    S('old-templates', '#templates', 'old #templates (finance)', { landNotManage: true })],
  cleaner: [S('today', '#home', 'R6MCleaner'), S('problem', '#home', 'R6MProblem', { kind: 'problem' }), S('calendar-card', '#calendar/house', 'R6MCalendar (cleaner: notes to read, no Edit)'),
    S('kpis', '#kpis', 'R6MKpis (cleaner: two segments, no money)'), S('more', '#more', 'R6MMore (cleaner)'),
    S('reports-lands-today', '#reports', 'must be Today', { mustHome: true }), S('payrates-lands-today', '#payrates', 'must be Today', { mustHome: true })],
  supplies: [S('today', '#home', 'R6MSupplies'), S('stock', '#stock', 'R6MSupplies (Inventory)'),
    S('reports-lands-today', '#reports', 'must be Today', { mustHome: true }), S('payrates-lands-today', '#payrates', 'must be Today', { mustHome: true }),
    S('kpis-lands-today', '#kpis', 'must be Today', { mustHome: true }), S('more-lands-today', '#more', 'must be Today', { mustHome: true })],
};
const TABS = { owner: 5, admin: 5, finance: 5, cleaner: 4, supplies: 2 };
const OLD = [/after the next update/i, /not part of the demo/i];
const LAUNDRY_OK = /bring in the laundry before the rain/i;

const b = await core.chromium.launch({ executablePath: exe, headless: true });
const list = [], notes = [], bad = [], missing = [];
let failed = 0;
async function openCtx(role) {
  const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  await ctx.route('**/*', (r) => (r.request().url().startsWith(base) ? r.continue() : r.abort()));
  await ctx.addInitScript(r6bFixtures);
  const page = await ctx.newPage();
  const errs = []; page.on('pageerror', (e) => errs.push(String(e && e.message || e).slice(0, 160)));
  return { ctx, page, errs };
}
const readPage = (page) => page.evaluate(() => {
  const v = document.querySelector('.view.on');
  const tb = document.getElementById('tabbar');
  const us = document.getElementById('US_card'), cu = document.getElementById('AD_msgs');
  let order = 'n/a';
  if (us && cu) order = (us.compareDocumentPosition(cu) & Node.DOCUMENT_POSITION_FOLLOWING) ? 'unit-status-above' : 'coming-up-above';
  const house = v ? [...v.querySelectorAll('.A_label')].filter((x) => x.textContent.trim() === 'House').length : 0;
  return { hash: location.hash, view: v ? v.id : '', all: document.body.innerText, house,
    tabs: tb && !tb.hidden ? tb.querySelectorAll('a.tab').length : -1, order,
    footer: (document.body.innerText.match(/v3\.\d+\.\d+/) || [''])[0], text: (v || document.body).innerText.slice(0, 4000) };
});
const settle = (page, ms) => page.waitForTimeout(ms || 1500);
try {
  for (const role of Object.keys(PLAN)) {
    const cur = await openCtx(role);
    const page = cur.page;
    for (const sc of PLAN[role]) {
      const file = join(OUT, role + '-' + sc.name + '.png');
      try {
        // a fresh load per screen: no sheet, viewer or tapped state carries into the next screen
        await page.goto(base + 'index.html?demo&role=' + role + sc.hash, { waitUntil: 'load', timeout: 30000 });
        await page.waitForSelector('.view.on, section.view.on', { timeout: 20000 });
        await settle(page, 1800);
        let tapped = true;
        if (sc.kind === 'guest' || sc.kind === 'guest-edit') {
          const t = page.locator('.view.on a.G5_row[href^="#guests/"]', { has: page.locator('.G5_t', { hasText: /^Edit$/ }) }).first();
          if (await t.count()) {
            await t.click({ timeout: 5000 });
            tapped = await page.waitForFunction(() => /^#guests\//.test(location.hash), null, { timeout: 8000 }).then(() => true, () => false);
            await settle(page, 1500);
            if (tapped && sc.kind === 'guest-edit') {
              const e = page.locator('.view.on [data-act="edit"]').first();
              if (await e.count()) { await e.click({ timeout: 5000 }); await settle(page, 1200); } else tapped = false;
            }
          } else tapped = false;
        } else if (sc.kind === 'problem') {
          const t = page.locator('.view.on [data-act="prob-open"]').first();
          if (await t.count()) { await t.click({ timeout: 5000 }); tapped = await page.locator('#cs-h', { hasText: 'Report a problem' }).waitFor({ state: 'visible', timeout: 5000 }).then(() => true, () => false); } else tapped = false;
        } else if (sc.kind === 'seg') {
          const t = page.locator('[data-kact="seg"][data-seg="' + sc.seg + '"]').first();
          if (await t.count()) { await t.click({ timeout: 5000 }); await settle(page, 1200); } else tapped = false;
        }
        if (sc.kind !== 'route') await settle(page, 800);
        const st = await readPage(page);
        await page.screenshot({ path: file, fullPage: true });
        list.push({ file, board: sc.board });
        if (!tapped) missing.push(role + ' ' + sc.name + ' (' + sc.board + '): the tap did not open it; the PNG shows the screen before the tap. Open it by hand in ?demo&role=' + role + ' and compare.');
        if (OLD.some((re) => re.test(st.text))) notes.push(role + ' ' + sc.name + ': shows an older-server line (the demo cannot reach this screen\'s data)');
        if (sc.name === 'today' && st.footer) notes.push(role + ' footer: ' + st.footer);
        // checks
        const lines = st.all.split('\n');
        const lh = lines.filter((l) => /laundry/i.test(l) && !LAUNDRY_OK.test(l)).slice(0, 3);
        if (lh.length) bad.push(role + ' ' + sc.name + ': shows the word "laundry": ' + lh.map((l) => '"' + l.trim().slice(0, 80) + '"').join(', '));
        const nh = []; for (const re of nameRes) { const l = lines.find((x) => re.test(x)); if (l) nh.push('"' + l.trim().slice(0, 80) + '"'); }
        if (nh.length) bad.push(role + ' ' + sc.name + ': shows a real person\'s name (names on demo screens are typed into the app): ' + [...new Set(nh)].slice(0, 3).join(', '));
        if (sc.kind === 'route' && st.tabs >= 0 && st.tabs !== TABS[role]) bad.push(role + ' ' + sc.name + ': the tab bar has ' + st.tabs + ' tabs, expected ' + TABS[role]);
        if ((role === 'owner' || role === 'admin') && sc.name === 'today') {
          if (st.order === 'unit-status-above') bad.push(role + ' today: Unit status is above Coming up');
          else if (st.order === 'n/a') notes.push(role + ' today: Unit status or Coming up is not on the page, so their order was not checked');
          if (st.house !== 1) notes.push(role + ' today: ' + st.house + ' "House" lists (the board has one): compare with R6MTodayAdmin');
        }
        if (sc.land && st.hash !== sc.land) bad.push(role + ' ' + sc.name + ': ' + sc.hash + ' landed on ' + (st.hash || '(no address)') + ', expected ' + sc.land);
        if (sc.landNotManage && /^#manage(\/(?!kpis)|$)/.test(st.hash)) bad.push(role + ' ' + sc.name + ': ' + sc.hash + ' stayed on the retired address ' + st.hash);
        if (sc.mustHome && st.view !== 'v-home') bad.push(role + ' ' + sc.name + ': ' + sc.hash + ' opened ' + (st.view || 'no view') + ', not Today');
      } catch (e) {
        failed++; notes.push(role + ' ' + sc.name + ': FAILED to load (' + String(e && e.message || e).split('\n')[0].slice(0, 160) + ')');
      }
    }
    if (cur.errs.length) notes.push(role + ': page errors: ' + [...new Set(cur.errs)].slice(0, 3).join(' | '));
    await cur.ctx.close();
  }
} finally { await b.close(); server.close(); }
const w = Math.max(...list.map((x) => basename(x.file).length), 10);
const txt = ['RENDER GATE Staff 3.10.0 (PR #55 worktree, ?demo, 390x844, the two pay reads answered with made-up rows)', 'Boards (round 6 canvas, set B; R6Merges is the overview): ' + BOARD, 'Folder: ' + OUT, '',
  'Screenshot' + ' '.repeat(w - 8) + 'Board', ...list.map((x) => '  ' + basename(x.file).padEnd(w + 2) + x.board), '',
  'MISSING (open by hand in ?demo and compare):', ...(missing.length ? missing.map((n) => '  ' + n) : ['  none']), '',
  'Notes:', ...(notes.length ? notes.map((n) => '  ' + n) : ['  none']), '',
  'Checks failed (real names, "laundry", tab count, Unit status above Coming up, old addresses, staff routes land on Today):', ...(bad.length ? bad.map((n) => '  ' + n) : ['  none'])].join('\n');
writeFileSync(join(OUT, 'RENDER-GATE.txt'), txt + '\n');
console.log(txt);
console.log('RENDER-GATE-RESULT screens=' + list.length + ' failed=' + failed + ' missing=' + missing.length + ' checks_failed=' + bad.length + ' names_checked=' + nameRes.length);
process.exit(failed ? 1 : bad.length ? 3 : 0);
