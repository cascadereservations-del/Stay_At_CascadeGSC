// deno test --no-check --allow-env supabase/functions/system-verifier/verifier.test.ts
//
// The cards, read the way a person reads them. A verifier that finds the right
// things and then says them badly at 07:45 has not helped anybody, so these
// assert the text: what happened first, the facts a person needs next, one Do,
// ids last, and never five separate interruptions where one list would do.
import { assert, assertEquals, assertStringIncludes } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { ackHash, ago, buildCards, byUrgency, dm, promoted, redCard, yellowCard, type Finding, type Resolved } from './cards.ts';
import { templateOf } from '../_shared/cascade-core/format.ts';
import { budgetFinding } from './budget.ts';
import { HEALTH_LABELS, HEALTH_KEYS, problemSentence } from '../_shared/cascade-core/health-labels.ts';

const NOW = new Date('2026-10-10T02:00:00Z');
const TODAY = '10 Oct';

const f = (over: Partial<Finding> & Pick<Finding, 'key' | 'check_id' | 'severity' | 'title'>): Finding =>
  ({ detail: {}, ...over });

const OVERLAP = f({
  key: ['V1', 'aaaaaaaa-0000-4000-8000-000000000001', 'bbbbbbbb-0000-4000-8000-000000000002'].join(':'), // joined so the secret scan does not read two uuids as a bot token
  check_id: 'V1', severity: 'red', title: 'Two stays overlap',
  detail: {
    a: { id: 'aaaaaaaa-0000-4000-8000-000000000001', source: 'airbnb', guest: 'Ana Reyes', from: '2026-10-20', to: '2026-10-22', status: 'confirmed' },
    b: { id: 'bbbbbbbb-0000-4000-8000-000000000002', source: 'direct', guest: 'Ben Cruz', from: '2026-10-21', to: '2026-10-24', status: 'confirmed' },
  },
});

Deno.test('dates read the way a person says them', () => {
  assertEquals(dm('2026-10-21'), '21 Oct');
  assertEquals(dm('2026-01-01T00:00:00Z'), '1 Jan');
  assertEquals(dm(null), '');
});

Deno.test('ago rounds to the unit a person would use', () => {
  assertEquals(ago('2026-10-10T01:30:00Z', NOW), 'less than an hour ago');
  assertEquals(ago('2026-10-09T20:00:00Z', NOW), '6 hours ago');
  assertEquals(ago('2026-10-03T02:00:00Z', NOW), '7 days ago');
  assertEquals(ago(null, NOW), 'some time ago');
});

Deno.test('the overlap card names both guests, both sources and both sets of dates', () => {
  const c = redCard(OVERLAP, NOW);
  assertEquals(c.to, 'finance');
  assertEquals(c.ackKey, OVERLAP.key);
  assertStringIncludes(c.text, 'Two stays are booked over the same nights');
  assertStringIncludes(c.text, 'Ana Reyes · airbnb · 20 Oct to 22 Oct');
  assertStringIncludes(c.text, 'Ben Cruz · direct · 21 Oct to 24 Oct');
  // Not 'Do: open the calendar'. This card carries a sendable line, and that
  // line owns the card's single Do - see 'every card asks for exactly one thing'.
  assertStringIncludes(c.text, 'Open the calendar, decide which stay is real, and cancel the other.');
});

Deno.test('the overlap card carries a sendable line, and it promises nothing it cannot keep', () => {
  const text = redCard(OVERLAP, NOW).text;
  assertStringIncludes(text, '📨 ');
  const sample = templateOf(text);
  assertStringIncludes(sample, 'Ana');
  // The line must never tell a guest their booking is cancelled: which of the
  // two stays is the real one is precisely what nobody knows yet.
  assert(!/cancel|cancelled|unavailable|double.?book/i.test(sample), `the sample line pre-judges the outcome: ${sample}`);
  assert(!sample.includes('!'), 'Cassy never exclaims');
});

Deno.test('ids come last, never first', () => {
  const lines = redCard(OVERLAP, NOW).text.split('\n').filter((l) => l.trim());
  const firstId = lines.findIndex((l) => l.startsWith('ids '));
  const firstGuest = lines.findIndex((l) => l.includes('Ana Reyes'));
  assert(firstGuest >= 0 && firstId > firstGuest, 'the guests must be named before the ids');
});

Deno.test('one red finding is one card, and four yellows are one list', () => {
  const yellows: Finding[] = ['V3', 'V4', 'V5', 'V11'].map((id, i) =>
    f({ key: `${id}:${i}`, check_id: id, severity: 'yellow', title: `${id} thing`, detail: { guest: `Guest ${i}`, since: '2026-10-09T02:00:00Z' } }));
  const cards = buildCards({ new: [OVERLAP, ...yellows], remind: [], resolved: [] }, NOW, TODAY);
  assertEquals(cards.length, 2, 'one alert for the red, one attention card for the four yellows');
  assertStringIncludes(cards[1].text, '4 things are worth a look.');
  assertEquals(cards[1].ackKey, undefined, 'a card holding four findings has nothing single to acknowledge');
});

Deno.test('more than five yellows say how many are not shown', () => {
  const many: Finding[] = Array.from({ length: 7 }, (_, i) =>
    f({ key: `V5:${i}`, check_id: 'V5', severity: 'yellow', title: 'Guest handoff open over 12 hours', detail: { guest: `Guest ${i}`, since: '2026-10-09T02:00:00Z' } }));
  const card = yellowCard(many, [], 'finance', NOW, TODAY)!;
  const bullets = card.text.split('\n').filter((l) => l.startsWith('• '));
  assertEquals(bullets.length, 5, 'five bullets, never seven');
  assertStringIncludes(bullets[4], 'and 3 more in the dashboard');
});

