import { test, expect } from '@playwright/test';
import { mkdirSync } from 'node:fs';

/* Layout check: the approved design must sit right at every common screen size.
   It checks placement only and never restyles anything. Each failure names the size and the element in plain words.
   A picture of the first screen and of the whole page is saved per size in layout-check/ (git-ignored).
   Run: npm run check:layout. Every non-GET request is aborted at the route, so nothing is sent. */

const SIZES = [
  { w: 360, h: 640, kind: 'phone' }, { w: 360, h: 740, kind: 'phone' }, { w: 390, h: 844, kind: 'phone' }, { w: 412, h: 915, kind: 'phone' },
  { w: 768, h: 1024, kind: 'tablet' }, { w: 1024, h: 768, kind: 'laptop' }, { w: 1366, h: 768, kind: 'laptop' }, { w: 1920, h: 1080, kind: 'desktop' },
];
/* Placement problems fail the check. Text size and tap size are reported as notes, because the approved
   design uses small spaced capitals on purpose; only the Reserve button has a hard tap floor. */
const MIN_TEXT_PX = 12;   /* text under this is listed as a note */
const MIN_TAP_PX = 44;    /* Reserve button must be at least this; other targets under 48 are listed as notes */
const OUT = 'layout-check';

test.beforeEach(async ({ page }) => {
  await page.route('**/*', (route) => (route.request().method() !== 'GET' ? route.abort() : route.fallback()));
  await page.route('**/*.supabase.co/**', (route) => (route.request().method() !== 'GET' ? route.abort() : route.fulfill({ status: 200, contentType: 'application/json', body: '[]' })));
});

