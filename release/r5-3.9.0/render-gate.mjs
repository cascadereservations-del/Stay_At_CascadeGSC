// render-gate.mjs: the round 5 RENDER GATE for Staff 3.9.0 (release/r5-3.9.0, step 0 of Release-R5.ps1). Reads only.
// A real Chromium (Playwright) opens the Cascade-Staff worktree of PR #47, served from a local port, in ?demo mode as owner, admin,
// cleaner and supplies at 390 x 844 (phone, touch), and saves one full-page PNG per screen for the owner to compare with the round 5
// board (https://claude.ai/artifact/DW5TBVE5ayvXz5zv2pL3Ym). Nothing leaves the machine: the app runs on demo.js (no Supabase
// client, no network, no storage), the service worker is blocked and every request outside the local port is aborted.
//
// demo.js answers the round 5 reads (staff_names_v2, staff_stay_people_v1, cleaning_reports_v1, cleaning_report_v1, and the
// supplies hand-off write) with "not part of the demo", so the app would draw its older-server screens there. The gate therefore
// wraps the demo client and answers those reads with made-up rows (made-up "Demo" and "Sample" names, no photos, no real person). The first pass
// (r5 rows) is the one to compare with the board; screens that still show an older-server line are listed as NOTES.
// The made-up accounts include role 'supplies', one legacy 'laundry' account (the server sends it as supplies; the app must too)
// and one supplies account with no registered name (needs_name).
// CHECKS (a failure stops the release): the rendered text of every cleaner and supplies screen has no word "laundry", and on Today
// every name in Staying now is whole: its box is not overlapped by a Call pill (.R5_call) and its text is not cut (no ellipsis).
//
// Usage: node render-gate.mjs --root <cascade-staff worktree> --out <folder>
// Env:   PW_CORE (path of a playwright-core package) and PW_CHROME (a Chromium, Chrome or Edge executable). Both required.
// Exit:  0 every screen saved and every check passed (notes may still be listed); 1 a screen failed to load or the browser could not
//        start; 2 bad arguments; 3 every screen saved but a CHECK failed (listed under Checks failed).
import http from 'node:http';
import { createRequire } from 'node:module';
import { readFileSync, existsSync, mkdirSync, writeFileSync } from 'node:fs';
import { join, extname, resolve, sep } from 'node:path';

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