Deno.test('a lone yellow gets its own sentence and its own Do, not a list of one', () => {
  const one = f({ key: 'V11', check_id: 'V11', severity: 'yellow', title: 'Concierge is not on auto', detail: { mode: 'suggest', since: '2026-10-09T20:00:00Z' } });
  const card = yellowCard([one], [], 'finance', NOW, TODAY)!;
  assertStringIncludes(card.text, 'The Concierge has been on suggest since 6 hours ago');
  assertEquals(card.text.split('\n').filter((l) => l.startsWith('• ')).length, 0);
  assertStringIncludes(card.text, 'Do: put the Concierge back on auto');
  assertEquals(card.ackKey, 'V11', 'one finding, one thing to acknowledge');
});

Deno.test('resolved findings are a footer, never a card of their own', () => {
  const resolved: Resolved[] = [
    { key: 'V3:x', title: 'Calendar hold with no live booking behind it', auto: true },
    { key: 'V5:y', title: 'Guest handoff open over 12 hours' },
  ];
  const cards = buildCards({ new: [], remind: [], resolved }, NOW, TODAY);
  assertEquals(cards.length, 1);
  assertStringIncludes(cards[0].text, 'These closed themselves; nothing to do for them.');
  assertStringIncludes(cards[0].text, 'Resolved: Calendar hold with no live booking behind it (closed itself); Guest handoff open over 12 hours');
});

Deno.test('a quiet run says nothing at all', () => {
  assertEquals(buildCards({ new: [], remind: [], resolved: [] }, NOW, TODAY).length, 0);
  assertEquals(buildCards({}, NOW, TODAY).length, 0);
});

Deno.test('a reminder is said as fully as the first time', () => {
  const cards = buildCards({ new: [], remind: [OVERLAP], resolved: [] }, NOW, TODAY);
  assertEquals(cards.length, 1);
  assertStringIncludes(cards[0].text, 'Ana Reyes');
});

Deno.test('V6 goes to OPS and the money findings do not follow it there', () => {
  const v6 = f({ key: 'V6:1', check_id: 'V6', severity: 'yellow', title: 'Arriving soon with no ID on file', detail: { booking: 'cccccccc-0000-4000-8000-000000000003', guest: 'Cara Lim', arrives: '2026-10-12' } });
  const v11 = f({ key: 'V11', check_id: 'V11', severity: 'yellow', title: 'Concierge is not on auto', detail: { mode: 'suggest', since: '2026-10-09T20:00:00Z' } });
  const cards = buildCards({ new: [v6, v11], remind: [], resolved: [{ key: 'V3:x', title: 'A hold' }] }, NOW, TODAY);
  const ops = cards.filter((c) => c.to === 'ops');
  const fin = cards.filter((c) => c.to === 'finance');
  assertEquals(ops.length, 1);
  assertEquals(fin.length, 1);
  assertStringIncludes(ops[0].text, 'Cara Lim arrives 12 Oct');
  assert(!ops[0].text.includes('Concierge'), 'OPS does not get the Concierge finding');
  assert(!ops[0].text.includes('Resolved:'), 'resolutions ride with Finance only');
  assertStringIncludes(fin[0].text, 'Resolved: A hold');
});

// The first live run, 2026-09-21 23:45Z, said this at Lloyd:
//   "ALERT · inventory quantities agree with movements"
// A health check's label is its PASSING assertion, so reusing it as an alert
// subject announces the opposite of what is wrong. These pin the fix.
Deno.test('a V10 card states the PROBLEM, never the check\'s pass-phrased label', () => {
  const failed = f({
    key: 'V10:inventory_ledger_consistent', check_id: 'V10', severity: 'red',
    title: 'Inventory quantities agree with movements',
    detail: { check: 'inventory_ledger_consistent', status: 'fail', n: 1, ran_at: '2026-10-10T01:00:00Z',
              d: [{ item: 'Liquid Hand Soap (Safeguard)', onHand: 1, lastMovement: 0 }] },
  });
  const card = redCard(failed, NOW);
  assert(!card.text.includes('quantities agree with movements'),
    `the pass-phrased label reached the card and reads as good news:\n${card.text}`);
  assertStringIncludes(card.text, '1 inventory item disagrees with its own last stock movement.');
  // and it names the row, so somebody can act without opening the dashboard
  assertStringIncludes(card.text, 'Liquid Hand Soap (Safeguard): counted 1, last movement said 0');
});

Deno.test('a V10 card names the rows behind the number', () => {
  const checkouts = f({
    key: 'V10:checkouts_cleaned', check_id: 'V10', severity: 'red', title: 'Checkouts (90 days) followed by a cleaning',
    detail: { check: 'checkouts_cleaned', status: 'fail', n: 2, d: [
      { code: 'HMYKNFRCFJ', guest: 'Nyke Perez', checkout: '2026-09-20' },
      { code: 'HM538AA4C4', guest: 'Bianca Dizon', checkout: '2026-08-24' }] },
  });
  const text = redCard(checkouts, NOW).text;
  assertStringIncludes(text, '2 checkouts in the last 90 days have no cleaning logged.');
  assertStringIncludes(text, 'Nyke Perez checked out 20 Sep');
  assert(!text.includes('HMYKNFRCFJ'), 'a confirmation code is an id, not something a person needs on a card');
});

// The first attempt at the fix read the amount off the WRONG level of the
// detail and printed a confident "disagree by PHP 0.00" - worse than saying
// nothing, because it claims the books balance when they do not.
Deno.test('the scalar checks print their real amount, never zero', () => {
  const totals = f({
    key: 'V10:payout_totals_agree', check_id: 'V10', severity: 'yellow', title: 'Reservation payouts equal payout e-mails plus adjustments',
    detail: { check: 'payout_totals_agree', status: 'warn', n: 0,
              d: { difference: 2590.78, adjustments: 3568.24, payoutEmails: 351199.65, reservationPayouts: 357358.67 } },
  });
  const cash = f({
    key: 'V10:ledger_position', check_id: 'V10', severity: 'yellow', title: 'Cash position',
    detail: { check: 'ledger_position', status: 'warn', n: 0,
              d: { net: 7704.52, income: 352979.65, drawings: 93159.60, expenses: 252115.53 } },
  });
  const text = yellowCard([totals, cash], [], 'finance', NOW, TODAY)!.text;
  assertStringIncludes(text, 'disagree by ₱2,590.78');
  assertStringIncludes(text, '₱7,704.52 unaccounted');
  assert(!text.includes('₱0.00'), `a zero amount on a card that exists BECAUSE the number is not zero:\n${text}`);
  assert(!text.includes('0 to look at'), 'these checks count nothing; their signal is the amount');
});

