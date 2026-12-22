// render-gate.mjs: the round 6 RENDER GATE for Staff 3.9.3 (release/r6-3.9.3, step 0 of Release-R6.ps1). Reads only.
// A real Chromium (Playwright) opens the Cascade-Staff worktree of PR #54, served from a local port, in ?demo mode as owner, admin, finance,
// cleaner and supplies at 390 x 844 (phone, touch), and saves one full-page PNG per screen, each listed in RENDER-GATE.txt beside the board
// it must match on the round 6 canvas (https://claude.ai/artifact/TWeWwxzTdrz1Edd84iEZLj). Nothing leaves the machine: the app runs on demo.js
// (no Supabase client, no network, no storage), the service worker is blocked and every request outside the local port is aborted.
//
// demo.js does not answer the round 6 reads (staff_pay_history_v1, cleaning_reports_v1, cleaning_report_v1 with photo groups,
// staff_stay_people_v1, a supplies pay rate in admin_pay_rates_v1, a waiting request in staff_pay_admin_list_v1). The gate wraps the demo
// client and answers those with made-up rows ("Demo" and "Sample" names, placeholder photos, no real person), as the round 5 gate did.
// The app itself is not changed. Today is drawn twice for owner and admin: with one pay request waiting (board R6Today) and with none
// (board R6TodayClosed, Needs you folded).
//
// CHECKS (a failure stops the release; exit 3):
//   - no screen of any role shows a registered person's name (--names: one name per line, read from production by Release-R6.ps1;
//     the demo shows only made-up names, so a real name on a demo screen is a name typed into the app);
//   - no screen shows the word "laundry" (the role is "supplies"; the weather advice "bring in the laundry before the rain" is about clothes
//     and is not counted);
//   - the tab bar has exactly 5 tabs for owner, admin and finance (cleaner 4 and supplies 2, the app's own tab rule, CS.tabKeys);
//   - on the owner and admin Today, Unit status is not above Coming up;
//   - a cleaner or supplies account sent to #reports or #payrates lands on Today.
// Screens that need a tap (photo viewer, the two For options of Pay rates, Stay times in Edit booking) are saved when the tap works; when it
// does not, the screen is listed under MISSING (compare it by hand in ?demo) and the run is not stopped for it.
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