for (const sz of SIZES) {
  test(`layout at ${sz.w}x${sz.h} (${sz.kind})`, async ({ page }, info) => {
    test.skip(info.project.name !== 'desktop', 'sizes are set per test, so one project is enough');
    const errors = []; page.on('pageerror', (e) => errors.push(String(e)));
    await page.emulateMedia({ reducedMotion: 'reduce' });   /* measure where things settle, not mid-animation */
    await page.setViewportSize({ width: sz.w, height: sz.h });
    await page.goto('/?theme-time=midday', { waitUntil: 'load' });
    await page.evaluate(() => document.fonts.ready);
    await page.waitForTimeout(300);

    const r = await page.evaluate(({ MIN_TEXT_PX, MIN_TAP_PX }) => {
      const H = innerHeight, W = document.documentElement.clientWidth, out = { fail: [], note: [] };
      const vis = (e) => { if (!e) return false; const b = e.getBoundingClientRect(), cs = getComputedStyle(e); return b.width > 0 && b.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none' && Number(cs.opacity) > 0.05; };
      const box = (e) => e.getBoundingClientRect();
      const lines = (e) => { const rg = document.createRange(); rg.selectNodeContents(e); return new Set([...rg.getClientRects()].filter((x) => x.width > 1).map((x) => Math.round(x.top / 4))).size; };
      const px = (n) => Math.round(n) + 'px';

      // 1. Nothing scrolls sideways
      const sw = document.documentElement.scrollWidth;
      if (sw > W + 1) {
        const wide = [...document.body.querySelectorAll('*')].filter((e) => vis(e) && box(e).right > W + 1 && getComputedStyle(e).position !== 'fixed').slice(0, 3)
          .map((e) => (e.id ? '#' + e.id : e.className && typeof e.className === 'string' ? '.' + e.className.trim().split(/\s+/)[0] : e.tagName.toLowerCase()));
        out.fail.push(`the page scrolls sideways by ${px(sw - W)} (widest: ${wide.join(', ') || 'unknown'})`);
      }

      // 2. First screen: wordmark, Book direct, eyebrow, headline, attribution, booking card, Reserve button
      const parts = [
        ['wordmark', '.site-header .site-logo'], ['"Book direct" link', '.site-header .header-cta'], ['eyebrow', '#hero .gs-eb--hero'],
        ['headline', '#hero .hero-title'], ['attribution', '#hero .gs-attrib'], ['booking card', '#heroBookBar'], ['"Reserve your stay" button', '#qbwSubmit'],
      ].map(([name, sel]) => ({ name, sel, el: document.querySelector(sel) }));
      const must = new Set(['headline', 'booking card', '"Reserve your stay" button']);   /* the rest may be hidden by design at some sizes */
      for (const p of parts) if (!vis(p.el) && must.has(p.name)) out.fail.push(`${p.name} (${p.sel}) is missing or hidden`);
      const got = parts.filter((p) => vis(p.el));
      for (const p of got) {
        const b = box(p.el);
        if (b.top < -1 || b.bottom > H + 1) out.fail.push(`${p.name} is not fully in the first screen (top ${px(b.top)}, bottom ${px(b.bottom)}, screen ${H}px)`);
        if (b.left < -1 || b.right > W + 1) out.fail.push(`${p.name} runs off the side of the screen (left ${px(b.left)}, right ${px(b.right)})`);
      }
      // 3. No overlaps among them (the card's own button is inside the card, so that pair is skipped)
      for (let i = 0; i < got.length; i++) for (let j = i + 1; j < got.length; j++) {
        const a = got[i], c = got[j]; if (a.el.contains(c.el) || c.el.contains(a.el)) continue;
        const x = box(a.el), y = box(c.el), ox = Math.min(x.right, y.right) - Math.max(x.left, y.left), oy = Math.min(x.bottom, y.bottom) - Math.max(x.top, y.top);
        if (ox > 1 && oy > 1) out.fail.push(`${a.name} overlaps ${c.name} by ${px(oy)} vertically`);
      }
      // floating bars and buttons must not cover the first-screen parts
      for (const [name, sel] of [['sticky "Book direct" bar', '#stickyBookCta'], ['chat button', '#conciergeTrigger']]) {
        const f = document.querySelector(sel); if (!vis(f)) continue;
        for (const p of got) { const x = box(f), y = box(p.el); if (Math.min(x.right, y.right) - Math.max(x.left, y.left) > 1 && Math.min(x.bottom, y.bottom) - Math.max(x.top, y.top) > 1) out.fail.push(`${name} covers the ${p.name} on the first screen`); }
      }
      // 4. Headline is not clipped and reads in order above the card
      const h1 = document.querySelector('#hero .hero-title');
      if (vis(h1)) {
        if (h1.scrollWidth > h1.clientWidth + 1) out.fail.push(`headline is cut off on the right (${h1.scrollWidth - h1.clientWidth}px hidden)`);
        for (let a = h1.parentElement; a && a !== document.body; a = a.parentElement) {
          const cs = getComputedStyle(a); if (cs.overflow === 'visible' && cs.overflowY === 'visible') continue;
          const ab = box(a), hb = box(h1); if (hb.top < ab.top - 1 || hb.bottom > ab.bottom + 1) { out.fail.push('headline is clipped by its container'); break; }
        }
        const n = lines(h1); if (n > 4) out.note.push(`headline runs to ${n} lines`);
      }

      // 5. Buttons and button-like links keep their label on one line (whole page, visible ones)
      const btns = [...document.querySelectorAll('button, [role="button"], a.gs-cta, a[class*="btn"], a[class*="cta"], .header-cta')]
        .filter((e) => vis(e) && (e.textContent || '').trim().length > 0 && (e.textContent || '').trim().length <= 40 && !e.closest('[hidden], dialog:not([open])'));
      const seen = new Set();
      const stacked = (e) => { const cs = getComputedStyle(e); if (cs.display.includes('flex') && cs.flexDirection.startsWith('column')) return true;
        return [...e.querySelectorAll('*')].some((c) => /^(block|flex|grid|list-item|table)$/.test(getComputedStyle(c).display)); };
      for (const b of btns) {
        if (stacked(b)) continue;   /* label and value on two rows by design, e.g. the date buttons */
        const label = (b.getAttribute('aria-label') || b.textContent).trim().replace(/\s+/g, ' ').slice(0, 40);
        const n = lines(b); if (n > 1 && !seen.has(label)) { seen.add(label); out.fail.push(`button "${label}" wraps to ${n} lines`); }
      }

      // 6. Tap targets in the first screen
      const taps = [...document.querySelectorAll('#hero a, #hero button, .site-header a, .site-header button')].filter((e) => vis(e) && box(e).top < H);
      for (const t of taps) {
        const b = box(t), label = (t.getAttribute('aria-label') || t.textContent).trim().replace(/\s+/g, ' ').slice(0, 40), small = Math.min(b.width, b.height);
        if (small < MIN_TAP_PX - 0.5 && t.id === 'qbwSubmit') out.fail.push(`"Reserve your stay" button is ${px(b.width)} x ${px(b.height)}, under ${MIN_TAP_PX}px`);
        else if (small < 47.5) out.note.push(`tap target "${label}" is ${px(b.width)} x ${px(b.height)} (aim is 48px)`);
      }

      // 7. Text size floor (visible text only, whole page)
      const tiny = new Map();
      const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      for (let t = walk.nextNode(); t; t = walk.nextNode()) {
        if (!t.textContent.trim() || !vis(t.parentElement) || t.parentElement.closest('[hidden], [aria-hidden="true"], script, style, noscript, .sr, .sr-only, .visually-hidden')) continue;
        const fs = parseFloat(getComputedStyle(t.parentElement).fontSize);
        if (fs < MIN_TEXT_PX - 0.25) { const k = t.textContent.trim().slice(0, 30); if (!tiny.has(k)) tiny.set(k, fs); }
      }
      for (const [k, fs] of [...tiny].slice(0, 8)) out.note.push(`text "${k}" is ${fs}px, under ${MIN_TEXT_PX}px`);
      return out;
    }, { MIN_TEXT_PX, MIN_TAP_PX });

    mkdirSync(OUT, { recursive: true });
    await page.screenshot({ path: `${OUT}/${sz.w}x${sz.h}-first-screen.png` });
    await page.screenshot({ path: `${OUT}/${sz.w}x${sz.h}-full-page.png`, fullPage: true });
    // CI can print the short-phone first screen into the log, for reviews that can't open CI downloads
    if (process.env.LAYOUT_SHOT_LOG && sz.h < 800) {
      const b64 = (await page.screenshot({ type: 'jpeg', quality: 60 })).toString('base64');
      console.log(`SHOT-BEGIN ${sz.w}x${sz.h}`);
      for (let i = 0; i < b64.length; i += 2000) console.log('SHOT ' + b64.slice(i, i + 2000));
      console.log('SHOT-END');
    }
    // Where each part sits, so a failure can be fixed from the log alone
    const where = await page.evaluate(() => {
      const sel = { header: '.site-header', eyebrow: '#hero .gs-eb--hero', headline: '#hero .hero-title', attribution: '#hero .gs-attrib',
        card: '#heroBookBar', cardTitle: '#heroBookBar .hero-bk-eyebrow', dates: '#heroBookBar .hero-bk-fields', button: '#qbwSubmit', cardNote: '#heroBookBar .gs-dock-sub' };
      const out = [];
      for (const [k, q] of Object.entries(sel)) {
        const el = document.querySelector(q);
        if (!el) { out.push(`${k}: missing`); continue; }
        const b = el.getBoundingClientRect();
        out.push(`${k}: top ${Math.round(b.top)}, bottom ${Math.round(b.bottom)}, height ${Math.round(b.height)}`);
      }
      const hero = document.getElementById('hero');
      if (hero) {
        const cs = getComputedStyle(hero);
        out.push(`hero box: height ${Math.round(hero.getBoundingClientRect().height)}, css height ${cs.height}, min-height ${cs.minHeight}, rows ${cs.gridTemplateRows}, padding ${cs.paddingTop} / ${cs.paddingBottom}`);
        for (const c of hero.children) {
          const cc = getComputedStyle(c);
          if (cc.display === 'none' || cc.position === 'absolute' || cc.position === 'fixed') continue;
          out.push(`in-flow child ${c.tagName.toLowerCase()}.${[...c.classList].join('.')}: height ${Math.round(c.getBoundingClientRect().height)}, row ${cc.gridRowStart}`);
        }
      }
      return out;
    });
    console.log(`positions at ${sz.w}x${sz.h}:\n  ` + where.join('\n  '));
    if (r.note.length) console.log(`notes at ${sz.w}x${sz.h}:\n  ` + r.note.join('\n  '));
    if (r.note.length) info.annotations.push({ type: 'note', description: `${sz.w}x${sz.h}: ` + r.note.join('; ') });
    if (errors.length) r.fail.push('page error: ' + errors[0]);
    expect(r.fail, `\nLayout problems at ${sz.w}x${sz.h} (${sz.kind}):\n- ` + r.fail.join('\n- ') + '\n').toEqual([]);
  });
}