Deno.test('the accepted K16 finding still explains itself', () => {
  const accepted = f({
    key: 'V10:ledger_duplicates', check_id: 'V10', severity: 'yellow', title: 'Duplicate ledger rows',
    detail: { check: 'ledger_duplicates', status: 'warn', n: 2, accepted: true, accepted_at: '2026-09-14T03:00:00Z', ran_at: '2026-10-10T01:00:00Z',
              d: [{ n: 3, date: '2026-06-25', payee: 'Honey', amount: 650 }] },
  });
  const text = yellowCard([accepted], [], 'finance', NOW, TODAY)!.text;
  assertStringIncludes(text, '2 sets of duplicate ledger rows.');
  assertStringIncludes(text, 'gone through on 14 Sep');
});

Deno.test('the accepted K16 line never invents a date', () => {
  const accepted = f({
    key: 'V10:ledger_duplicates', check_id: 'V10', severity: 'yellow', title: 'Duplicate ledger rows',
    detail: { check: 'ledger_duplicates', status: 'warn', n: 2, accepted: true, ran_at: '2026-10-10T01:00:00Z', d: [{ n: 3, date: '2026-06-25', payee: 'Honey', amount: 650 }] },
  });
  const text = yellowCard([accepted], [], 'finance', NOW, TODAY)!.text;
  assertStringIncludes(text, 'This pair was gone through and is fine.');
  assert(!text.includes('14 Sep'));
});

Deno.test('a shared yellow card (2+ findings) carries the Open System link', () => {
  const text = yellowCard([f({ key: 'V10:a', check_id: 'V10', severity: 'yellow', title: 'a', detail: { check: 'ledger_duplicates', n: 1, d: [] } }),
    f({ key: 'V10:b', check_id: 'V10', severity: 'yellow', title: 'b', detail: { check: 'ledger_duplicates', n: 1, d: [] } })], [], 'finance', NOW, TODAY)!.text;
  assertStringIncludes(text, 'Open System: https://cascadereservations-del.github.io/Cascade-Staff/#system');
});

Deno.test('V10:stale says the numbers are old rather than repeating them as news', () => {
  const stale = f({ key: 'V10:stale', check_id: 'V10', severity: 'yellow', title: 'System health has not been run', detail: { last_run: '2026-10-03T02:00:00Z' } });
  const card = yellowCard([stale], [], 'finance', NOW, TODAY)!;
  assertStringIncludes(card.text, 'System health last ran 7 days ago');
  assertStringIncludes(card.text, 'Do: open Settings, System health, and run it.');
});

Deno.test('the ack hash fits a Telegram callback and survives the longest key there is', async () => {
  const h = await ackHash(OVERLAP.key);
  assertEquals(h.length, 16);
  assert(/^[0-9a-f]{16}$/.test(h));
  assert(new TextEncoder().encode(`vf:ack:${h}`).length <= 64, 'callback data must fit 64 bytes');
  assertEquals(h, await ackHash(OVERLAP.key), 'the same key always hashes the same way');
  assert(h !== await ackHash('V11'), 'different keys do not collide into one button');
});

Deno.test('every card asks for exactly one thing', () => {
  const v10 = f({ key: 'V10:payout_rows_linked', check_id: 'V10', severity: 'red', title: 'Payout e-mails linked to a stay', detail: { check: 'payout_rows_linked', status: 'fail', n: 1 } });
  const v6 = f({ key: 'V6:1', check_id: 'V6', severity: 'yellow', title: 'Arriving soon with no ID on file', detail: { guest: 'Cara Lim', arrives: '2026-10-12' } });
  for (const c of buildCards({ new: [OVERLAP, v10, v6], remind: [], resolved: [] }, NOW, TODAY)) {
    const dos = c.text.split('\n').filter((l) => l.startsWith('Do:'));
    assertEquals(dos.length, 1, `a card with ${dos.length} Do lines is a card with ${dos.length} instructions:
${c.text}`);
  }
});

Deno.test('a V10 card never prints its raw check key at a person', () => {
  const v10 = f({ key: 'V10:payout_rows_linked', check_id: 'V10', severity: 'red', title: 'Payout e-mails linked to a stay', detail: { check: 'payout_rows_linked', status: 'fail', n: 1 } });
  const text = redCard(v10, NOW).text;
  assert(!/^check /m.test(text), `a key=value line reached the card:
${text}`);
  assert(!text.includes('payout_rows_linked'), `the raw check key reached the card:
${text}`);
  assertStringIncludes(text, '1 payout e-mail is not linked to a stay.');
});

Deno.test('a list of V10 bullets does not repeat System health on every line', () => {
  const many: Finding[] = ['a', 'b', 'c'].map((k, i) =>
    f({ key: `V10:${k}`, check_id: 'V10', severity: 'yellow', title: `Check ${k}`, detail: { check: k, status: 'warn', n: i } }));
  const bullets = yellowCard(many, [], 'finance', NOW, TODAY)!.text.split('\n').filter((l) => l.startsWith('• '));
  assertEquals(bullets.length, 3);
  for (const b of bullets) assert(!b.includes('System health:'), `the shared prefix survived into a bullet: ${b}`);
});

Deno.test('no card shouts', () => {
  const cards = buildCards({ new: [OVERLAP], remind: [], resolved: [] }, NOW, TODAY);
  for (const c of cards) {
    assert(!/[a-z]!/i.test(c.text), `an exclamation crept into a card: ${c.text}`);
    assert(!/\b(URGENT|ASAP|IMMEDIATELY)\b/.test(c.text), 'cards state what happened; they do not shout');
  }
});

