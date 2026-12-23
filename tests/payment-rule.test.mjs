import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

/* s138 payment rule (D-428, D-429, D-430): every direct stay is paid in full to confirm; a separate refundable deposit;
   28 nights or more is arranged with the host. These tests pin the wording and the figures across the surfaces of this repo. */
const read = (f) => readFile(new URL(`../${f}`, import.meta.url), 'utf8');
const [index, terms, stay, js] = await Promise.all([read('index.html'), read('booking-terms.html'), read('stay.html'), read('assets/js/site.js')]);

const ENT = { mdash: '—', ndash: '–', rsquo: '’', lsquo: '‘', ldquo: '“', rdquo: '”', hellip: '…', amp: '&', middot: '·', nbsp: ' ', rarr: '→', larr: '←' };
const decode = (x) => x.replace(/&#x([0-9a-f]+);/gi, (m, h) => String.fromCodePoint(parseInt(h, 16))).replace(/&#(\d+);/g, (m, d) => String.fromCodePoint(+d)).replace(/&([a-z]+);/gi, (m, n) => ENT[n] ?? m);
const plain = (h) => decode(h.replace(/<script[\s\S]*?<\/script>/g, ' ').replace(/<style[\s\S]*?<\/style>/g, ' ').replace(/<!--[\s\S]*?-->/g, ' ').replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ').trim();

const rule = js.match(/const RULE = \{ deposit: (\d+), longNights: (\d+), holdDays: (\d+)/).slice(1).map(Number);
const [DEPOSIT, LONG, HOLD] = rule, RETURN_DAYS = 3;
const RETURN_LINE = `returned as soon as possible, within ${RETURN_DAYS} business days of check-out, to the same account or payment mode it came from`;

test('the figures live in one constant each, and the guest wording states the same figures', () => {
  assert.equal(DEPOSIT, 800); assert.equal(RETURN_DAYS, 3); assert.equal(LONG, 28);
  assert.equal(HOLD, 5); assert.equal((js.match(/const RULE\b/g) || []).length, 1);
  const peso = `₱${DEPOSIT}`;
  assert.ok(plain(terms).includes(`security deposit of ${peso}`), 'booking-terms.html names the deposit amount');
  assert.ok(plain(stay.slice(stay.indexOf('id="stPolicy"'))).includes(`security deposit of ${peso}`), 'stay.html names the deposit amount');
  for (const [name, text] of [['index.html', plain(index)], ['booking-terms.html', plain(terms)], ['stay.html', plain(stay)]]) {
    assert.ok(text.includes(RETURN_LINE), `${name} states the return wording`);
  }
  const ld = index.match(/<script type="application\/ld\+json">[\s\S]*?<\/script>/g).join('');
  assert.ok(ld.includes(RETURN_LINE), 'the JSON-LD twin states the return wording');
  assert.ok(plain(terms).includes(`${LONG} nights or more are arranged with the host`));
});

test('the FAQ answers on payment and cancellation equal their JSON-LD twins word for word', () => {
  const blocks = [...index.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].map((m) => JSON.parse(m[1]));
  const faq = blocks.find((b) => b['@type'] === 'FAQPage');
  assert.ok(faq, 'FAQPage JSON-LD');
  const section = plain(index.slice(index.indexOf('class="faq-section"'), index.indexOf('</section>', index.indexOf('class="faq-section"'))));
  for (const q of ['Can I cancel?', 'How can I pay?', 'When do I pay the deposit, and when do I get it back?', 'Do longer stays cost less?', 'When do I get my refund?']) {
    const item = faq.mainEntity.find((x) => x.name === q);
    assert.ok(item, `JSON-LD has "${q}"`);
    const answer = item.acceptedAnswer.text.replace(/\s+/g, ' ').trim();
    assert.ok(section.includes(q), `the FAQ shows "${q}"`);
    assert.ok(section.includes(answer), `the on-page answer to "${q}" differs from its JSON-LD twin`);
  }
  const cancel = faq.mainEntity.find((x) => x.name === 'Can I cancel?').acceptedAnswer.text;
  assert.match(cancel, /Until 5 days before check-in: free cancellation/);
  assert.match(cancel, /you get back half of your stay and your full deposit/); /* the same 50% rule as booking-terms.html */
  assert.match(plain(terms), /50%/);
  assert.match(faq.mainEntity.find((x) => x.name === 'When do I get my refund?').acceptedAnswer.text, /within 3 business days/);
  const confirm = ['How can I pay?', 'Do longer stays cost less?'].map((q) => faq.mainEntity.find((x) => x.name === q).acceptedAnswer.text).join(' ');
  assert.match(confirm, /paid in full to confirm/);
  assert.match(confirm, /Stays of 28 nights or more are arranged with the host/);
});

test('the old rule is gone from guest-facing text and from the page logic', () => {
  const OLD = /reservation fee|1,000|remaining balance|balance due|pay in full|last-minute|handed over on arrival|50% reservation/i;
  assert.doesNotMatch(plain(index), OLD);
  assert.doesNotMatch(plain(terms), OLD);
  assert.doesNotMatch(index.match(/<script type="application\/ld\+json">[\s\S]*?<\/script>/g).join(''), OLD);
  assert.doesNotMatch(index + js, /isLastMinute|last_minute|daysOut\s*<=\s*4|_payMode|payModeFull|applyPayFirst|lmBanner/);
  assert.doesNotMatch(index, /deposit_pct:\s*50\b/);
});

test('hold-first from 5 days out, pay-first under 5, and a hold counts only while the server says so', () => {
  assert.match(js, /if \(m\.away < RULE\.holdDays \|\| \(live && this\.told\(s\.hold\)\)\)/);
  assert.match(js, /holdLive\(\) \{[^}]*new Date\(h\.until\) > new Date\(\)/);
  assert.match(js, /d\.hold !== false && d\.hold_expires_at/);
});

test('the site sends the server\'s own stay total as the amount due and says pay_full on the booking and the receipt', () => {
  assert.match(js, /total_amount: q\.total, deposit_amount: q\.total, pay_full: true/);
  assert.match(js, /'X-Pay-Full': 'true'/);
  assert.doesNotMatch(js, /1780/, 'no base price in the page: prices come from the rate card');
});
