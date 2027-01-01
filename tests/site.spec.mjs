import { test, expect } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';

/* The one-photo-per-tab booking site (23 Dec 2026). Every server call is answered here; nothing reaches the live system. */
const DAY = 864e5, now = () => new Date(Date.now() + 288e5), iso = (n) => new Date(now().getTime() + n * DAY).toISOString().slice(0, 10);
const TIERS = [[2, 5], [5, 10], [7, 15], [14, 20], [28, 25]];
const MON = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const PNG = { name: 'my receipt.png', mimeType: 'image/png', buffer: Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64') };
const TOKEN = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/stay.html#t=' + 'A'.repeat(43);

async function open(page, o = {}) {
  const net = { book: [], receipt: [], failBook: o.failBook || [], failReceipt: o.failReceipt || 0, quoteFails: o.quoteFails || 0, calFails: o.calFails || 0, errors: [] };
  page.on('pageerror', (e) => net.errors.push(String(e)));
  await page.route(/supabase\.co|fonts\.g/, async (route) => {
    const u = route.request().url(), json = (b, status = 200) => route.fulfill({ status, contentType: 'application/json', headers: { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*' }, body: JSON.stringify(b) });
    if (route.request().method() === 'OPTIONS') return json({});
    if (/availability/.test(u)) return net.calFails > 0 && net.calFails-- ? json({ error: 'x' }, 500) : json(o.blocked || [{ checkin_date: iso(20), checkout_date: iso(23) }]);
    if (/rate-card$/.test(u)) return o.noRate ? json({ error: 'x' }, 500) : json({ card: { base: 1780, tiers: [] }, security_deposit: 800 });
    if (/rate-card/.test(u)) {
      if (net.quoteFails > 0) { net.quoteFails--; return json({ error: 'x' }, 500); }
      const q = new URL(u).searchParams, n = Math.round((Date.parse(q.get('checkout')) - Date.parse(q.get('checkin'))) / DAY), pct = Math.max(0, ...TIERS.filter((t) => n >= t[0]).map((t) => t[1])), rate = Math.round(1780 * (1 - pct / 100));
      return json({ card: { tiers: TIERS.map(([min_nights, p]) => ({ min_nights, pct: p })) }, offers: o.offers || [], security_deposit: o.deposit || 800, long_stay: n >= 28, quote: { total: rate * n, tier_rate: rate, tier_pct: pct, promo_nights: 0, auto_nights: o.auto || 0 } });
    }
    if (/submit-booking/.test(u)) {
      const body = route.request().postDataJSON(); net.book.push(body);
      const f = net.failBook.shift(); if (f === 'net') return route.abort(); if (f) return json({ error: f }, 409);
      return json({ ok: true, inquiry_id: '7c41a9e2-0000-4000-8000-000000000000', ref: 'DIR-7C41A9E2', hold: !!body.hold, hold_expires_at: body.hold ? new Date(Date.now() + DAY).toISOString() : null, receipt_upload_token: 'tok', status_url: TOKEN });
    }
    if (/upload-booking-receipt/.test(u)) { net.receipt.push(route.request().headers()); if (net.failReceipt > 0) { net.failReceipt--; return route.abort(); } return json({ ok: true }); }
    if (/airbnb_price/.test(u)) return json(o.airbnb ? [{ value: o.airbnb }] : []);
    if (/app_settings/.test(u)) return json(o.rating ? [{ value: o.rating }] : []);
    return route.abort();
  });
  await page.goto(o.url || '/'); await page.waitForFunction(() => document.documentElement.classList.contains('on'));
  return net;
}
const cta = (page) => page.locator('.card .cta:visible').last();
async function pick(page, n) {
  const d = iso(n);
  for (let i = 0; i < 14; i++) { const [m, y] = (await page.locator('.card h2').innerText()).split(' '), left = (+d.slice(0, 4) - +y) * 12 + +d.slice(5, 7) - 1 - MON.indexOf(m); if (!left) break; await page.getByLabel(left > 0 ? 'Next month' : 'Previous month').click(); } // at a month end the calendar opens on the next month
  await page.locator('.day:not([disabled])', { hasText: new RegExp('^' + +d.slice(8) + '$') }).click();
}
async function toPay(page, a, b) {
  await page.goto('/#reserve'); await expect(page.locator('.card .grid')).toBeVisible();
  await pick(page, a); await pick(page, b); await expect(cta(page)).toHaveText('Continue with these dates'); await cta(page).click();
  await page.fill('#nm', 'Ana Cruz'); await page.fill('#ph', '0917 123 4567'); await page.fill('#em', 'ana@example.com'); await cta(page).click();
  await expect(page.getByRole('heading', { name: 'One last step, then rest.' })).toBeVisible();
}
const receipt = async (page) => { await page.setInputFiles('#rcf', PNG); await expect(page.getByRole('heading', { name: 'All set to send?' })).toBeVisible(); await cta(page).click(); };

test.describe('booking', () => {
  test('a promotion is named under the total without an amount, Automatic nights show no nightly rate, and the deposit follows the settings', async ({ page }) => {
    await open(page, { offers: ['Stay 7, pay 6'], auto: 2, deposit: 1000 }); await page.goto('/#reserve'); await expect(page.locator('.card .grid')).toBeVisible(); await expect(page.locator('.ofr')).toHaveCount(0);
    await pick(page, 11); await pick(page, 18); await expect(page.locator('.ofr')).toHaveText('Stay 7, pay 6 is on. Your host confirms it after you book.'); await expect(page.locator('.ofr')).not.toContainText('₱');
    await cta(page).click(); await expect(page.locator('.card')).toContainText('₱1,000'); await expect(page.locator('.card')).not.toContainText('₱800'); await expect(page.locator('.card .ln.top').first()).toContainText('7 nights'); await expect(page.locator('.card .ln.top').first()).not.toContainText('×');
  });
  test('five days or more ahead: the dates are saved when the guest goes to pay, then one receipt, one booking', async ({ page }) => {
    const net = await open(page); await toPay(page, 11, 14);
    await expect(page.locator('.amt strong')).toHaveText('₱5,073'); await expect(page.locator('.amt p')).toHaveText('8% less than about ₱5,520 on Airbnb'); await expect(page.locator('.amt p')).not.toContainText('You save about');
    await expect(page.locator('.sure')).toContainText('Dates often fill early.'); expect(net.book).toHaveLength(0);
    await cta(page).click(); await expect(page.locator('.qp')).toBeVisible();
    expect(net.book).toHaveLength(1);
    expect(net.book[0]).toMatchObject({ guest_name: 'Ana Cruz', guest_phone: '+63 917 123 4567', guest_email: 'ana@example.com', checkin_date: iso(11), checkout_date: iso(14), pax: 2, total_amount: 5073, deposit_amount: 5073, pay_full: true, contact_type: 'phone', hold: true });
    await receipt(page); await expect(page.getByText('Maraming salamat po.')).toBeVisible();
    await expect(page.locator('.tik')).toContainText('Booking 7C41A9E2'); await expect(page.locator('.tik')).toContainText('₱5,073 sent');
    expect(net.book).toHaveLength(1); expect(net.receipt).toHaveLength(1);
    expect(net.receipt[0].authorization).toBe('Bearer tok'); expect(net.receipt[0]['x-receipt-filename']).toBe('my_receipt.png');
    await expect(page.getByRole('link', { name: 'View your booking' })).toHaveAttribute('href', TOKEN); await expect(page.locator('.thx .nx')).toHaveCount(0);
    const hello = await page.getByRole('link', { name: 'Say hello on Messenger' }).getAttribute('href');
    expect(hello).toContain('https://www.messenger.com/t/699640026568720?text='); expect(decodeURIComponent(hello)).toContain('DIR-7C41A9E2');
    expect(net.errors).toEqual([]);
  });

  test('closer than five days: nothing is sent until the receipt is', async ({ page }) => {
    const net = await open(page); await toPay(page, 2, 4); await cta(page).click(); await expect(page.locator('.qp')).toBeVisible();
    expect(net.book).toHaveLength(0); await receipt(page); await expect(page.getByText('Maraming salamat po.')).toBeVisible();
    expect(net.book).toHaveLength(1); expect(net.book[0].hold).toBeUndefined(); expect(net.receipt).toHaveLength(1);
  });

  test('the deposit: included for a check-in today or tomorrow, a choice from two days out', async ({ page }) => {
    await open(page); await toPay(page, 1, 2);
    await expect(page.locator('.sw')).toHaveCount(0); await expect(page.locator('.amt strong')).toHaveText('₱2,580'); await expect(page.locator('.card')).toContainText('Includes your ₱800 deposit');
    await page.evaluate(() => sessionStorage.clear()); await page.reload(); await toPay(page, 11, 14);
    await expect(page.locator('.sw')).toHaveAttribute('aria-checked', 'false'); await page.locator('.sw').click();
    await expect(page.locator('.amt strong')).toHaveText('₱5,873'); await expect(page.locator('.amt p')).toContainText('Stay ₱5,073, about ₱5,520 on Airbnb');
  });

  test('the Airbnb price saved in the Staff app replaces the typed one; a broken or older one does not', async ({ page }) => {
    const amt = async (airbnb) => { await page.unrouteAll(); await open(page, { airbnb }); await page.evaluate(() => sessionStorage.clear()); await page.reload(); await toPay(page, 11, 14); return page.locator('.amt p'); };
    await expect(await amt({ night: 2000, seen: iso(0) })).toContainText('about ₱6,000 on Airbnb');
    await expect(await amt({ night: 'x', seen: 'y' })).toContainText('about ₱5,520 on Airbnb'); await expect(await amt({ night: 2000, seen: '2026-11-01' })).toContainText('about ₱5,520 on Airbnb');
  });

  test('with the deposit and a companion, the booking carries both in its note and still totals the stay alone', async ({ page }) => {
    const net = await open(page); await toPay(page, 11, 14); await page.locator('.bk:visible').click(); await expect(page.getByRole('button', { name: 'Add your companion’s name' })).not.toContainText('Optional'); await page.getByText('Add your companion’s name').click(); await page.fill('#mate0', 'Ben Cruz'); await cta(page).click();
    await page.locator('.sw').click(); await page.getByRole('radio', { name: 'UnionBank' }).click(); await expect(cta(page)).toHaveText('Pay ₱5,873 with UnionBank'); await cta(page).click(); await expect(page.locator('.qp')).toBeVisible();
    expect(net.book[0].notes).toBe('With: Ben Cruz. Paying by bank transfer. ₱800 refundable deposit sent together'); expect(net.book[0]).toMatchObject({ total_amount: 5073, companions: ['Ben Cruz'], deposit_included: true });
  });

  test('a request for the host goes first in the booking note, and stays optional', async ({ page }) => {
    const net = await open(page); await toPay(page, 11, 14); await page.locator('.bk:visible').click(); await expect(page.locator('#rq')).toHaveCount(0);
    await expect(page.getByRole('button', { name: /Anything we should prepare/ })).not.toContainText('Optional'); await page.getByRole('button', { name: /Anything we should prepare/ }).click(); await page.fill('#rq', 'An extra bed, please'); await cta(page).click(); await cta(page).click(); await expect(page.locator('.qp')).toBeVisible();
    expect(net.book[0].notes).toBe('Please prepare: An extra bed, please. Paying by GCash');
  });

  test('when the calendar skips to next month, it says why; a held booking shows until when', async ({ page }) => {
    const end = new Date(Date.UTC(now().getUTCFullYear(), now().getUTCMonth() + 1, 1)), left = Math.round((end - now()) / DAY) + 1;
    await open(page, { blocked: [{ checkin_date: iso(0), checkout_date: iso(left) }] }); await page.goto('/#reserve'); await expect(page.locator('.card .grid')).toBeVisible();
    await expect(page.locator('.card')).toContainText('Only a few nights are left in ' + MON[now().getUTCMonth()] + ', so we opened ' + MON[end.getUTCMonth()] + '.');
    await page.unrouteAll(); await open(page); await page.evaluate(() => sessionStorage.clear()); await page.reload(); await toPay(page, 11, 14); await cta(page).click();
    await expect(page.locator('.card .desk.p')).toContainText(/Held until \w{3} \w{3} \d+, \d+:\d\d\u00a0(AM|PM)\./);
  });

  test('a dropped connection never makes a second booking', async ({ page }) => {
    const net = await open(page, { failReceipt: 1 }); await toPay(page, 2, 4); await cta(page).click(); await receipt(page);
    await expect(page.getByRole('alert')).toContainText('Your receipt is still here'); await cta(page).click(); await expect(page.getByText('Maraming salamat po.')).toBeVisible();
    expect(net.book).toHaveLength(1); expect(net.receipt).toHaveLength(2);
  });

  test('a double tap on Pay sends one request; a dropped one can be tried again', async ({ page }) => {
    const net = await open(page, { failBook: ['net'] }); await toPay(page, 11, 14); await cta(page).dblclick();
    await expect(page.getByRole('alert')).toContainText('Nothing was charged'); expect(net.book).toHaveLength(1);
    await cta(page).click(); await expect(page.locator('.qp')).toBeVisible(); expect(net.book).toHaveLength(2);
  });

  test('dates taken by someone else go back to the calendar and say so', async ({ page }) => {
    await open(page, { failBook: ['dates_unavailable'] }); await toPay(page, 11, 14); await cta(page).click();
    await expect(page.locator('.card .grid')).toBeVisible(); await expect(page.locator('.card')).toContainText('Those dates have just been taken');
  });

  test('leaving to pay and coming back: the same screen, the same booking', async ({ page }) => {
    const net = await open(page); await toPay(page, 11, 14); await cta(page).click(); await expect(page.locator('.qp')).toBeVisible();
    await page.reload(); await expect(page.locator('.card').getByRole('heading', { name: 'Welcome back.' })).toBeVisible(); await expect(page.locator('.qp')).toContainText('₱5,073');
    await page.evaluate(() => sessionStorage.clear()); await page.goto('/'); await expect(page.locator('.card').getByRole('heading', { name: 'Welcome back.' })).toBeVisible();
    await receipt(page); await expect(page.getByText('Maraming salamat po.')).toBeVisible(); expect(net.book).toHaveLength(1); expect(net.receipt).toHaveLength(1);
  });

  test('the phone Back button goes one step back and keeps what was typed', async ({ page }) => {
    await open(page); await toPay(page, 11, 14); await page.goBack(); await expect(page.locator('#nm')).toHaveValue('Ana Cruz');
    await page.goBack(); await expect(page.locator('.card .grid')).toBeVisible(); await page.goForward(); await expect(page.locator('#ph')).toHaveValue('0917 123 4567');
  });

  test('name and mobile are needed, email is not; a +63 number is read as one', async ({ page }) => {
    await open(page); await page.goto('/#reserve'); await pick(page, 11); await pick(page, 14); await cta(page).click(); await cta(page).click();
    await expect(page.locator('#nmE')).toHaveText('Please add your full name.'); await expect(page.locator('#nm')).toBeFocused();
    await page.fill('#nm', 'Ana Cruz'); await page.fill('#ph', '+639171234567'); await expect(page.locator('#ph')).toHaveValue('9171234567'); await expect(page.locator('#cc')).toHaveValue('+63');
    await page.fill('#em', 'ana@'); await cta(page).click(); await expect(page.locator('#emE')).toBeVisible(); await page.fill('#em', ''); await cta(page).click(); await expect(page.locator('.amt')).toBeVisible();
  });

  test('28 nights or more is arranged on Messenger, never priced', async ({ page }) => {
    await open(page, { blocked: [] }); await page.goto('/#reserve'); await pick(page, 5); await pick(page, 33);
    await expect(cta(page)).toHaveText('Arrange this stay with us'); await expect(page.locator('.card .tot b')).toHaveText('');
  });

  test('a price that will not load can be asked for again', async ({ page }) => {
    await open(page, { quoteFails: 3 }); await page.goto('/#reserve');
    await pick(page, 11); await pick(page, 14); await expect(cta(page)).toHaveText('Check the price again', { timeout: 10000 }); await cta(page).click(); await expect(cta(page)).toHaveText('Continue with these dates');
  });

  test('a calendar that will not load: no day can be picked until Try again brings it in', async ({ page }) => {
    await open(page, { calFails: 3, url: '/#reserve' }); await expect(page.locator('.card')).toContainText('checking which dates are open'); await expect(page.locator('.day:not([disabled])')).toHaveCount(0);
    await expect(cta(page)).toHaveText('Try again', { timeout: 12000 }); await expect(page.locator('.card .nt2')).toContainText('We could not load the open dates just now.'); await expect(cta(page)).toBeInViewport();
    await expect(page.locator('.day:not([disabled])')).toHaveCount(0); await expect(page.locator('.day[aria-label*="available"]')).toHaveCount(0);
    await cta(page).click(); await expect(cta(page)).toHaveText('Choose your dates'); await expect(page.locator('.card .nt2')).toHaveCount(0); await pick(page, 11); await pick(page, 14); await expect(cta(page)).toHaveText('Continue with these dates');
  });

  test('a calendar that will not load is asked for again when the phone is back online or Reserve is opened', async ({ page }) => {
    const net = await open(page, { calFails: 3, url: '/#reserve' }); await expect(cta(page)).toHaveText('Try again', { timeout: 12000 });
    await page.evaluate(() => window.dispatchEvent(new Event('online'))); await expect(cta(page)).toHaveText('Choose your dates');
    net.calFails = 3; await page.goto('about:blank'); await page.goto('/#home'); await expect.poll(() => net.calFails, { timeout: 12000 }).toBe(0); await page.waitForTimeout(500);
    await page.evaluate(() => { location.hash = '#reserve'; }); await expect(cta(page)).toHaveText('Choose your dates'); await expect(page.locator('.day:not([disabled])').first()).toBeVisible();
  });

  test('booked nights cannot be chosen, and a stay cannot cross them', async ({ page }) => {
    await open(page, { blocked: [{ checkin_date: iso(12), checkout_date: iso(13) }] }); await page.goto('/#reserve'); await pick(page, 11); await pick(page, 14);
    await expect(page.locator('.card')).toContainText('A night in between is booked');
  });

  test('a shared link opens on its dates', async ({ page }) => {
    await open(page, { url: `/?checkin=${iso(11)}&checkout=${iso(14)}` }); await expect(cta(page)).toHaveText('Continue with these dates'); await expect(page.locator('.card .tot b')).toHaveText('₱5,073');
  });

  test('each bank shows its own code and number', async ({ page }) => {
    await open(page); await toPay(page, 11, 14); await cta(page).click();
    await expect(page.locator('.qr')).toHaveAttribute('src', /qr-gcash/); await expect(page.locator('.qp')).toContainText('0956 011 5744');
    await page.getByRole('radio', { name: 'UnionBank' }).click(); await expect(page.locator('.qr')).toHaveCount(1); await expect(page.locator('.qr')).toHaveAttribute('src', /qr-unionbank/); await expect(page.locator('.qp')).toContainText('1094 2361 1134');
    expect(await page.locator('.qr').evaluate((i) => i.complete && i.naturalWidth)).toBe(600);
  });

  for (const [w, h] of [[390, 844], [375, 667], [375, 812], [360, 740], [412, 915], [1280, 720]]) test(`at ${w}x${h} the main button sits fully inside the card on the pay step (with the Airbnb line) and the QR step (held dates)`, async ({ browser }, info) => {
    const ctx = await browser.newContext({ viewport: { width: w, height: h }, baseURL: info.project.use.baseURL, reducedMotion: 'reduce' }), page = await ctx.newPage();
    const inside = () => page.evaluate(() => { const c = document.querySelector('.card'), b = [...c.querySelectorAll('.cta')].filter((e) => e.offsetWidth).pop(); return Math.round(b.getBoundingClientRect().bottom - c.getBoundingClientRect().bottom); });
    await open(page); await toPay(page, 11, 14); await expect(page.locator('.amt p')).toContainText('on Airbnb');
    expect(await inside()).toBeLessThanOrEqual(0);
    await cta(page).click(); await expect(page.getByRole('heading', { name: 'Ready when you are.' })).toBeVisible(); await expect(page.locator('.qr')).toBeVisible(); await expect(page.locator('.card')).toContainText(/Held (for you )?until/);
    expect(await inside()).toBeLessThanOrEqual(0);
    await ctx.close();
  });
});

test.describe('the page', () => {
  test('every tab opens, has its own address, and Back returns', async ({ page }) => {
    const net = await open(page); await expect(page.getByRole('heading', { name: 'Your rest matters' })).toBeVisible();
    for (const [b, h] of [['Studio', 'studio'], ['Reviews', 'reviews'], ['Discover', 'discover'], ['Reserve', 'reserve']]) { await page.getByRole('navigation').getByRole('button', { name: b, exact: true }).first().click(); await expect(page).toHaveURL(new RegExp('#' + h + '$')); }
    await page.goBack(); await expect(page.getByRole('heading', { name: 'Wander a little.' })).toBeVisible(); expect(net.errors).toEqual([]);
  });

  test('Questions opens, closes with Escape, and shows no phone number', async ({ page }) => {
    await open(page); await page.getByRole('button', { name: 'Questions' }).first().click(); await expect(page.getByRole('heading', { name: 'How can we help you?' })).toBeVisible();
    await expect(page.locator('a[href^="tel:"]')).toHaveCount(0); await expect(page.locator('.qs').getByRole('link', { name: 'Facebook' })).toBeVisible(); await page.getByText('If your plans change').click(); await expect(page.locator('.qg[open]')).toContainText('Until 5 days before check-in: free cancellation'); await page.getByText('Your arrival').click(); await expect(page.locator('.qg[open]')).toHaveCount(1);
    await page.keyboard.press('Escape'); await expect(page.getByRole('heading', { name: 'How can we help you?' })).toBeHidden();
  });

  test('the Airbnb rating and the lowest nightly rate come from the database; without it the last known rating shows and no price', async ({ page }) => {
    await open(page, { url: '/#questions', rating: { score: 4.98, count: 83 } }); await expect(page.locator('.qhero')).toContainText('4.98 from 83 Airbnb reviews'); await expect(page.locator('.qhero')).toContainText('From ₱1,780 a night');
    await page.unrouteAll(); await open(page, { url: '/?2#questions', rating: { score: 'x', count: -1 }, noRate: true }); await expect(page.locator('.qhero')).toContainText('4.97 from 70 Airbnb reviews'); await expect(page.locator('.qhero')).not.toContainText('₱');
  });

  test('Around you lists the distance and the travel time for each place', async ({ page }) => {
    await page.setViewportSize({ width: 320, height: 640 }); await open(page, { url: '/#questions' }); await page.getByText('Around you').click(); const rows = page.locator('.qg[open] .near li'); await expect(rows).toHaveCount(15);
    await expect(rows.filter({ hasText: 'SM City' })).toContainText('4.1 km 15 min'); expect(await rows.evaluateAll((e) => e.every((x) => x.scrollWidth <= x.clientWidth && x.lastElementChild.textContent.trim()))).toBe(true);
  });

  test('Questions leads to the calendar or to Messenger', async ({ page }) => {
    await open(page, { url: '/#questions' }); await expect(page.locator('.qend a')).toHaveAttribute('href', /messenger\.com\/t\/699640026568720/);
    await page.getByRole('button', { name: 'See open dates' }).click(); await expect(page.locator('.card .grid')).toBeVisible();
  });

  test('swiping goes through every screen once, both ways, and starts on words and dots too', async ({ browser }) => {
    const ctx = await browser.newContext({ viewport: { width: 390, height: 780 }, hasTouch: true, isMobile: true, baseURL: test.info().project.use.baseURL }), page = await ctx.newPage(), net = await open(page);
    const swipe = (x0, x1, y0, y1 = y0) => page.evaluate(([a, b, c, d]) => { const el = document.elementFromPoint(a, c), t = (x, y) => new Touch({ identifier: 1, target: el, clientX: x, clientY: y }), f = (n, x, y) => el.dispatchEvent(new TouchEvent(n, { bubbles: true, touches: n === 'touchend' ? [] : [t(x, y)], changedTouches: [t(x, y)] })); f('touchstart', a, c); f('touchend', b, d); }, [x0, x1, y0, y1]);
    const at = () => page.evaluate(() => location.hash.slice(1) + [...document.querySelectorAll('.bars button')].findIndex((x) => x.getAttribute('aria-pressed') === 'true'));
    const want = ['-1', ...[0, 1, 2, 3, 4, 5].map((n) => 'studio' + n), 'rest6', ...[0, 1, 2, 3, 4, 5].map((n) => 'reviews' + n), ...[0, 1, 2].flatMap(() => [0, 1, 2, 3].map((n) => 'discover' + n)), 'reserve-1'], got = [await at()];
    for (let i = 1; i < want.length; i++) { await swipe(320, 90, [150, 560, 674, 740][i % 4]); got.push(await at()); }
    expect(got).toEqual(want);
    await expect(page.locator('.card .grid')).toBeVisible(); await page.getByLabel('Previous month').click(); /* month end: a swipe on the calendar turns the month first */ const back = [await at()]; for (let i = 1; i < want.length; i++) { await swipe(90, 320, 300); back.push(await at()); }
    expect(back).toEqual([...want].reverse());
    await swipe(200, 150, 200, 500); await swipe(5, 300, 300); expect(await at()).toBe('-1'); expect(net.errors).toEqual([]); await ctx.close();
  });

  test('the swipe hint comes after 8 seconds on the first page only, centred, and never again once the guest has swiped', async ({ browser }) => {
    const ctx = await browser.newContext({ viewport: { width: 390, height: 780 }, hasTouch: true, isMobile: true, baseURL: test.info().project.use.baseURL }), page = await ctx.newPage(); await page.clock.install(); await open(page);
    const hint = page.locator('.hintS'); await page.clock.runFor(7000); await expect(hint).toHaveCount(0); await page.clock.runFor(1500); await expect(hint).toHaveText('Swipe to see more');
    expect(Math.abs(await hint.locator('span').evaluate((e) => { const b = e.getBoundingClientRect(); return (b.left + b.right) / 2 - innerWidth / 2; }))).toBeLessThan(1);
    await page.getByRole('button', { name: 'Reviews', exact: true }).last().click(); await expect(hint).toHaveCount(0); await page.clock.runFor(30000); await expect(hint).toHaveCount(0); await page.goBack(); await page.clock.runFor(8500); await expect(hint).toHaveCount(1);
    await page.evaluate(() => { const el = document.elementFromPoint(300, 300), t = (x) => new Touch({ identifier: 1, target: el, clientX: x, clientY: 300 }), f = (n, x) => el.dispatchEvent(new TouchEvent(n, { bubbles: true, touches: n === 'touchend' ? [] : [t(x)], changedTouches: [t(x)] })); f('touchstart', 300); f('touchend', 100); });
    await expect(page).toHaveURL(/#studio$/); await page.clock.runFor(30000); await expect(hint).toHaveCount(0); await ctx.close();
  });

  test('photos: only the ones on screen are asked for at the start', async ({ page }) => {
    const got = []; page.on('request', (r) => { if (/images\/site\/[\w-]+\.webp/.test(r.url())) got.push(r.url()); }); await open(page); await page.waitForTimeout(500); expect(new Set(got).size).toBeLessThanOrEqual(3);
  });

  const phone = async (browser) => { const ctx = await browser.newContext({ viewport: { width: 390, height: 780 }, hasTouch: true, isMobile: true, baseURL: test.info().project.use.baseURL }), page = await ctx.newPage(), got = new Set(); page.on('request', (r) => { const m = /images\/site\/([\w-]+)\.webp/.exec(r.url()); if (m) got.add(m[1]); }); return { ctx, page, got }; };
  const sharp = '.ph.fone.on:not(.lq)', stand = '.ph.fone.on.lq';

  test('photos: the next one is in before the guest swipes, and Save Data fetches nothing early', async ({ browser }) => {
    const a = await phone(browser); await open(a.page); await expect.poll(() => a.got.has('soluna-m')).toBe(true); await a.page.waitForLoadState('networkidle');
    await a.page.getByRole('button', { name: 'Discover', exact: true }).last().click(); await expect(a.page.locator(sharp)).toHaveAttribute('src', /soluna-m\.webp$/); await expect(a.page.locator(stand)).not.toHaveAttribute('src', /./); await expect.poll(() => a.got.has('edsai-m')).toBe(true); await a.ctx.close();
    const b = await phone(browser); await b.page.addInitScript(() => Object.defineProperty(navigator, 'connection', { value: { saveData: true } })); await open(b.page); await b.page.waitForTimeout(2500); expect([...b.got]).toEqual(['coffee-m']); await b.ctx.close();
  });

  test('photos: a slow or failed one has a stand-in, comes in when it can, and never blocks the page', async ({ browser }) => {
    const { ctx, page } = await phone(browser); let go, down = true, tries = 0; const gate = new Promise((ok) => { go = ok; });
    await page.route(/site\/studio-[\w-]+-m\.webp/, async (r) => { await gate; return r.continue(); }); await page.route(/site\/soluna-m\.webp/, (r) => { tries++; return down ? r.abort() : r.continue(); });
    const net = await open(page); await page.goto('/#studio'); await expect(page.locator(stand)).toHaveAttribute('src', /^data:image\/webp/); await expect(page.locator(stand)).toHaveCSS('opacity', '1'); await expect(page.locator(sharp)).not.toHaveAttribute('src', /./);
    go(); await expect(page.locator(sharp)).toHaveAttribute('src', /-m\.webp$/); await expect(page.locator(sharp)).toHaveCSS('opacity', '1');
    await page.goto('/#discover'); await expect.poll(() => tries).toBeGreaterThan(0); await expect(page.locator(stand)).toHaveCSS('opacity', '1'); await expect(page.locator(sharp)).not.toHaveAttribute('src', /./);
    down = false; await expect(page.locator(sharp)).toHaveAttribute('src', /soluna-m/, { timeout: 8000 }); expect(net.errors).toEqual([]); await ctx.close();
  });

  test('photos: the one that leaves keeps its picture while it fades, forwards, backwards and on a jump', async ({ browser }) => {
    const { ctx, page } = await phone(browser); await open(page, { url: '/#studio' }); const src = () => page.locator(sharp).getAttribute('src', { timeout: 5000 });
    await expect(page.locator(sharp)).toHaveAttribute('src', /-m\.webp$/); let was = await src();
    for (const i of [4, 3, 2, 0, 2, 3]) { await page.locator('.bars button').nth(i).click(); expect(await page.locator('.ph.fone:not(.on):not(.lq)').evaluateAll((e) => e.map((x) => x.getAttribute('src')))).toContain(was); await expect(page.locator(sharp)).toHaveAttribute('src', /-m\.webp$/); was = await src(); }
    await ctx.close();
  });

  for (const [w, h] of [[320, 640], [360, 740], [375, 667], [390, 844], [430, 932], [820, 1180], [1024, 768], [1280, 720], [1440, 900], [1920, 1080]]) {
    test(`${w}x${h}: nothing scrolls sideways and every booking step fits its card`, async ({ page }) => {
      await page.setViewportSize({ width: w, height: h }); await open(page);
      const side = () => page.evaluate(() => document.documentElement.scrollWidth - innerWidth); const wide = () => page.evaluate(() => { const c = document.querySelector('.card'); return c.scrollWidth - c.clientWidth; });
      for (const t of ['', 'studio', 'rest', 'reviews', 'discover']) { await page.goto('/#' + t); expect(await side()).toBeLessThanOrEqual(0); }
      await toPay(page, 11, 14); await expect.poll(wide).toBe(0); await cta(page).click(); await expect(page.locator('.qp')).toBeVisible(); await expect.poll(wide).toBe(0);
      const b = await cta(page).boundingBox(); expect(b.height).toBeGreaterThanOrEqual(44);
      await receipt(page); await expect(page.getByText('Maraming salamat po.')).toBeVisible(); await expect.poll(wide).toBe(0); expect(await side()).toBeLessThanOrEqual(0);
    });
  }

  test('with a wide fallback font (the web font did not load) the booking steps still fit a small phone', async ({ page }) => {
    await page.setViewportSize({ width: 320, height: 640 }); await open(page); await page.addStyleTag({ content: '*{font-family:"DejaVu Serif","DejaVu Sans",Verdana,serif!important}' });
    const wide = () => page.evaluate(() => { const c = document.querySelector('.card'); return c.scrollWidth - c.clientWidth; });
    await toPay(page, 11, 14); await expect.poll(wide).toBe(0); await cta(page).click(); await expect(page.locator('.qp')).toBeVisible(); await expect.poll(wide).toBe(0);
    await receipt(page); await expect(page.getByText('Maraming salamat po.')).toBeVisible(); await expect.poll(wide).toBe(0);
  });

  /* the layout keeper (fit in site.js): on every screen, page and photo, no words, button or menu may touch another */
  for (const [w, h] of [[280, 653], [320, 480], [320, 568], [360, 640], [375, 667], [390, 664], [390, 844], [430, 932], [600, 960], [667, 375], [768, 1024], [820, 1180], [932, 430], [1024, 600], [1280, 560], [1280, 720], [1440, 900], [1920, 1080]]) test(`${w}x${h}: nothing overlaps on any page or photo`, async ({ page }) => {
    await page.setViewportSize({ width: w, height: h }); await page.emulateMedia({ reducedMotion: 'reduce' }); await page.clock.setFixedTime(new Date('2027-07-08T06:20:00Z')); /* 2:20 PM in GenSan */
    await page.addInitScript(() => sessionStorage.setItem('cascade.wx.v2', JSON.stringify({ k: 'rain', t: Date.now() }))); await open(page); const bad = [];
    const look = () => page.evaluate(() => {
      const q = (s) => [...document.querySelectorAll(s)].filter((e) => e.offsetWidth && e.offsetHeight), name = (e) => (e.className || e.tagName) + ' "' + e.textContent.trim().slice(0, 20) + '"', out = [];
      const box = (e) => { const b = e.getBoundingClientRect(); return { l: b.left, r: b.right, t: b.top, b: b.bottom, n: name(e) }; }, words = (e) => { const r = document.createRange(); r.selectNodeContents(e); const b = r.getBoundingClientRect(); return { l: b.left, r: b.right, t: b.top, b: b.bottom, n: name(e) }; };
      const g = [[...q('header.bar>button').map(words), ...q('header.bar>nav').map(box)], [...q('.lock .g>span').map(box), ...q('.lock h1, .lock .u').map(box)], q('.tx>*').map(words), q('.big>*').map(words), q('.res>h1, .res>.sub').map(words), [...q('.foot p, .foot h2').map(words), ...q('.foot .bars i, .foot .strip, .foot .rnd').map(box)], q('.abn').map(words), q('.card').map(box), q('.fnav').map(box)];
      g.forEach((a, i) => { a.forEach((p) => { if (p.l < -1 || p.r > innerWidth + 1 || p.t < -1 || p.b > innerHeight + 1) out.push('outside: ' + p.n); }); g.slice(i + 1).forEach((b) => a.forEach((p) => b.forEach((c) => { if (p.l < c.r - 1 && c.l < p.r - 1 && p.t < c.b - 1 && c.t < p.b - 1) out.push(p.n + ' on ' + c.n); }))); });
      return out;
    });
    for (const t of ['', 'studio', 'rest', 'reviews', 'discover', 'reserve']) {
      await page.evaluate((x) => { location.hash = x; }, t); await page.waitForTimeout(60); const pick = page.locator('.foot .bars button:visible, .foot .strip .th:visible, .foot .seg:visible'), n = t === 'reserve' ? 0 : await pick.count();
      for (let i = 0; i < Math.max(1, n); i++) { if (n) { await pick.nth(i).evaluate((e) => e.click()); await page.waitForTimeout(25); } bad.push(...(await look()).map((x) => `${t || 'home'} ${i}: ${x}`)); }
    }
    expect(bad).toEqual([]);
  });

  test('the greeting: two rows with the picture on the right when there is room, one row when the screen is cramped', async ({ page }) => {
    await page.emulateMedia({ reducedMotion: 'reduce' }); await page.clock.setFixedTime(new Date('2027-07-08T06:20:00Z')); await page.addInitScript(() => sessionStorage.setItem('cascade.wx.v2', JSON.stringify({ k: 'rain', t: Date.now() })));
    const words = page.locator('.lock .g'), box = (q) => page.locator(q).boundingBox(); await page.setViewportSize({ width: 390, height: 844 }); await open(page); expect(await words.innerText()).toBe('Umuulan po sa GenSan.\nKape muna.');
    const g = await box('.lock .g span'), ic = await box('.lock .g svg'), t = await box('.lock h1'); expect(ic.x).toBeGreaterThan(g.x + g.width); expect(ic.x + ic.width).toBeLessThanOrEqual(390); expect(Math.abs(g.x + g.width / 2 - 195)).toBeLessThan(1.5); expect(t.y - g.y - g.height).toBeLessThan(14);
    await page.setViewportSize({ width: 375, height: 600 }); await expect.poll(() => words.innerText()).toBe('Umuulan po sa GenSan.'); await page.setViewportSize({ width: 390, height: 844 }); await expect.poll(() => words.innerText()).toBe('Umuulan po sa GenSan.\nKape muna.');
  });

  test('no serious accessibility problems on the booking steps', async ({ page }) => {
    test.setTimeout(90000); await page.emulateMedia({ reducedMotion: 'reduce' }); await open(page);
    const check = async (name) => { await page.waitForTimeout(400); const r = await new AxeBuilder({ page }).disableRules(['color-contrast']).analyze(); expect(r.violations.filter((v) => ['serious', 'critical'].includes(v.impact)).map((v) => name + ': ' + v.id + ' ' + v.nodes[0].html.slice(0, 120))).toEqual([]); };
    await check('home'); await toPay(page, 11, 14); await check('payment'); await page.goBack(); await check('details'); await page.goBack(); await check('dates'); await page.goto('/#questions'); await check('questions');
  });
});
