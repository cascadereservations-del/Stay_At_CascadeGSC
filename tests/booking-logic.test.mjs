import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';

/* The booking logic of assets/js/site.js and the ID form's own rules in stay.html, run without a browser and with every server call answered here. */
const js = await readFile(new URL('../assets/js/site.js', import.meta.url), 'utf8'), html = await readFile(new URL('../index.html', import.meta.url), 'utf8'), stay = await readFile(new URL('../stay.html', import.meta.url), 'utf8');
const day = (n) => new Date(Date.now() + 288e5 + n * 864e5).toISOString().slice(0, 10);
const RECEIPT = { name: 'receipt.jpg', type: 'image/jpeg', size: 2000 };

function make(over = {}, o = {}) {
  const net = { book: [], receipt: [], read: 0 }, kept = {}, mem = (k) => ({ getItem: (x) => kept[k + x] ?? null, setItem: (x, v) => { kept[k + x] = v; }, removeItem: (x) => { delete kept[k + x]; } });
  const window = { DCLogic: class { setState(s) { Object.assign(this.state, s); } }, localStorage: mem('l:'), sessionStorage: mem('s:') };
  const reply = (b, status = 200) => ({ ok: status < 300, status, json: async () => b });
  const fetch = async (u, i) => {
    if (/availability/.test(u)) { net.read++; const c = (o.cal || []).shift(); if (c === 'net') throw new Error('offline'); if (c === 'cut') return { ok: true, status: 200, json: async () => { throw new Error('cut'); } }; if (c) return reply({ error: 'x' }, c); return reply(o.blocked || []); }
    if (/submit-booking/.test(u)) { const b = JSON.parse(i.body); net.book.push(b); const f = (o.failBook || []).shift(); if (f) return reply({ error: f }, 409); return reply({ ok: true, inquiry_id: 'id' + net.book.length, ref: 'R' + net.book.length, hold: !!b.hold, hold_expires_at: b.hold ? new Date(Date.now() + 864e5).toISOString() : null, receipt_upload_token: 'tok' + net.book.length, status_url: '' }); }
    if (/upload-booking-receipt/.test(u)) { net.receipt.push(i.headers.Authorization); return o.upload ? reply({ error: o.upload[1] }, o.upload[0]) : reply({ ok: true }); }
    throw new Error('unexpected ' + u);
  };
  const Site = vm.runInNewContext('(() => {' + js.slice(0, js.indexOf('const site = new Site()')) + '; return Site; })()', { window, fetch, AbortController, setTimeout: (f, n) => setTimeout(f, n > 9000 ? n : n / 100), clearTimeout, URL: { createObjectURL: () => 'blob:x', revokeObjectURL() {} }, console });
  const site = new Site(); Object.assign(site.state, { tab: 'reserve', step: 3, ci: day(20), co: day(22), guests: 1, name: 'Ana Cruz', phone: '9175550101', q1: { total: 3382 } }, over);
  return { site, s: site.state, net, saved: () => JSON.parse(kept['l:cascade.hold.v2'] ?? 'null') };
}

test('a Philippine number typed with 63, +63, 0063 or 0 is sent once with its country code; other countries stay as typed', () => {
  const { site, s } = make();
  for (const p of ['9175550114', '09175550114', '639175550114', '+639175550114', '00639175550114', '+63 0917 555 0114']) { s.phone = p; assert.equal(site.phoneFull().replace(/\s/g, ''), '+639175550114', p); }
  s.phone = '0917 123 4567'; assert.equal(site.phoneFull(), '+63 917 123 4567');
  s.phone = '000000'; assert.ok(site.valid(s).e.phone);
  s.cc = '+1'; s.phone = '415 555 0117'; assert.equal(site.phoneFull(), '+1 415 555 0117');
});

test('companions and the deposit travel as fields and stay in the note', async () => {
  const { site, net } = make({ guests: 3, mates: [' Ben Cruz ', ''], dep: 1 }); await site.pay();
  assert.deepEqual([...net.book[0].companions], ['Ben Cruz']); assert.equal(net.book[0].deposit_included, true); assert.equal(net.book[0].notes, 'With: Ben Cruz. Paying by GCash. ₱800 refundable deposit sent together');
  const b = make(); await b.site.pay(); assert.ok(!('deposit_included' in b.net.book[0])); assert.equal(b.net.book[0].companions.length, 0);
});