// SPEC-18 (D-211): the assertion that would have caught the first live card. Property, not wording:
// for EVERY health check, a failing card never quotes any three-word run of its own passing label,
// never shows the raw key, and always carries the number that caused it. A new check added to
// the SQL without a phrase here fails the count (14 after R3).
const SCALAR: Record<string, number> = { payout_totals_agree: 2590.78, ledger_position: 7704.52 };
Deno.test('no failing check ever quotes its own pass-phrased label, and every card carries its number', () => {
  assertEquals(HEALTH_KEYS.length, 14, 'health_checks_core_v10.sql defines eleven checks plus kpi_reconciled (s91) plus the two R3 cleaner-fee checks');
  for (const [check, label] of Object.entries(HEALTH_LABELS)) {
    const scalar = SCALAR[check] !== undefined;
    const detail = scalar
      ? { check, status: 'fail', n: 0, d: { difference: SCALAR[check], net: SCALAR[check] } }
      : { check, status: 'fail', n: 3, d: [] };
    const card = redCard(f({ key: `V10:${check}`, check_id: 'V10', severity: 'red', title: label, detail }), NOW);
    const words = label.toLowerCase().split(/\s+/);
    for (let i = 0; i + 2 < words.length; i++) {
      const run = words.slice(i, i + 3).join(' ');
      // A run of the label may survive only on a line that states a problem ("3 odd meter readings
      // have NOT been reviewed"). The 2026-09-21 card - "inventory quantities agree with movements,
      // 1 to look at" - has no such word on that line and fails here.
      for (const line of card.text.toLowerCase().split('\n')) {
        if (!line.includes(run)) continue;
        assert(/\b(not|no|never|disagree\w*|unaccounted|waiting|duplicate)\b/.test(line),
          `${check}: the pass-phrased label reached the card as good news ("${run}"):\n${card.text}`);
      }
    }
    assert(!card.text.includes(check), `${check}: raw check key on the card:\n${card.text}`);
    const expected = scalar ? SCALAR[check].toLocaleString('en-PH', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) : '3 ';
    assertStringIncludes(card.text, expected);
    assert(!/₱0\.00/.test(card.text), `${check}: a zero on a card that exists because the value is not zero:\n${card.text}`);
  }
});

// SPEC-19 (D-211): a money key that is missing renders no amount at all, never ₱0.00.
Deno.test('a missing money path drops the amount instead of printing a zero', () => {
  const gap = f({ key: 'V10:payout_totals_agree', check_id: 'V10', severity: 'red', title: 'x',
    detail: { check: 'payout_totals_agree', status: 'fail', n: 0, d: { reservationPayouts: 1, payoutEmails: 2 } } });
  const text = redCard(gap, NOW).text;
  assert(!/₱0\.00/.test(text), text);
  assertStringIncludes(text, 'Reservation payouts and payout e-mails disagree.');
  assert(!text.includes('adjustments'), text);
  const paid = f({ key: 'V10:completed_stays_paid', check_id: 'V10', severity: 'red', title: 'x',
    detail: { check: 'completed_stays_paid', status: 'fail', n: 1, d: [{ guest: 'Stanley Baldon', checkout: '2026-01-06' }] } });
  const t2 = redCard(paid, NOW).text;
  assertStringIncludes(t2, 'Stanley Baldon, out 6 Jan');
  assert(!/₱/.test(t2.split('\n').find((l) => l.includes('Stanley')) ?? ''), t2);
});

// SPEC-29 (D-232, inverting D-213): a missing report is missed-cleaning-alert's job in OPS. Here it
// stays yellow, and the urgency sort still puts the guest's name first.
Deno.test('a checkout with no cleaning stays yellow even inside 72 hours; V10:stale is red', () => {
  const recent = f({ key: 'V10:checkouts_cleaned', check_id: 'V10', severity: 'yellow', title: 'x',
    detail: { check: 'checkouts_cleaned', status: 'warn', n: 1, d: [{ guest: 'Nyke Perez', checkout: '2026-10-09' }] } });
  assertEquals(promoted(recent, NOW).severity, 'yellow');
  assertEquals(promoted(f({ key: 'V10:stale', check_id: 'V10', severity: 'yellow', title: 'x', detail: { last_run: null } }), NOW).severity, 'red');
  const cards = buildCards({ new: [recent] }, NOW, TODAY);
  assertEquals(cards.length, 1);
  assertStringIncludes(cards[0].text, 'ATTENTION');
  assertStringIncludes(cards[0].text, 'Nyke Perez checked out 9 Oct');
});

// SPEC-24 (D-235): an open V7 is one the verifier could NOT correct, so it names both sides.
Deno.test('V7 names the guest, the code, both date pairs and one Do, in Finance', () => {
  const v7 = f({ key: 'V7:HM8F54BR45', check_id: 'V7', severity: 'yellow', title: 'Calendar and reservation disagree on dates',
    detail: { code: 'HM8F54BR45', guest: 'Joseph Ewing', email_from: '2026-09-25', email_to: '2026-09-26',
      calendar_from: '2026-09-25', calendar_to: '2026-09-27', auto_safe: false } });
  const [card] = buildCards({ new: [v7] }, NOW, TODAY);
  assertEquals(card.to, 'finance');
  assertStringIncludes(card.text, 'Joseph Ewing, HM8F54BR45. The booking e-mail says 25 Sep to 26 Sep. The Airbnb calendar says 25 Sep to 27 Sep.');
  assertStringIncludes(card.text, 'airbnb.com/hosting/reservations/details/HM8F54BR45');
  assertEquals(card.text.match(/^Do: /gm)?.length, 1, card.text);
  assert(!/\w+=\S/.test(card.text), 'no key=value dump');
});

Deno.test('a V7 corrected by the verifier is only a Resolved line', () => {
  const [card] = buildCards({ resolved: [{ key: 'V7:HM8F54BR45', title: 'Reservation dates corrected from the Airbnb calendar', auto: true }] }, NOW, TODAY);
  assertStringIncludes(card.text, 'Resolved: Reservation dates corrected from the Airbnb calendar (closed itself)');
});