// Registered names (production, read-only). Whole-name match, and the first word alone when it is 4+ letters and not a demo word.
const DEMO_WORDS = new Set(['demo', 'sample', 'maria', 'ana', 'jun', 'rene', 'mia', 'leo', 'rosa', 'lina', 'owner', 'admin', 'cleaner', 'supplies', 'finance', 'staff', 'cassy', 'mama', 'ate', 'kuya', 'tita', 'tito', 'lola', 'lolo', 'nanay', 'tatay']);
const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const nameRes = [];
if (NAMES_FILE) {
  const seen = new Set();
  for (const raw of readFileSync(NAMES_FILE, 'utf8').split(/\r?\n/)) {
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

// The round 6 reads, answered with made-up rows. Runs in the page before any script (addInitScript). opt.closed: no pay request waits.
function r6Fixtures(opt) {
  const closed = !!(opt && opt.closed);
  const now = Date.now();
  const at = (days, hh, mm) => { const d = new Date(now); d.setUTCDate(d.getUTCDate() + days); d.setUTCHours(hh - 8, mm, 0, 0); return d.toISOString(); }; // hh:mm Manila
  const day = (days) => at(days, 12, 0).slice(0, 10);
  const MGR = ['owner', 'admin', 'finance'];
  const lineClean = (d, guest) => ({ kind: 'clean', date: day(d), type: 'turnover', description: 'Turnover clean', amount: 400, transport: 100, guest, checkout_date: day(d) });
  const lineClaim = (d) => ({ kind: 'claim', date: day(d), description: 'Demo: dish soap and sponges', amount: 185, receipt_path: 'demo/receipt.jpg' });
  const reqOpen = { id: 'demo-req-1', ref: 'PR-DEMO-1', status: 'requested', payee_name: 'Demo Cleaner', total: 685, created_at: at(0, 9, 40), paying_by_name: null, paying_by_user_id: null, paying_at: null,
    sent_said_at: null, paid_at: null, paid_by_name: null, has_proof: false, bank_reference: null, proof_path: null, has_qr: true, lines: [lineClean(-1, 'Demo Guest Zero'), lineClaim(-1)] };
  const reqPaid = { id: 'demo-req-2', ref: 'PR-DEMO-2', status: 'paid', payee_name: 'Demo Cleaner', total: 500, created_at: at(-6, 15, 10), paying_by_name: 'Demo Admin', paying_by_user_id: null, paying_at: at(-6, 18, 0),
    sent_said_at: at(-6, 18, 5), paid_at: at(-6, 18, 6), paid_by_name: 'Demo Admin', has_proof: true, bank_reference: 'DEMO-0001', proof_path: 'demo/proof.jpg', has_qr: true, lines: [lineClean(-7, 'Demo Guest Minus')] };
  const reps = {
    cleaning: [
      { id: 'demo-rep-1', kind: 'cleaning', stay_uid: 'demo-stay-0', guest_first: 'Demo', submitted_at: at(-1, 13, 5), by_name: 'Demo Cleaner', issues: 1, reviewed_at: null, reviewed_by_name: null,
        next_stay_uid: 'demo-stay-1', next_guest_first: 'Demo Guest One', photo_count: 22, missing_count: 2, incomplete: true, in_drive: false },
      { id: 'demo-rep-2', kind: 'cleaning', stay_uid: 'demo-stay-x', guest_first: 'Demo', submitted_at: at(-200, 12, 40), by_name: 'Demo Cleaner', issues: 0, reviewed_at: at(-200, 18, 0), reviewed_by_name: 'Demo Admin',
        next_stay_uid: 'demo-stay-0', next_guest_first: 'Demo Guest Zero', photo_count: 24, missing_count: 0, incomplete: false, in_drive: true },
    ],
    supplies: [
      { id: 'demo-lr-1', kind: 'supplies', stay_uid: 'demo-stay-1', guest_first: 'Demo Guest One', submitted_at: at(-1, 16, 20), by_name: 'Demo Supplies', issues: 0, reviewed_at: null, reviewed_by_name: null, next_stay_uid: 'demo-stay-1', next_guest_first: 'Demo Guest One' },
    ],
  };
  const ph = (g, n) => Array.from({ length: n }, (_, i) => ({ path: 'demo/r6/' + g + '-' + (i + 1) + '.jpg', label: g.charAt(0).toUpperCase() + g.slice(1) + ' ' + (i + 1) }));
  const groups = [
    { key: 'bedroom', name: 'Bedroom', expected: 6, photos: ph('bedroom', 6), missing: [] },
    { key: 'bathroom', name: 'Bathroom', expected: 6, photos: ph('bathroom', 5), missing: ['Shower drain'] },
    { key: 'kitchen', name: 'Kitchen', expected: 6, photos: ph('kitchen', 6), missing: [] },
    { key: 'problems', name: 'Problems', expected: null, photos: ph('problem', 2), missing: [] },
    { key: 'meters', name: 'Meters', expected: 2, photos: [{ path: 'demo/r6/meter-power.jpg', label: 'Power meter' }], missing: ['Water meter'] },
  ];
  const report = (id) => {
    const row = reps.cleaning.concat(reps.supplies).find((r) => r.id === id);
    if (!row) return { ok: false, reason: 'report_not_found' };
    if (row.kind === 'supplies') return { ok: true, report: Object.assign({}, row, { sections: [], photos: [], meters: null, email_sent_at: null, notes: [{ text: 'Demo: pillow cases short, bought tomorrow', urgent: false }],
      items: [{ name: 'Bath towels', qty: 4 }, { name: 'Bed sheets', qty: 2 }, { name: 'Pillow cases', qty: 4, short: true }] }) };
    const flat = groups.reduce((a, g) => a.concat(g.photos.map((p) => p.path)), []);
    return { ok: true, report: Object.assign({}, row, { photos: flat, email_sent_at: null, email_archived: false, meters: { power: 1234.5, water: 321.2, photo_paths: ['demo/r6/meter-power.jpg'] },
      photo_groups: row.in_drive ? [] : groups, photos_expected: 26, photos_sent: 20, in_drive: !!row.in_drive, drive_url: null,
      incomplete: row.incomplete ? ['No water meter photo', '1 checklist item not ticked in the bathroom', '20 photos sent, 26 expected'] : [],
      notes: [{ text: 'Demo: the shower drain is slow', urgent: true }, { text: 'Demo: two hangers missing', urgent: false }], notes_text: 'Demo: the shower drain is slow\nDemo: two hangers missing',
      sections: [{ name: 'Bedroom', done: 8, total: 8, issues: [] }, { name: 'Bathroom', done: 6, total: 7, issues: [{ text: 'Demo: the shower drain is slow' }] }, { name: 'Kitchen', done: 9, total: 9, issues: [] }] }) };
  };
  const GUEST = { 'demo-stay-1': 'Demo Guest One', 'demo-stay-2': 'Demo Guest Two' };
  const people = (uid) => {
    const g = GUEST[uid]; if (!g) return { ok: false, reason: 'stay_not_found' };
    return { ok: true, guest_id: null, version: 1, booker: { name: g, phone: '0900 000 0001' }, booker_staying: true, people: [
      { companion_id: null, name: g, age_group: 'adult', is_lead: true, phone: '0900 000 0001', face_path: null, has_id: true },
      { companion_id: '00000000-0000-4000-8000-000000000002', name: 'Mia Sample', age_group: 'adult', is_lead: false, phone: null, face_path: null, has_id: false },
      { companion_id: '00000000-0000-4000-8000-000000000003', name: 'Leo Sample', age_group: 'child', is_lead: false, phone: null, face_path: null, has_id: false }] };
  };
  const supRate = { in_force: { effective_from: day(-30), rate: 250, note: 'Demo supplies rate' }, next: null, history: [{ effective_from: day(-30), rate: 250, note: 'Demo supplies rate' }] };
  const answers = {
    staff_pay_history_v1: (a, role) => MGR.includes(role) ? { ok: true, month: String(a.p_month || day(0)).slice(0, 7) + '-01', requests: [reqPaid], open: closed ? [] : [reqOpen] } : { ok: false, reason: 'not_authorized' },
    staff_pay_admin_list_v1: (a, role) => MGR.includes(role) ? { ok: true, requests: (closed ? [] : [reqOpen]).concat([reqPaid]),
      unrequested: [{ payee_user_id: '00000000-0000-4000-8000-000000000101', payee_name: 'Demo Supplies', staff_name: 'Demo Supplies', total: 250, sessions: [{ id: 'demo-s9', date: day(-2), type: 'supplies', base: 250, transport: 0 }], claims: [] }] } : { ok: false, error: 'forbidden' },
    staff_stay_people_v1: (a) => people(a && a.p_stay_uid),
    cleaning_reports_v1: (a) => ({ ok: true, rows: reps[/^(supplies|laundry)$/.test(String(a && a.p_kind)) ? 'supplies' : 'cleaning'] }),
    cleaning_report_v1: (a) => report(a && a.p_id),
  };
  let held;
  Object.defineProperty(window, 'CSDemo', { configurable: true, get() { return held; }, set(v) {
    if (v && typeof v.client === 'function' && !v.__r6gate) {
      const make = v.client;
      v.client = function (role) {
        const c = make.apply(this, arguments), rpc = c && c.rpc;
        if (typeof rpc === 'function') c.rpc = function (name, a) {
          if (Object.prototype.hasOwnProperty.call(answers, name)) return Promise.resolve({ data: answers[name](a || {}, role), error: null });
          if (name === 'admin_pay_rates_v1') return Promise.resolve(rpc.call(this, name, a)).then((r) => (r && r.data && r.data.ok !== false ? { data: Object.assign({}, r.data, { roles: { supplies: supRate } }), error: null } : r));
          return rpc.call(this, name, a);
        };
        return c;
      };
      v.__r6gate = true;
    }
    held = v;
  } });
}

// Screens. kind: 'route' (open the hash), or a tap after the hash: 'zoom', 'who-cleaner', 'who-supplies', 'staytimes'. closed: Today with no pay request.
const S = (name, hash, board, extra) => Object.assign({ name, hash, board, kind: 'route' }, extra || {});
const MGR_SCREENS = [
  S('today', '#home', 'R6Today'), S('today-closed', '#home', 'R6TodayClosed', { closed: true }),
  S('payex', '#payex', 'R6Pay'), S('payex-request', '#payex/q/demo-req-1', 'R6PayItem'),
  S('more', '#more', 'R6More'), S('calendar', '#calendar', 'R6Calendar'),
  S('reports', '#reports', 'R6Reports'), S('report', '#reports/demo-rep-1', 'R6Report'),
  S('report-zoom', '#reports/demo-rep-1', 'R6ReportZoom', { kind: 'zoom' }),
  S('payrates-cleaner', '#payrates', 'R6PayRates (For: Cleaner)', { kind: 'who-cleaner' }), S('payrates-supplies', '#payrates', 'R6PayRates (For: Supplies)', { kind: 'who-supplies' }),
  S('stay-times', '#home', 'R6StayTimes', { kind: 'staytimes' }),
  S('money', '#money', 'R6WMoney'), S('stock', '#stock', 'R6WStock'), S('expenses', '#expenses', 'R6WExpenses'),
];
const PLAN = {
  owner: MGR_SCREENS, admin: MGR_SCREENS,
  finance: [S('today', '#home', 'R6Today (finance)'), S('reports', '#reports', 'R6Reports (finance)'), S('report', '#reports/demo-rep-1', 'R6Report (finance)'),
    S('money', '#money', 'R6WMoney (finance)'), S('expenses', '#expenses', 'R6WExpenses (finance)'), S('payex', '#payex', 'R6Pay (finance)')],
  cleaner: [S('today', '#home', 'no round 6 board: compare with live 3.9.2'), S('calendar', '#calendar', 'no round 6 board: compare with live 3.9.2'), S('stock', '#stock', 'no round 6 board: compare with live 3.9.2'),
    S('reports-lands-today', '#reports', 'must be Today', { mustHome: true }), S('payrates-lands-today', '#payrates', 'must be Today', { mustHome: true })],
  supplies: [S('today', '#home', 'no round 6 board: compare with live 3.9.2'), S('calendar', '#calendar', 'no round 6 board (supplies opens Today here by design)'), S('stock', '#stock', 'no round 6 board: compare with live 3.9.2'),
    S('reports-lands-today', '#reports', 'must be Today', { mustHome: true }), S('payrates-lands-today', '#payrates', 'must be Today', { mustHome: true })],
};
const TABS = { owner: 5, admin: 5, finance: 5, cleaner: 4, supplies: 2 };
const OLD = [/after the next update/i, /not part of the demo/i];
const LAUNDRY_OK = /bring in the laundry before the rain/i;

const b = await core.chromium.launch({ executablePath: exe, headless: true });
const list = [], notes = [], bad = [], missing = [];
let failed = 0;
async function openCtx(role, closed) {
  const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  await ctx.route('**/*', (r) => (r.request().url().startsWith(base) ? r.continue() : r.abort()));
  await ctx.addInitScript(r6Fixtures, { closed: !!closed });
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
  return { hash: location.hash, view: v ? v.id : '', all: document.body.innerText,
    tabs: tb && !tb.hidden ? tb.querySelectorAll('a.tab').length : -1, order,
    footer: (document.body.innerText.match(/v3\.\d+\.\d+/) || [''])[0], text: (v || document.body).innerText.slice(0, 4000) };
});
try {
  for (const role of Object.keys(PLAN)) {
    let cur = null, curClosed = null;
    for (const sc of PLAN[role]) {
      const closed = !!sc.closed;
      if (!cur || curClosed !== closed) { if (cur) { if (cur.errs.length) notes.push(role + ': page errors: ' + [...new Set(cur.errs)].slice(0, 3).join(' | ')); await cur.ctx.close(); } cur = await openCtx(role, closed); curClosed = closed; }
      const page = cur.page;
      const file = join(OUT, role + '-' + sc.name + '.png');
      try {
        await page.goto(base + 'index.html?demo&role=' + role + sc.hash, { waitUntil: 'load', timeout: 30000 });
        await page.waitForSelector('.view.on, section.view.on', { timeout: 20000 });
        await page.waitForTimeout(1800);
        let tapped = true;
        if (sc.kind === 'zoom') {
          const t = page.locator('[data-act="r6r-pic"]').first();
          if (await t.count()) { await t.click({ timeout: 5000 }); tapped = await page.locator('#H_idfull').waitFor({ state: 'visible', timeout: 5000 }).then(() => true, () => false); } else tapped = false;
        } else if (sc.kind === 'who-cleaner' || sc.kind === 'who-supplies') {
          const t = page.locator('[data-act="rate-who"][data-v="' + (sc.kind === 'who-cleaner' ? 'cleaner' : 'supplies') + '"]').first();
          if (await t.count()) { await t.click({ timeout: 5000 }); } else tapped = false;
        } else if (sc.kind === 'staytimes') {
          await page.evaluate(() => { for (const d of document.querySelectorAll('.view.on details')) d.open = true; }); // the Stay times row sits in the guest card's folds
          const t = page.locator('button[data-act="booking-edit"]', { hasText: 'Stay times' }).first();
          if (await t.count()) { const before = await page.locator('[role="dialog"]:visible').count(); await t.click({ timeout: 5000 }); await page.waitForTimeout(2500); tapped = (await page.locator('[role="dialog"]:visible').count()) > before; } else tapped = false;
        }
        if (sc.kind !== 'route') await page.waitForTimeout(800);
        const st = await readPage(page);
        await page.screenshot({ path: file, fullPage: true });
        if (sc.kind === 'zoom') await page.keyboard.press('Escape'); // the viewer has no route of its own: close it, or it covers the next screens' taps
        list.push({ file, board: sc.board });
        if (!tapped) missing.push(role + ' ' + sc.name + ' (' + sc.board + '): the tap did not open it; the PNG shows the screen before the tap. Open it by hand in ?demo&role=' + role + ' and compare.');
        if (OLD.some((re) => re.test(st.text))) notes.push(role + ' ' + sc.name + ': shows an older-server line (the demo cannot reach this screen\'s data)');
        if (sc.name === 'today' && st.footer) notes.push(role + ' footer: ' + st.footer);
        // checks
        const lines = st.all.split('\n');
        const lh = lines.filter((l) => /laundry/i.test(l) && !LAUNDRY_OK.test(l)).slice(0, 3);
        if (lh.length) bad.push(role + ' ' + sc.name + ': shows the word "laundry": ' + lh.map((l) => '"' + l.trim().slice(0, 80) + '"').join(', '));
        const nh = []; for (const re of nameRes) { const l = lines.find((x) => re.test(x)); if (l) nh.push('"' + l.trim().slice(0, 80) + '"'); }
        if (nh.length) bad.push(role + ' ' + sc.name + ': shows a registered person\'s name (names on demo screens are typed into the app): ' + [...new Set(nh)].slice(0, 3).join(', '));
        if (sc.kind === 'route' && st.tabs >= 0 && st.tabs !== TABS[role]) bad.push(role + ' ' + sc.name + ': the tab bar has ' + st.tabs + ' tabs, expected ' + TABS[role]);
        if ((role === 'owner' || role === 'admin') && sc.name.startsWith('today')) {
          if (st.order === 'unit-status-above') bad.push(role + ' ' + sc.name + ': Unit status is above Coming up');
          else if (st.order === 'n/a') notes.push(role + ' ' + sc.name + ': Unit status or Coming up is not on the page, so their order was not checked');
        }
        if (sc.mustHome && st.view !== 'v-home') bad.push(role + ' ' + sc.name + ': ' + sc.hash + ' opened ' + (st.view || 'no view') + ', not Today');
      } catch (e) {
        failed++; notes.push(role + ' ' + sc.name + ': FAILED to load (' + String(e && e.message || e).split('\n')[0].slice(0, 160) + ')');
      }
    }
    if (cur) { if (cur.errs.length) notes.push(role + ': page errors: ' + [...new Set(cur.errs)].slice(0, 3).join(' | ')); await cur.ctx.close(); }
  }
} finally { await b.close(); server.close(); }
const w = Math.max(...list.map((x) => basename(x.file).length), 10);
const txt = ['RENDER GATE Staff 3.9.3 (PR #54 worktree, ?demo, 390x844, round 6 reads answered with made-up rows)', 'Boards: ' + BOARD, 'Folder: ' + OUT, '',
  'Screenshot' + ' '.repeat(w - 8) + 'Board', ...list.map((x) => '  ' + basename(x.file).padEnd(w + 2) + x.board), '',
  'MISSING (open by hand in ?demo and compare):', ...(missing.length ? missing.map((n) => '  ' + n) : ['  none']), '',
  'Notes:', ...(notes.length ? notes.map((n) => '  ' + n) : ['  none']), '',
  'Checks failed (registered names, "laundry", tab count, Unit status above Coming up, staff routes land on Today):', ...(bad.length ? bad.map((n) => '  ' + n) : ['  none'])].join('\n');
writeFileSync(join(OUT, 'RENDER-GATE.txt'), txt + '\n');
console.log(txt);
console.log('RENDER-GATE-RESULT screens=' + list.length + ' failed=' + failed + ' missing=' + missing.length + ' checks_failed=' + bad.length + ' names_checked=' + nameRes.length);
process.exit(failed ? 1 : bad.length ? 3 : 0);