test('close dates: the calendar is read again before the QR code; taken dates are told before anything is paid', async () => {
  const near = { ci: day(3), co: day(4) }, a = make(near); await a.site.pay(); assert.equal(a.s.step, 4); assert.equal(a.net.read, 1); assert.equal(a.net.book.length, 0);
  const b = make(near, { blocked: [{ checkin_date: day(3), checkout_date: day(4) }] }); await b.site.pay(); assert.equal(b.s.step, 1); assert.equal(b.s.note, 'Those dates have just been taken. Please choose new ones.'); assert.equal(b.net.book.length, 0);
});

test('close dates that cannot be checked: no QR code, and the guest can tap again', async () => {
  for (const c of ['net', 'cut', 500]) { const { site, s, net } = make({ ci: day(3), co: day(4) }, { cal: [c] }); await site.pay(); assert.equal(s.step, 3, c); assert.equal(s.busy, ''); assert.match(s.note, /could not check your dates just now\. Nothing was charged/); assert.equal(net.book.length, 0); await site.pay(); assert.equal(s.step, 4); }
});

test('the calendar is tried three times; an answer that is cut off counts as a failure, never as all dates free', async () => {
  const taken = [{ checkin_date: day(5), checkout_date: day(7) }], a = make({ ci: '', co: '', step: 1, view: day(5).slice(0, 7) }, { cal: ['net', 'cut'], blocked: taken }); await a.site.loadCal();
  assert.equal(a.net.read, 3); assert.equal(a.s.cal, 'ok'); assert.ok(a.site.isBooked(day(5)));
  const b = make({ ci: '', co: '', step: 1 }, { cal: ['cut', 500, 'net'], blocked: taken }); await b.site.loadCal(); assert.equal(b.net.read, 3); assert.equal(b.s.cal, 'fail');
  await b.site.loadCal(); assert.equal(b.s.cal, 'ok'); assert.ok(b.site.isBooked(day(5)));
  const c = make({ ci: '', co: '', step: 1 }); await Promise.all([c.site.loadCal(), c.site.loadCal()]); assert.equal(c.net.read, 1, 'one load at a time');
});

test('dates taken after the guest chose a receipt: the receipt stays, and the words say what to do about the money', async () => {
  const { site, s } = make({ step: 4, ci: day(3), co: day(4), rec: { f: RECEIPT, name: 'receipt.jpg' } }, { failBook: ['dates_unavailable'] }); await site.send();
  assert.equal(s.step, 4); assert.ok(s.rec); assert.equal(s.busy, ''); assert.match(s.note, /Someone booked these dates just before you\. If you have already paid, please send us your receipt on Messenger/);
  assert.equal((html.match(/<sc-if value="\{\{ note[MP] \}\}"><p class="nt2" role="alert">\{\{ note \}\} <a href="\{\{ ask \}\}"/g) || []).length, 3, 'the calendar, the QR and the receipt each show it with the Messenger link');
});

test('a hold is saved with everything needed to finish it elsewhere', async () => {
  const { site, saved } = make({ guests: 2, mates: ['Ben Cruz', ''], email: 'ana@example.com', dep: 1, pay: 'b' }); await site.pay(); const h = saved();
  assert.deepEqual([h.name, h.cc, h.phone, h.email, h.guests, h.mates[0], h.dep, h.pay, h.ci], ['Ana Cruz', '+63', '9175550101', 'ana@example.com', 2, 'Ben Cruz', 1, 'b', day(20)]);
  assert.doesNotMatch(js, /'Guest'|'000000'/);
});

test('a live hold: unchanged goes straight to the QR code, a change is sent again and names the request it replaces', async () => {
  const { site, s, net } = make(); await site.pay(); await site.pay(); assert.equal(net.book.length, 1);
  for (const [k, v] of [['name', 'Ana Santos'], ['phone', '9175550199'], ['email', 'a@example.com'], ['guests', 2], ['mates', ['Ben Cruz', '']], ['dep', 1], ['pay', 'b']]) { const n = net.book.length; s[k] = v; await site.pay(); assert.equal(net.book.length, n + 1, k); assert.equal(net.book[n].replace_token, 'tok' + n); assert.equal(s.step, 4); }
  const n = net.book.length; s.rec = { f: RECEIPT, name: 'receipt.jpg' }; await site.send(); assert.equal(net.book.length, n); assert.deepEqual(net.receipt, ['Bearer tok' + n]); assert.equal(s.step, 5);
});

test('a change the server refuses leaves the first request standing, and the receipt goes to it', async () => {
  const { site, s, net } = make({}, { failBook: [null, 'dates_unavailable', 'dates_unavailable'] }); await site.pay(); s.name = 'Ana Santos'; await site.pay(); assert.equal(s.step, 4); assert.match(s.note, /still held for you/);
  s.rec = { f: RECEIPT, name: 'receipt.jpg' }; await site.send(); assert.deepEqual(net.receipt, ['Bearer tok1']); assert.equal(s.step, 5);
});