Deno.test('V7b and V13 read as sentences with one Do', () => {
  const v7b = f({ key: 'V7b:uid@airbnb.com', check_id: 'V7b', severity: 'yellow', title: 'Airbnb stay with no booking e-mail',
    detail: { uid: 'uid@airbnb.com', code: 'HMABCDEFGH', from: '2026-09-27', to: '2026-09-28', since: '2026-09-22T05:00:00Z' } });
  const t = buildCards({ new: [v7b] }, NOW, TODAY)[0].text;
  assertStringIncludes(t, 'An Airbnb stay 27 Sep to 28 Sep has no booking e-mail after 24 hours.');
  assertStringIncludes(t, 'Code HMABCDEFGH, first seen 22 Sep.');
  assertStringIncludes(t, 'Do: check the cascadereservations inbox for the confirmation, or the reservation on Airbnb.');
  const v13 = f({ key: 'V13', check_id: 'V13', severity: 'red', title: 'Model budget nearly used up', detail: { left_pct: 15, limit: 1 } });
  const c13 = redCard(v13, NOW);
  assertEquals(c13.to, 'finance');
  assertStringIncludes(c13.text, "Only 15% of today's USD 1.00 model budget is left.");
  assertEquals(c13.text.match(/^Do: /gm)?.length, 1, c13.text);
});

Deno.test('yellows sort by urgency before the cap: a date inside 7 days comes first', () => {
  const payout = f({ key: 'V10:completed_stays_paid', check_id: 'V10', severity: 'yellow', title: 'x',
    detail: { check: 'completed_stays_paid', status: 'warn', n: 1, d: [{ guest: 'Stanley Baldon', checkout: '2026-01-06', payout: 1309.02 }] } });
  const fee = f({ key: 'V10:cleaner_fees_settled', check_id: 'V10', severity: 'yellow', title: 'x',
    detail: { check: 'cleaner_fees_settled', status: 'warn', n: 1, d: [{ guest: 'Honey', cleaned: '2026-10-08', fee: 650 }] } });
  const meters = f({ key: 'V10:meter_readings_reviewed', check_id: 'V10', severity: 'yellow', title: 'x',
    detail: { check: 'meter_readings_reviewed', status: 'warn', n: 3, d: [{ recorded: '2026-02-25' }] } });
  const sorted = [payout, meters, fee].sort(byUrgency(NOW)).map((x) => x.key);
  assertEquals(sorted, ['V10:cleaner_fees_settled', 'V10:meter_readings_reviewed', 'V10:completed_stays_paid']);
});

Deno.test('D-227: V13 reads limit_remaining, red under 20% or when refused, in 5% steps', () => {
  assertEquals(budgetFinding({ status: 200, limit: 1, remaining: 0.5 }), null);
  assertEquals(budgetFinding({ status: 200, limit: 1, remaining: 0.2 }), null, 'exactly 20% left is fine');
  assertEquals(budgetFinding({ status: 200, limit: 1, remaining: 0.17 })?.detail, { left_pct: 15, limit: 1 });
  assertEquals(budgetFinding({ status: 200, limit: 1, remaining: 0.16 })?.detail, { left_pct: 15, limit: 1 }, 'same step, same detail: an ack holds');
  assertEquals(budgetFinding({ status: 200, limit: null, remaining: null }), null, 'no limit, nothing to measure');
  assertEquals(budgetFinding({ status: 503, limit: null, remaining: null }), null, 'an outage is not a budget alarm');
  assertEquals(budgetFinding({ status: 401, limit: null, remaining: null })?.title, 'Model key refused');
});

// D-315: paid-with-no-ledger (fail) and unpaid-over-14-days (warn) are different problems with different people to act.
Deno.test('cleaner_fees_settled: a paid fee with no ledger row and an overdue clean read differently', () => {
  const defect = f({ key: 'V10:cleaner_fees_settled', check_id: 'V10', severity: 'red', title: 'x',
    detail: { check: 'cleaner_fees_settled', status: 'fail', n: 2, d: [
      { guest: 'Dale', cleaned: '2026-10-01', fee: 650, paid: '2026-10-05' },
      { guest: 'Joseph Ewing', cleaned: '2026-09-20', fee: null, paid: null },
    ] } });
  const t = redCard(defect, NOW).text;
  assertStringIncludes(t, '1 cleaning fee marked paid with no ledger transaction; 1 clean unpaid for more than two weeks.');
  assertStringIncludes(t, 'Dale on 1 Oct, ₱650.00, paid 5 Oct');
  assertStringIncludes(t, 'Joseph Ewing on 20 Sep\n');
  assert(!t.includes(HEALTH_LABELS.cleaner_fees_settled), t);

  const late = f({ key: 'V10:cleaner_fees_settled', check_id: 'V10', severity: 'yellow', title: 'x',
    detail: { check: 'cleaner_fees_settled', status: 'warn', n: 2, d: [{ guest: 'Dale', cleaned: '2026-09-20', fee: null, paid: null }, { guest: 'Ana', cleaned: '2026-09-21', fee: 650, paid: null }] } });
  const y = yellowCard([late], [], 'finance', NOW, TODAY)!.text;
  assertStringIncludes(y, '2 cleans unpaid for more than two weeks.');
  assert(!y.includes('marked paid'), y);
});

Deno.test('s77 V1m: our own Airbnb block running past a direct stay says so, not "two stays"', () => {
  const v1m = f({ key: 'V1m:deb2a3ae-9431-4636-b293-a1c51cb7e8df', check_id: 'V1', severity: 'yellow', title: 'Airbnb block runs past the direct stay',
    detail: { block: 'deb2a3ae-9431-4636-b293-a1c51cb7e8df', guest: 'Angeleen V.', stay_from: '2026-10-08', stay_to: '2026-10-11', block_from: '2026-10-08', block_to: '2026-10-12' } });
  const text = yellowCard([v1m], [], 'finance', NOW, TODAY)!.text;
  assertStringIncludes(text, 'covers nights outside their stay');
  assertStringIncludes(text, 'cut the block back to 8 Oct to 11 Oct');
  assert(!text.includes('Two stays are booked'), 'never the overlap headline');
  const red = redCard({ ...v1m, severity: 'red' }, NOW);
  assert(!red.text.includes('Hello'), 'even as a red card, V1m never offers a guest message');
  assertEquals(red.to, 'finance', 'V1m goes to the owner group, never OPS');
  assertStringIncludes(redCard(OVERLAP, NOW).text, 'Two stays are booked', 'a real overlap keeps its headline');
});