const MIME = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.webmanifest': 'application/manifest+json',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.woff2': 'font/woff2', '.svg': 'image/svg+xml', '.ico': 'image/x-icon' };
const server = http.createServer((rq, rs) => {
  const p = decodeURIComponent(rq.url.split('?')[0]);
  const f = join(ROOT, p === '/' ? 'index.html' : p);
  if (!f.startsWith(ROOT) || !existsSync(f) || f === ROOT) { rs.writeHead(404); rs.end(); return; }
  rs.writeHead(200, { 'content-type': MIME[extname(f)] || 'application/octet-stream' }); rs.end(readFileSync(f));
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const base = 'http://127.0.0.1:' + server.address().port + '/';

// The round 5 reads, answered with made-up rows. Runs in the page before any script (addInitScript).
function r5Fixtures() {
  const day = (n, hh, mm) => { const d = new Date(); d.setUTCDate(d.getUTCDate() + n); d.setUTCHours(hh - 8, mm, 0, 0); return d.toISOString(); }; // hh:mm Manila
  const NAMES = { owner: 'Demo Owner', admin: 'Demo Admin', cleaner: 'Demo Cleaner', supplies: 'Rosa Sample' };
  const LEGACY = 'Lina Sample'; // a second supplies account stored with the old role value laundry
  const GUEST = { 'demo-stay-1': 'Demo Guest One', 'demo-stay-2': 'Demo Guest Two' };
  const reps = {
    cleaning: [
      { id: 'demo-rep-1', kind: 'cleaning', stay_uid: 'demo-stay-0', guest_first: 'Demo', submitted_at: day(-1, 13, 5), by_name: NAMES.cleaner, issues: 1, reviewed_at: null, reviewed_by_name: null, next_stay_uid: 'demo-stay-1', next_guest_first: 'Demo Guest One' },
      { id: 'demo-rep-2', kind: 'cleaning', stay_uid: 'demo-stay-x', guest_first: 'Demo', submitted_at: day(-9, 12, 40), by_name: NAMES.cleaner, issues: 0, reviewed_at: day(-9, 18, 0), reviewed_by_name: NAMES.admin, next_stay_uid: 'demo-stay-0', next_guest_first: 'Demo Guest Zero' },
    ],
    supplies: [
      { id: 'demo-lr-1', kind: 'supplies', stay_uid: 'demo-stay-1', guest_first: 'Demo Guest One', submitted_at: day(-1, 16, 20), by_name: NAMES.supplies, issues: 0, reviewed_at: null, reviewed_by_name: null, next_stay_uid: 'demo-stay-1', next_guest_first: 'Demo Guest One' },
      { id: 'demo-lr-2', kind: 'supplies', stay_uid: 'demo-stay-0', guest_first: 'Demo', submitted_at: day(-8, 15, 10), by_name: null, issues: 0, reviewed_at: null, reviewed_by_name: null, next_stay_uid: 'demo-stay-1', next_guest_first: 'Demo Guest One' },
    ],
  };
  const report = (id) => {
    const row = reps.cleaning.concat(reps.supplies).find((r) => r.id === id);
    if (!row) return { ok: false, reason: 'report_not_found' };
    if (row.kind === 'supplies') return { ok: true, report: Object.assign({}, row, { sections: [], photos: [], meters: null, email_sent_at: null,
      items: [{ name: 'Bath towels', qty: 4 }, { name: 'Bed sheets', qty: 2 }, { name: 'Pillow cases', qty: 4, short: true }] }) };
    return { ok: true, report: Object.assign({}, row, { photos: [], email_sent_at: null, email_archived: false, meters: { power: 1234.5, water: 321.2 },
      sections: [{ name: 'Bedroom', done: 8, total: 8, issues: [] }, { name: 'Bathroom', done: 6, total: 7, issues: [{ text: 'Demo: the shower drain is slow' }] }, { name: 'Kitchen', done: 9, total: 9, issues: [] }] }) };
  };
  const people = (uid) => {
    const g = GUEST[uid]; if (!g) return { ok: false, reason: 'stay_not_found' };
    return { ok: true, guest_id: null, booker: { name: g, phone: '0900 000 0001' }, booker_staying: true, people: [
      { companion_id: null, name: g, age_group: 'adult', is_lead: true, phone: '0900 000 0001', face_path: null, has_id: true },
      { companion_id: '00000000-0000-4000-8000-000000000002', name: 'Mia Sample', age_group: 'adult', is_lead: false, phone: null, face_path: null, has_id: false },
      { companion_id: '00000000-0000-4000-8000-000000000003', name: 'Leo Sample', age_group: 'child', is_lead: false, phone: null, face_path: null, has_id: false }] };
  };
  // staff_names_v2 as the server sends it: people[] {user_id, role, display_name, needs_name}; by_role lists registered names only,
  // with laundry = the same list as supplies. One person row keeps the old value laundry and one supplies account has no name.
  const sup = [NAMES.supplies, LEGACY];
  const byRole = { owner: [NAMES.owner], admin: [NAMES.admin], finance: [], inspector: [], cleaner: [NAMES.cleaner], supplies: sup, maintenance: [], laundry: sup };
  const ppl = Object.keys(NAMES).map((r, i) => ({ user_id: '00000000-0000-4000-8000-00000000010' + i, role: r, display_name: NAMES[r], needs_name: false }))
    .concat([{ user_id: '00000000-0000-4000-8000-000000000108', role: 'laundry', display_name: LEGACY, needs_name: false },
             { user_id: '00000000-0000-4000-8000-000000000109', role: 'supplies', display_name: null, needs_name: true }]);
  const answers = {
    staff_names_v2: () => ({ ok: true, people: ppl, by_role: byRole }),
    staff_stay_people_v1: (a) => people(a && a.p_stay_uid),
    cleaning_reports_v1: (a) => ({ ok: true, rows: reps[/^(supplies|laundry)$/.test(String(a && a.p_kind)) ? 'supplies' : 'cleaning'] }),
    cleaning_report_v1: (a) => report(a && a.p_id),
  };
  let held;
  Object.defineProperty(window, 'CSDemo', { configurable: true, get() { return held; }, set(v) {
    if (v && typeof v.client === 'function' && !v.__r5gate) {
      const make = v.client;
      v.client = function () {
        const c = make.apply(this, arguments), rpc = c && c.rpc;
        if (typeof rpc === 'function') c.rpc = function (name, a) { return Object.prototype.hasOwnProperty.call(answers, name) ? Promise.resolve({ data: answers[name](a || {}), error: null }) : rpc.call(this, name, a); };
        return c;
      };
      v.__r5gate = true;
    }
    held = v;
  } });
}

const ROLES = ['owner', 'admin', 'cleaner', 'supplies'];
const STAFF = ['cleaner', 'supplies']; // their screens must not say "laundry", and their Today must draw Staying now
const SCREENS = [
  ['today', '#home'], ['more', '#more'], ['calendar', '#calendar'], ['who-is-staying', '#stay/demo-stay-1'],
  ['reports', '#reports'], ['report-cleaning', '#reports/demo-rep-1'],
];
const OLD = [/after the next update/i, /not part of the demo/i];
const b = await core.chromium.launch({ executablePath: exe, headless: true });
const list = [], notes = [], bad = [];
let failed = 0;
try {
  for (const role of ROLES) {
    const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
    await ctx.route('**/*', (r) => (r.request().url().startsWith(base) ? r.continue() : r.abort()));
    await ctx.addInitScript(r5Fixtures);
    const page = await ctx.newPage();
    const errs = []; page.on('pageerror', (e) => errs.push(String(e && e.message || e).slice(0, 160)));
    for (const [name, hash] of SCREENS) {
      const file = join(OUT, role + '-' + name + '.png');
      try {
        await page.goto(base + 'index.html?demo&role=' + role + hash, { waitUntil: 'load', timeout: 30000 });
        await page.waitForSelector('.view.on, section.view.on', { timeout: 20000 });
        await page.waitForTimeout(1500);
        const st = await page.evaluate(() => {
          // every name in Staying now: its box must not meet a Call pill's box, and its text must not be cut (ellipsis or clipped)
          const cut = [];
          let rows = 0;
          for (const sec of document.querySelectorAll('.view.on section[aria-label="Staying now"]')) {
            for (const row of sec.querySelectorAll('.R5_p')) {
              const nb = row.querySelector('b'); if (!nb) continue;
              rows++;
              const n = nb.getBoundingClientRect(), nm = nb.innerText.trim();
              for (const c of row.querySelectorAll('.R5_call')) {
                const k = c.getBoundingClientRect();
                if (n.left < k.right && k.left < n.right && n.top < k.bottom && k.top < n.bottom) cut.push(nm + ': overlapped by the Call pill');
              }
              for (const el of [nb, nb.querySelector('a'), nb.parentElement]) {
                if (el && el.scrollWidth > el.clientWidth + 1 && getComputedStyle(el).overflow !== 'visible') { cut.push(nm + ': text cut (' + el.tagName.toLowerCase() + ' ' + el.scrollWidth + ' > ' + el.clientWidth + ')'); break; }
              }
            }
          }
          return { hash: location.hash, text: (document.querySelector('.view.on') || document.body).innerText.slice(0, 4000),
            all: document.body.innerText, rows, cut, footer: (document.body.innerText.match(/v3\.\d+\.\d+/) || [''])[0] };
        });
        await page.screenshot({ path: file, fullPage: true });
        const where = st.hash === hash ? '' : ' (opened ' + (st.hash || '#home') + ', not ' + hash + ')';
        list.push(file + where);
        if (where) notes.push(role + ' ' + name + ': the route led to ' + (st.hash || '#home') + ' (expected for a role that may not open ' + hash + ')');
        if (OLD.some((re) => re.test(st.text))) notes.push(role + ' ' + name + ': shows an older-server line (demo cannot reach this screen\'s round 5 data)');
        if (name === 'today' && st.footer) notes.push(role + ' footer: ' + st.footer);
        if (STAFF.includes(role)) {
          const hits = st.all.split('\n').filter((l) => /laundry/i.test(l)).slice(0, 3);
          if (hits.length) bad.push(role + ' ' + name + ': shows the word "laundry": ' + hits.map((l) => '"' + l.trim().slice(0, 80) + '"').join(', '));
          if (name === 'today' && !st.rows) bad.push(role + ' today: Staying now drew no person row (expected Demo Guest One and two companions)');
        }
        if (name === 'today') for (const c of st.cut) bad.push(role + ' today, Staying now: ' + c);
      } catch (e) {
        failed++; notes.push(role + ' ' + name + ': FAILED to load (' + String(e && e.message || e).split('\n')[0].slice(0, 160) + ')');
      }
    }
    if (errs.length) notes.push(role + ': page errors: ' + [...new Set(errs)].slice(0, 3).join(' | '));
    await ctx.close();
  }
} finally { await b.close(); server.close(); }
const txt = ['RENDER GATE Staff 3.9.0 (PR #47 worktree, ?demo, 390x844, round 5 reads answered with made-up rows)', 'Board: https://claude.ai/artifact/DW5TBVE5ayvXz5zv2pL3Ym', '',
  'Screenshots:', ...list.map((l) => '  ' + l), '', 'Notes:', ...(notes.length ? notes.map((n) => '  ' + n) : ['  none']), '',
  'Checks failed (no "laundry" on cleaner and supplies screens; Staying now names whole):', ...(bad.length ? bad.map((n) => '  ' + n) : ['  none'])].join('\n');
writeFileSync(join(OUT, 'RENDER-GATE.txt'), txt + '\n');
console.log(txt);
console.log('RENDER-GATE-RESULT screens=' + list.length + ' failed=' + failed + ' checks_failed=' + bad.length);
process.exit(failed ? 1 : bad.length ? 3 : 0);