test('a receipt that cannot be used, or a request that is closed, says so and keeps the receipt', async () => {
  const { site, s } = make({ step: 4 }), why = (f) => { s.note = ''; s.rec = null; site.pick({ ...RECEIPT, ...f }); return s.rec ? '' : s.note; };
  assert.match(why({ type: 'image/heic', name: 'a.heic' }), /HEIC/); assert.match(why({ type: '', name: 'IMG.HEIC' }), /HEIC/); assert.match(why({ type: 'image/gif' }), /JPG, PNG or PDF/); assert.match(why({ type: 'application/pdf', size: 10485761 }), /over 10 MB/); assert.equal(why({}), '');
  for (const [code, error, re] of [[410, 'booking_closed', /no longer open\. If you have already paid/], [413, 'file_too_large', /over 10 MB/], [400, 'file_content_mismatch', /JPG, PNG or PDF/]]) { const t = make({ rec: { f: RECEIPT, name: 'r.jpg' } }, { upload: [code, error] }); await t.site.send(); assert.match(t.s.note, re); assert.ok(t.s.rec); assert.equal(t.s.step, 3); }
  const done = make({ rec: { f: RECEIPT, name: 'r.jpg' } }, { upload: [409, 'receipt_already_uploaded'] }); await done.site.send(); assert.equal(done.s.step, 5);
});

test('nothing is sent without a name and a number', async () => {
  const { site, s, net } = make({ name: '', phone: '' }); await site.pay(); assert.equal(s.step, 2); s.step = 4; s.rec = { f: RECEIPT, name: 'r.jpg' }; await site.send(); assert.equal(s.step, 2); assert.equal(net.book.length, 0);
});

const part = (a, b) => stay.slice(stay.indexOf(a), stay.indexOf(b));
test('ID form: the guest is found by an equal name first, one word or a curly apostrophe included', () => {
  const [exact, same] = vm.runInNewContext('(() => {' + part('function words(', 'function shrink(') + '; return [exactName, sameName]; })()', {});
  for (const [a, b] of [['Mia', 'mia'], ['Zoë Peña-O’Brien', "Zoë Peña-O'Brien"]]) { assert.ok(exact(a, b)); assert.ok(same(a, b)); }
  assert.ok(same('Ana Cruz', 'Ana Maria Cruz')); assert.ok(!exact('Ana Cruz', 'Ana Maria Cruz')); assert.ok(!same('Mia', 'Mia Tan')); assert.ok(!exact('', ''));
  assert.ok(stay.indexOf('bookerAt < 0 && exactName(') < stay.indexOf('bookerAt < 0 && ctx.guest_name && sameName('));
});

test('ID form: after sending it names what is missing, and "nothing more to do" needs every ID and a paid deposit', () => {
  const say = (list, direct, deposit) => vm.runInNewContext('(() => {' + part('function thanks(', 'function intakeForm(') + '; return thanks(list); })()', { list, direct, deposit });
  const id = (name) => ({ name, known: { has_id: true } }), no = (name) => ({ name, known: null }), due = { paid: false, amount: '₱800', by: 'Jan 4, 2027' };
  assert.equal(say([id('Uno'), no('Dos'), no('Tres'), no('')], true, {}), 'Thank you. We have your details. Still needed before you arrive: an ID photo for Dos, Tres; the name and ID photo of 1 more guest. You can add the rest here any time before check-in. Your door code goes out once everything is in, normally one day before check-in, so sending it late can delay the code.');
  assert.equal(say([id('Uno')], true, due), 'Thank you. We have your details. Still needed before you arrive: your ₱800 refundable deposit, by Jan 4, 2027. You can add the rest here any time before check-in, and send the deposit receipt to us on Messenger. Your door code goes out once everything is in, normally one day before check-in, so sending it late can delay the code.');
  assert.equal(say([id('Uno')], true, {}), 'Thank you. We have your details.');
  for (const [d, x] of [[true, { paid: true }], [false, {}]]) assert.match(say([id('Uno')], d, x), /nothing more to do before you arrive/);
  assert.match(stay, /deposit\.paid \? ', received'/); assert.match(stay, /'X-Receipt-Filename': file\.name\.replace\(/);
});

test('cancelling or changing is by message with the booking reference: the private page has no such button', async () => {
  const terms = await readFile(new URL('../booking-terms.html', import.meta.url), 'utf8');
  assert.doesNotMatch(html + terms, /link in your booking message/); assert.match(terms, /To cancel or change, message us on Messenger with your booking reference, or e-mail/);
});