Deno.test('s78 V8: one receipt on two live bookings names both, how they match, and one Do, in Finance', () => {
  const v8 = f({ key: ['V8', 'aaaaaaaa-0000-4000-8000-000000000001', 'bbbbbbbb-0000-4000-8000-000000000002'].join(':'), check_id: 'V8', severity: 'red',
    title: 'One receipt on two bookings',
    detail: { match: ['image', 'reference'], reference: '1012345678901', amount: 1750,
      a: { booking: 'aaaaaaaa-0000-4000-8000-000000000001', guest: 'Ana Reyes', status: 'confirmed', from: '2026-10-20', to: '2026-10-22' },
      b: { booking: 'bbbbbbbb-0000-4000-8000-000000000002', guest: 'Ben Cruz', status: 'pending', from: '2026-11-02', to: '2026-11-04' } } });
  const [card, ...rest] = buildCards({ new: [v8], remind: [], resolved: [] }, NOW, TODAY);
  assertEquals(rest.length, 0, 'one red finding, one card');
  assertEquals(card.to, 'finance', 'money goes to Finance, never OPS');
  assertEquals(card.ackKey, v8.key);
  assertStringIncludes(card.text, 'The same payment receipt is on two live bookings, Ana Reyes and Ben Cruz');
  assertStringIncludes(card.text, 'Matched on the same image, the same reference 1012345678901');
  assertStringIncludes(card.text, 'Ben Cruz · pending · 2 Nov to 4 Nov · id BBBBBBBB');
  assertEquals(card.text.split('\n').filter((l) => l.startsWith('Do:')).length, 1, 'exactly one Do');
  assertStringIncludes(card.text, 'bookings');
  assert(!/[a-z]!/i.test(card.text), 'no exclamation');
  const amountOnly = redCard({ ...v8, detail: { ...v8.detail, match: ['amount_time'], reference: null } }, NOW).text;
  assertStringIncludes(amountOnly, 'Matched on the same amount uploaded within 30 minutes');
  assert(!amountOnly.includes('reference null'), 'a missing reference is not printed');
});

Deno.test('s91 V19: a KPI that does not reconcile goes to Finance only, with PHP to 2 decimals and one Do', () => {
  const red = f({ key: 'V19:2026-09-01:accommodation_revenue', check_id: 'V19', severity: 'red', title: 'KPI does not reconcile',
    detail: { month: '2026-09-01', metric: 'accommodation_revenue', shown: 9580, recomputed: 9680, diff: 100 } });
  const c = redCard(red, NOW);
  assertEquals(c.to, 'finance');
  assertStringIncludes(c.text, 'accommodation revenue for Sep 2026 shows PHP 9,580.00 but the books give PHP 9,680.00 (difference PHP 100.00).');
  assertStringIncludes(c.text, "Do: open Insights for the same month. Do not quote this month's KPIs until the verifier is green.");
  const hyg = f({ key: 'V19:hygiene:confirmed_estimates_dead', check_id: 'V19', severity: 'yellow', title: 'KPI does not reconcile', detail: { metric: 'confirmed_estimates_dead', n: 1 } });
  assertStringIncludes(yellowCard([hyg], [], 'finance', NOW, TODAY)!.text, '1 confirmed income estimate still counts');
});

Deno.test('s91 V19 hygiene: plural agrees with n', () => {
  const h = f({ key: 'V19:hygiene:split_payout_stays', check_id: 'V19', severity: 'yellow', title: 'KPI does not reconcile', detail: { metric: 'split_payout_stays', n: 3 } });
  assertStringIncludes(yellowCard([h], [], 'finance', NOW, TODAY)!.text, '3 stays are paid by more than one payout e-mail');
});

// ── S115: V20 cleaner advances, V21 calendar vs reservation, V22 provider credit ──
const REF = '6ff96a06-0000-4000-8000-000000000001';
const v20 = (kind: string, sev: 'red' | 'yellow', extra: Record<string, unknown> = {}) =>
  f({ key: `V20:${kind}:${REF}`, check_id: 'V20', severity: sev, title: 'Cleaner advance', detail: { ref: REF, date: '2026-11-07', payee: 'Honey', ...extra } });
const v21 = (kind: string, sev: 'red' | 'yellow') =>
  f({ key: `V21:${kind}:11111111-0000-4000-8000-000000000009`, check_id: 'V21', severity: sev, title: 'Calendar', detail: { event: '11111111-0000-4000-8000-000000000009', guest: 'Ana Reyes', from: '2026-11-20', to: '2026-11-22', code: 'HMABC123' } });
const V22 = f({ key: 'V22:credit_gone:gemini', check_id: 'V22', severity: 'red', title: 'Credit', detail: { provider: 'gemini', since: '2026-11-08T17:00:00Z', features: ['the ID face box', 'guest details', 'meter readings', 'Power Watch'] } });

Deno.test('V20 keys: Finance except report_no_stay, which goes to OPS', () => {
  for (const k of ['advance_no_stay', 'paid_no_link', 'session_twice']) assertEquals(redCard(v20(k, 'red'), NOW).to, 'finance');
  const ops = buildCards({ new: [f({ key: 'V20:report_no_stay:s1', check_id: 'V20', severity: 'yellow', title: 'Report', detail: { date: '2026-11-07', session: 'abcdef12-0', payee: 'Honey' } })], remind: [], resolved: [] }, NOW, TODAY);
  assertEquals(ops.length, 1);
  assertEquals(ops[0].to, 'ops');
  assertStringIncludes(ops[0].text, 'matches no confirmed stay');
  assert(!/PHP|₱/.test(ops[0].text), 'OPS card must show no money');
  const fin = buildCards({ new: [v20('stuck_paying', 'yellow')], remind: [], resolved: [] }, NOW, TODAY);
  assertEquals(fin[0].to, 'finance');
  assertStringIncludes(fin[0].text, 'stuck on paying');
});

Deno.test('V20:paid_no_link names who, which day, and what to do', () => {
  const t = redCard(v20('paid_no_link', 'red', { session: 'abcdef12-0' }), NOW).text;
  assertStringIncludes(t, 'Honey was paid ahead for 7 Nov');
  assertStringIncludes(t, 'ask for the report for 7 Nov');
  assertStringIncludes(t, 'request 6FF96A06');
});

Deno.test('V20 advance_no_stay and session_twice read as sentences', () => {
  assertStringIncludes(redCard(v20('advance_no_stay', 'red'), NOW).text, 'no confirmed stay checks out that day');
  assertStringIncludes(redCard(v20('session_twice', 'red'), NOW).text, 'may be paid twice');
});

Deno.test('V21 goes to OPS, names the guest and dates, links the Airbnb reservation', () => {
  const red = buildCards({ new: [v21('confirmed_cancelled', 'red')], remind: [], resolved: [] }, NOW, TODAY);
  assertEquals(red[0].to, 'ops');
  assertStringIncludes(red[0].text, 'Ana Reyes is confirmed on our calendar for 20 Nov to 22 Nov');
  assertStringIncludes(red[0].text, 'airbnb.com/hosting/reservations/details/HMABC123');
  const yel = buildCards({ new: [v21('block_named', 'yellow')], remind: [], resolved: [] }, NOW, TODAY);
  assertEquals(yel[0].to, 'ops');
  assertStringIncludes(yel[0].text, 'still blocks 20 Nov to 22 Nov in the name of Ana Reyes');
});

Deno.test('V22 says the credit is gone, since when, and what stops working', () => {
  const c = redCard(V22, NOW);
  assertEquals(c.to, 'finance');
  assertStringIncludes(c.text, 'Gemini has refused every paid call since 9 Nov: the credit is used up.');
  assertStringIncludes(c.text, 'the ID face box, guest details, meter readings and Power Watch.');
  assertStringIncludes(c.text, 'Do: top up the Gemini credit');
});

Deno.test('V20:paid_no_link uses report_date when present', () => {
  const t = redCard(v20('paid_no_link', 'red', { report_date: '2026-11-08' }), NOW).text;
  assertStringIncludes(t, 'the report on file is for 8 Nov');
  assertStringIncludes(t, 'move the line to 8 Nov or ask for the 7 Nov report');
});

Deno.test('V20/V21/V22 with empty detail leave no gaps, double spaces or undefined', () => {
  const fs = [
    ...['advance_no_stay', 'paid_no_link', 'stuck_paying', 'session_twice'].map((k) => f({ key: `V20:${k}:x`, check_id: 'V20', severity: 'red', title: 'T', detail: {} })),
    f({ key: 'V20:report_no_stay:x', check_id: 'V20', severity: 'yellow', title: 'T', detail: {} }),
    f({ key: 'V21:confirmed_cancelled:x', check_id: 'V21', severity: 'red', title: 'T', detail: {} }),
    f({ key: 'V21:block_named:x', check_id: 'V21', severity: 'yellow', title: 'T', detail: {} }),
    f({ key: 'V22:credit_gone:x', check_id: 'V22', severity: 'red', title: 'T', detail: {} }),
  ];
  for (const x of fs) {
    const c = x.severity === 'red' ? redCard(x, NOW).text : buildCards({ new: [x], remind: [], resolved: [] }, NOW, TODAY)[0].text;
    for (const bad of ['  ', ' ,', ' .', 'undefined', 'null', ' to  ', 'since :']) assert(!c.includes(bad), `${x.key} has "${bad}": ${c}`);
    assert(!/(^|\n)id( |$)/.test(c), `${x.key} has bare id`);
  }
  assertStringIncludes(redCard(fs[0], NOW).text, 'A cleaner has an advance line for that day');
  assertStringIncludes(redCard(fs[2], NOW).text, 'for the cleaner has been stuck');
  assertStringIncludes(redCard(fs[7], NOW).text, 'refused every paid call since recently');
});

Deno.test('V23 meter chain: Finance, yellow, says which checkout and both values, tells what to do', () => {
  const x = f({ key: 'V23:meter_chain:r1', check_id: 'V23', severity: 'yellow', title: 'Meter chain', detail: { reading: 4210, checkout: '2026-11-07', prev: 4100, expected_prev: 4050 } });
  const c = buildCards({ new: [x], remind: [], resolved: [] }, NOW, TODAY);
  assertEquals(c.length, 1);
  assertEquals(c[0].to, 'finance');
  assertStringIncludes(c[0].text, 'A meter reading does not follow the one before it, the checkout of 7 Nov.');
  assertStringIncludes(c[0].text, 'This reading is 4210. The reading before it is 4100, but this one says it started from 4050.');
  assertStringIncludes(c[0].text, 'open the meter readings card and correct or flag the reading; the KPI charts leave it out until then.');
  const e = buildCards({ new: [f({ key: 'V23:meter_chain:r2', check_id: 'V23', severity: 'yellow', title: 'T', detail: {} })], remind: [], resolved: [] }, NOW, TODAY)[0].text;
  for (const bad of ['  ', ' ,', ' .', 'undefined', 'null']) assert(!e.includes(bad), `"${bad}" in ${e}`);
  assertStringIncludes(e, 'The values it should follow on from are not on record.');
});

Deno.test('R1: a red card says how to accept it for good and flags itself red; a yellow card does neither', () => {
  const red = redCard(OVERLAP, NOW);
  assertEquals(red.red, true);
  assert(red.text.trimEnd().endsWith('To accept it for good, give a reason in the Staff app, System.'), 'the line is last');
  const yellow = yellowCard([f({ key: 'V11', check_id: 'V11', severity: 'yellow', title: 'x' })], [], 'ops', NOW, TODAY);
  assertEquals(yellow?.red, undefined);
  assert(!yellow?.text.includes('accept it for good'));
});

Deno.test('R1: the button text and the tap reply follow the severity (red = Snooze 3 days)', async () => {
  const idx = await Deno.readTextFile(new URL('./index.ts', import.meta.url));
  assertStringIncludes(idx, "c.red ? '😴 Snooze 3 days' : '🙈 Known, stop reminding'");
  const tg = await Deno.readTextFile(new URL('../telegram-expense/index.ts', import.meta.url));
  assertStringIncludes(tg, 'Snoozed for 3 days.');
  assertStringIncludes(tg, "p_key:key");
});

// R3 edge: ledger_duplicates is kind-aware and the two new cleaner-fee checks print their own rows.
const v10 = (check: string, status: string, d: unknown, n = 1) =>
  f({ key: `V10:${check}`, check_id: 'V10', severity: status === 'fail' ? 'red' : 'yellow', title: 'x', detail: { check, status, n, d } });
const textOf = (x: Finding) => (x.severity === 'red' ? redCard(x, NOW) : yellowCard([x], [], 'finance', NOW, TODAY)!).text;
const DUP = { kind: 'duplicate', identity: 'a', source: 'airbnb_payout_email', ref: 'HM123', n: 2, ids: ['1', '2'] };
const ALIKE = { kind: 'lookalike', identity: 'b', source: 'manual', date: '2026-06-25', amount: 650, payee: 'Honey', type: 'expense', n: 2, ids: ['3', '4'] };

Deno.test('R3 ledger_duplicates: a true duplicate and a look-alike read differently', () => {
  const dup = textOf(v10('ledger_duplicates', 'fail', [DUP]));
  assertStringIncludes(dup, 'Same payment recorded twice: Airbnb payout ref HM123, 2 rows');
  const alike = textOf(v10('ledger_duplicates', 'warn', [ALIKE]));
  assertStringIncludes(alike, 'Two rows look alike: 25 Jun, \u20b1650.00, Honey; check they are not the same payment');
  const mixed = textOf(v10('ledger_duplicates', 'fail', [DUP, ALIKE], 2));
  assertStringIncludes(mixed, 'Same payment recorded twice');
  assertStringIncludes(mixed, 'Two rows look alike');
  assertStringIncludes(mixed, '1 payment is recorded twice; 1 set of rows looks alike.');
});

Deno.test('R3 ledger_duplicates: at most three groups, then +N more', () => {
  const t = textOf(v10('ledger_duplicates', 'fail', [1, 2, 3, 4, 5].map((i) => ({ ...DUP, ref: `R${i}` })), 5));
  for (const i of [1, 2, 3]) assertStringIncludes(t, `ref R${i},`);
  assert(!t.includes('ref R4'), t);
  assertStringIncludes(t, '+2 more');
});

Deno.test('R3 cleaner_fee_dated_by_checkout: one line per fee', () => {
  const t = textOf(v10('cleaner_fee_dated_by_checkout', 'warn', [{ session: 's', txn: 't', expected: '2026-06-25', ledger: '2026-06-15', amount: 650 }]));
  assertStringIncludes(t, 'Fee \u20b1650.00 dated 15 Jun, stay checked out 25 Jun');
  assertStringIncludes(t, 'cleaner fee is not dated by the stay');
});

Deno.test('R3 cleaner_fees_all_months: one line per month', () => {
  const t = textOf(v10('cleaner_fees_all_months', 'warn', [{ month: '2026-10', ledger: 1300, sessions: 1950, diff: -650 }], 1));
  assertStringIncludes(t, 'Oct 2026: ledger \u20b11,300.00, reports \u20b11,950.00');
});

Deno.test('R3 V10 cards do not throw on empty or malformed d', () => {
  for (const check of ['ledger_duplicates', 'cleaner_fee_dated_by_checkout', 'cleaner_fees_all_months']) {
    for (const d of [[], null, undefined, 'x', {}, [null, 7, 'x'], [{}], [{ kind: 'duplicate' }, { kind: 'lookalike' }]]) {
      const t = textOf(v10(check, 'warn', d));
      for (const bad of ['undefined', 'NaN', '[object']) assert(!t.includes(bad), `${check} ${JSON.stringify(d)}: ${t}`);
    }
  }
});

const UUID = /[0-9a-f]{8}-[0-9a-f]{4}-/i;
Deno.test('R3 fix: a cleaner-fee duplicate shows no uuid and no ref; the sentence has none either', () => {
  const row = { kind: 'duplicate', identity: 'x', source: 'cleaner_fee', ref: 'cleanfee:0a1b2c3d-1111-4222-8333-444455556666', n: 2, ids: ['1', '2'] };
  const x = v10('ledger_duplicates', 'fail', [row]);
  const t = textOf(x);
  assertStringIncludes(t, 'Same payment recorded twice: Cleaner fee, 2 rows share one reference');
  assert(!UUID.test(t) && !t.includes('cleanfee:'), t);
  const sentence = problemSentence('ledger_duplicates', 1, { d: [row] });
  assert(!UUID.test(sentence) && !sentence.includes('cleanfee:'), sentence);
  assertStringIncludes(textOf(v10('ledger_duplicates', 'fail', [{ ...row, source: 'manual', ref: 'claim:abc' }])), 'Ledger, 2 rows share one reference');
});

Deno.test('R3 fix: look-alike group of 3, no-kind sentence unchanged, fee row without a date skipped', () => {
  assertStringIncludes(textOf(v10('ledger_duplicates', 'warn', [{ ...ALIKE, n: 3 }])), '3 rows look alike: 25 Jun');
  assertEquals(problemSentence('ledger_duplicates', 2, { d: [{ n: 3, date: '2026-06-25' }] }), '2 sets of duplicate ledger rows.');
  const t = textOf(v10('cleaner_fee_dated_by_checkout', 'warn', [{ ledger: '2026-06-15', amount: 650 }, { expected: '2026-06-25', ledger: '2026-06-15', amount: 650 }]));
  assertEquals(t.split('Fee \u20b1650.00').length - 1, 1, t);
});
