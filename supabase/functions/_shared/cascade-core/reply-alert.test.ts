// deno test --no-lock --node-modules-dir=auto --allow-env --allow-read _shared/cascade-core/reply-alert.test.ts
// D-472 contract sections 1-3: the alert rule edge by edge (hand-computed times), the claim key, the lock-screen words, the Telegram words. Frozen clock: NOW below.
import { assert, assertEquals, assertFalse } from 'jsr:@std/assert@1';
import { maskMoney } from '../ops-money.ts';
import { alertClaimKey, alertDecision, ALERT_PUSH, alertPushBody, alertTelegramText, alertTgClaimKey, bounded, claimKeyOf, echoClaimKey, firstName, manilaClock, openDatesLine, bookedNightsOf, openNightsWindow, readOpenDatesLine, OPEN_NIGHTS_NONE, quoteLine, validGuestAt, type AlertTurn } from './reply-alert.ts';

const NOW = Date.UTC(2026, 11, 4, 0, 5, 30); // 2026-12-04 00:05:30Z = 8:05 am Manila
const G = '2026-12-04T00:00:00.000Z';            // the last guest turn: 5 min 30 s before NOW
const GMS = Date.parse(G);
const guest = (at = G): AlertTurn => ({ role: 'guest', text: 'Available Dec 14 to 16?', at });
const bot = (at: string): AlertTurn => ({ role: 'bot', text: 'Yes po', at });
const OLD = '2026-12-03T23:00:00.000Z'; // a guest turn 65 min before NOW: lets prevHostAt sit up to 10 min before NOW and still be after the guest turn
const iso = (ms: number) => new Date(ms).toISOString();
const decide = (o: Partial<{ psid: string; prevHostAt: string | null | undefined; history: AlertTurn[] | null | undefined; nowMs: number }> = {}) =>
  alertDecision(o.psid ?? '6543210', { prevHostAt: 'prevHostAt' in o ? o.prevHostAt : null, history: 'history' in o ? o.history : [guest()], nowMs: o.nowMs ?? NOW });

Deno.test('first reply: the last turn is a guest turn and no person has answered (null) -> guest_answered with guest_at = the guest turn in ms', () => {
  assertEquals(decide(), { kind: 'guest_answered', guestAt: GMS });
});
Deno.test('first reply to a NEW guest message: a person answered earlier than the guest turn -> guest_answered', () => {
  assertEquals(decide({ prevHostAt: iso(GMS - 3_600_000) }), { kind: 'guest_answered', guestAt: GMS });
  assertEquals(decide({ prevHostAt: iso(GMS - 1) })?.kind, 'guest_answered');
});
Deno.test('first reply but Cassy (a bot turn) already answered the guest: the last turn is not a guest turn -> nothing', () => {
  assertEquals(decide({ history: [guest(), bot('2026-12-04T00:00:05.000Z')] }), null);
});
Deno.test('reply_twice: a person answered after the guest turn, now - prevHostAt in (20 s, 10 min]', () => {
  const prev = (agoMs: number) => iso(NOW - agoMs);
  assertEquals(decide({ prevHostAt: prev(21_000) }), { kind: 'reply_twice', guestAt: GMS });
  assertEquals(decide({ prevHostAt: prev(60_000), history: [guest(), bot(prev(60_000))] }), { kind: 'reply_twice', guestAt: GMS });
  assertEquals(decide({ prevHostAt: prev(600_000), history: [guest(OLD)] }), { kind: 'reply_twice', guestAt: Date.parse(OLD) }); // exactly 10 min: still inside (at most 10 min)
});
Deno.test('20 s or less is one person sending bubbles: nothing', () => {
  assertEquals(decide({ prevHostAt: iso(NOW - 20_000) }), null); // exactly 20 s
  assertEquals(decide({ prevHostAt: iso(NOW - 5_000) }), null);
  assertEquals(decide({ prevHostAt: iso(NOW) }), null);
});
Deno.test('more than 10 minutes: nothing', () => {
  assertEquals(decide({ prevHostAt: iso(NOW - 600_001), history: [guest(OLD)] }), null);
  assertEquals(decide({ prevHostAt: iso(NOW - 3_600_000), history: [guest('2026-12-03T22:00:00.000Z')] }), null);
});
Deno.test('prevHostAt at exactly the guest turn counts as answered already (at or after)', () => {
  assertEquals(decide({ prevHostAt: G, nowMs: GMS + 30_000 })?.kind, 'reply_twice');
});
Deno.test('no guest turn at all (empty history, only bot turns): nothing', () => {
  assertEquals(decide({ history: [] }), null);
  assertEquals(decide({ history: [bot('2026-12-04T00:00:00.000Z')], prevHostAt: iso(NOW - 60_000) }), null);
});
Deno.test('a probe: psid never fires', () => {
  assertEquals(decide({ psid: 'probe:abcdef12' }), null);
  assertEquals(decide({ psid: '' }), null);
});
Deno.test('a failed read, a missing last_host_at column or any error: nothing fires (undefined state, bad history, bad dates, throwing input)', () => {
  assertEquals(decide({ prevHostAt: undefined }), null);
  assertEquals(decide({ history: undefined }), null);
  assertEquals(decide({ history: null }), null);
  assertEquals(decide({ history: 'nope' as unknown as AlertTurn[] }), null);
  assertEquals(decide({ prevHostAt: 'not a date' }), null);
  assertEquals(decide({ history: [{ role: 'guest', text: 'x', at: 'garbage' }] }), null);
  assertEquals(decide({ nowMs: NaN }), null);
  const throwing = new Proxy([], { get() { throw new Error('boom'); } }) as unknown as AlertTurn[];
  assertEquals(decide({ history: throwing }), null);
});
Deno.test('the last guest turn is the one that counts (an older guest turn does not move guest_at)', () => {
  const older = '2026-12-03T10:00:00.000Z';
  const d = decide({ history: [guest(older), bot('2026-12-03T10:01:00.000Z'), guest()] });
  assertEquals(d, { kind: 'guest_answered', guestAt: GMS });
});

Deno.test('claim key is <kind>:<psid>:<guest_at>', () => {
  assertEquals(alertClaimKey('guest_answered', '6543210', GMS), `guest_answered:6543210:${GMS}`);
  assertEquals(alertClaimKey('reply_twice', 'p1', 1_764_806_400_000), 'reply_twice:p1:1764806400000');
});
Deno.test('push body is exactly kind, psid, guest_at; guest_at validates as an integer epoch in ms', () => {
  assertEquals(alertPushBody('reply_twice', 'p1', GMS), { kind: 'reply_twice', psid: 'p1', guest_at: GMS });
  assertEquals(Object.keys(alertPushBody('guest_answered', 'p1', GMS)), ['kind', 'psid', 'guest_at']);
  assert(validGuestAt(GMS));
  for (const bad of [1.5, '1764806400000', null, undefined, NaN, Infinity, 0, -5, 1_764_806_400, 99_999_999_999_999]) assertFalse(validGuestAt(bad), String(bad));
});
Deno.test('lock-screen words are word for word the contract and carry no name, contact, text or amount', () => {
  assertEquals(ALERT_PUSH.guest_answered, { title: '💬 A guest has been answered', body: 'Please read the reply before adding another.' });
  assertEquals(ALERT_PUSH.reply_twice, { title: '⚖️ Two replies were sent', body: 'Please check that both say the same thing.' });
  for (const v of Object.values(ALERT_PUSH)) assert(!/\d|@|₱|PHP/.test(v.title + v.body));
});

Deno.test('Telegram guest_answered: first name, Manila h:mm am, source line and the quote', () => {
  assertEquals(manilaClock(NOW), '8:05 am');
  assertEquals(manilaClock(Date.UTC(2026, 11, 4, 4, 0, 0)), '12:00 pm');
  assertEquals(manilaClock(Date.UTC(2026, 11, 3, 16, 9, 0)), '12:09 am');
  assertEquals(manilaClock(Date.UTC(2026, 11, 4, 13, 30, 0)), '9:30 pm');
  const t = alertTelegramText('guest_answered', { nowMs: NOW, guestName: 'Heather Smith', text: 'Upon checking, our next available dates are open.', source: { page: true } });
  assertEquals(t, '💬 GUEST\n\n💬 Replied to Heather, 8:05 am\nFrom the Page inbox\n“Upon checking, our next available dates are open.”');
});
Deno.test('Telegram: Telegram or Staff app sender is named; no known name is "a guest"', () => {
  const t = alertTelegramText('guest_answered', { nowMs: NOW, guestName: null, text: 'Hello', source: { staff: 'Lloyd' } });
  assert(t.includes('💬 Replied to a guest, 8:05 am\nFrom Lloyd\n“Hello”'), t);
  assertEquals(firstName('  '), 'a guest');
  assertEquals(firstName(undefined), 'a guest');
});
Deno.test('Telegram: no text means no quote line; a cut text ends with … and a short one does not; 60 characters exactly', () => {
  const none = alertTelegramText('guest_answered', { nowMs: NOW, guestName: 'Ana', text: '', source: { page: true } });
  assertEquals(none, '💬 GUEST\n\n💬 Replied to Ana, 8:05 am\nFrom the Page inbox');
  assertEquals(quoteLine('x'.repeat(60)), `“${'x'.repeat(60)}”`);
  assertEquals(quoteLine('x'.repeat(61)), `“${'x'.repeat(60)}…”`);
  assertEquals(quoteLine(null), '');
  assertEquals(quoteLine('a   b\n c'), '“a b c”');
});
Deno.test('Telegram: the quote is masked (an amount never reaches OPS) and the cut happens after the mask', () => {
  const t = alertTelegramText('guest_answered', { nowMs: NOW, guestName: 'Ana', text: 'The total is ₱12,500 for the weekend, deposit ₱5,000 today.', source: { page: true } });
  assert(!/12,500|5,000|12500/.test(t), t);
});
Deno.test('Telegram reply_twice: second reply line and the contract sentence', () => {
  assertEquals(alertTelegramText('reply_twice', { nowMs: NOW + 60_000, guestName: 'Ana', text: 'secret ₱5,000', source: { page: true } }), '💬 GUEST\n\n⚖️ A second reply, 8:06 am\nPlease check that both say the same thing.');
});


// ---- fix round (contract section 7): the quote hides phones, emails and runs of 4+ digits; the cut is by code points; claims; bounded reads ----
Deno.test('s7 quote: "Door code is 4829" and "Your PIN: 482913" never reach OPS', () => {
  assertEquals(quoteLine('Door code is 4829'), '“Door code is [hidden]”');
  assertEquals(quoteLine('Your PIN: 482913'), '“Your PIN: [hidden]”');
});
Deno.test('s7 quote: a phone number in any spacing, and an email, are hidden', () => {
  assertEquals(quoteLine('Call 0917 123 4567 po'), '“Call [hidden] po”');
  assertEquals(quoteLine('Call 0917-123-4567'), '“Call [hidden]”');
  assertEquals(quoteLine('Call +63 917 123 4567.'), '“Call [hidden].”');
  assertEquals(quoteLine('Send it to maria.cruz+stay@example.com please'), '“Send it to [hidden] please”');
  const t = alertTelegramText('guest_answered', { nowMs: NOW, guestName: 'Ana', text: 'Door code is 4829, call 0917 123 4567 or mail a@b.co', source: { staff: 'Lloyd' } });
  assert(!/4829|0917|123 4567|a@b\.co/.test(t), t);
});
Deno.test('s7 quote: ordinary short numbers and dates survive (a day, 2 nights, 3 guests)', () => {
  assertEquals(quoteLine('Dec 14 to 16, 2 nights for 3 guests'), '“Dec 14 to 16, 2 nights for 3 guests”');
});
Deno.test('s7 quote: the cut is by code points (an emoji at the cut is whole, never half), and the ellipsis is added only when cut', () => {
  const emoji = '😀';
  assertEquals(quoteLine('x'.repeat(59) + emoji + 'tail'), `“${'x'.repeat(59)}${emoji}…”`); // the emoji is code point 60: kept whole
  assertEquals(quoteLine('x'.repeat(58) + emoji + emoji + 'tail'), `“${'x'.repeat(58)}${emoji}${emoji}…”`);
  assertEquals(quoteLine(emoji.repeat(60)), `“${emoji.repeat(60)}”`);
  assertEquals(Array.from(quoteLine(emoji.repeat(61))).length, 60 + 3); // two quotes and the ellipsis
  assert(!/[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/.test(quoteLine('y'.repeat(59) + emoji.repeat(5))), 'no lone surrogate');
});
Deno.test('s7 claims: Telegram key has the tg: prefix, the echo key is per mid, a key over 200 characters is hashed and keeps its prefix', async () => {
  assertEquals(alertTgClaimKey('guest_answered', '6543210', GMS), `tg:guest_answered:6543210:${GMS}`);
  assertEquals(echoClaimKey('m_abc'), 'reply_echo:m_abc');
  assertEquals(await claimKeyOf('reply_echo:m_abc'), 'reply_echo:m_abc');
  const long = echoClaimKey('m'.repeat(300));
  const h = await claimKeyOf(long);
  assert(h.startsWith('reply_echo:') && h.length === 'reply_echo:'.length + 64 && h.length <= 200, h);
  assertEquals(await claimKeyOf(long), h); // stable
  assert(h !== await claimKeyOf(echoClaimKey('m'.repeat(301))));
});
Deno.test('s7 bounded: a read that never answers falls back after the bound, a rejection falls back, a fast answer is kept, no timer is left', async () => {
  assertEquals(await bounded(new Promise<string | null>(() => {}), null, 30), null);
  assertEquals(await bounded(Promise.reject(new Error('x')), 'fb', 30), 'fb');
  assertEquals(await bounded(Promise.resolve('ok'), 'fb', 30), 'ok');
});

// ---- Open nights block (owner tick 11): reply_twice card only; window = tonight in Manila + 59 more nights (Dec 4 to Feb 1 at NOW). ----
const WIN = openNightsWindow(NOW);
const booked = (...spans: Array<[string, string]>) => bookedNightsOf(spans.map(([a, b]) => ({ checkin_date: a, checkout_date: b })), WIN.from, WIN.endExclusive);
const line = (b: Set<string> | null, now = NOW) => openDatesLine(b, now);
const CARD = '💬 GUEST\n\n⚖️ A second reply, 8:06 am\nPlease check that both say the same thing.';
Deno.test('open nights: window is tonight in Manila through 60 nights (Dec 4 to Feb 1)', () => {
  assertEquals(WIN, { from: '2026-12-04', endExclusive: '2027-02-02' });
});
Deno.test('open nights: the approved example, 3 ranges, nights inclusive, a single night is one label, month crossing', () => {
  const b = booked(['2026-12-04', '2026-12-14'], ['2026-12-23', '2026-12-26'], ['2026-12-27', '2026-12-28'], ['2027-01-26', '2027-02-03']);
  assertEquals(line(b), 'Dec 14 to 22 · Dec 26 · Dec 28 to Jan 25');
});
Deno.test('open nights: more than 3 ranges shows the first 3 and " · more later"', () => {
  const b = booked(['2026-12-05', '2026-12-06'], ['2026-12-07', '2026-12-08'], ['2026-12-09', '2026-12-10'], ['2026-12-11', '2026-12-12']);
  assertEquals(line(b), 'Dec 4 · Dec 6 · Dec 8 · more later');
});
Deno.test('open nights: exactly 3 ranges has no "more later"', () => {
  const b = booked(['2026-12-05', '2026-12-06'], ['2026-12-07', '2026-12-08'], ['2026-12-09', '2027-02-03']);
  assertEquals(line(b), 'Dec 4 · Dec 6 · Dec 8');
});
Deno.test('open nights: a range that reaches the window end stops at the last night read (Feb 1), no claim beyond it', () => {
  assertEquals(line(booked(['2026-12-04', '2027-01-01'])), 'Jan 1 to Feb 1');
  assertEquals(line(booked()), 'Dec 4 to Feb 1'); // nothing booked: all 60 nights open
});
Deno.test('open nights: a stay that began before tonight and one that runs past the window both clip to the window', () => {
  assertEquals(line(booked(['2026-11-30', '2026-12-10'], ['2027-01-30', '2027-03-01'])), 'Dec 10 to Jan 29');
});
Deno.test('open nights: none open = the one sentence; unreadable (null) is NOT all open', () => {
  assertEquals(line(booked([WIN.from, WIN.endExclusive])), OPEN_NIGHTS_NONE);
  assertEquals(OPEN_NIGHTS_NONE, 'No open nights in the next 60 nights');
  assertEquals(line(null), null);
  assertEquals(bookedNightsOf([{ checkin_date: 'x', checkout_date: '2026-12-05' }], WIN.from, WIN.endExclusive), null); // an unusable row: never a partial list
  assertEquals(bookedNightsOf(null, WIN.from, WIN.endExclusive), null);
});
Deno.test('open nights: Manila midnight boundary (16:00:00Z is the next Manila day), single-night year crossing', () => {
  const before = Date.UTC(2026, 11, 4, 15, 59, 59), at = Date.UTC(2026, 11, 4, 16, 0, 0);
  assertEquals(openNightsWindow(before).from, '2026-12-04');
  assertEquals(openNightsWindow(at).from, '2026-12-05');
  const b = (n: number) => bookedNightsOf([{ checkin_date: '2026-12-04', checkout_date: '2026-12-05' }, { checkin_date: '2026-12-31', checkout_date: '2027-01-01' }], openNightsWindow(n).from, openNightsWindow(n).endExclusive);
  assertEquals(line(b(before), before), 'Dec 5 to 30 · Jan 1 to Feb 1'); // Dec 4 booked, Dec 31 booked
  assertEquals(line(b(at), at), 'Dec 5 to 30 · Jan 1 to Feb 2');
});
Deno.test('Telegram reply_twice: dates block after the sentence, digits and month names survive maskMoney', () => {
  const dates = 'Dec 14 to 22 · Dec 26 · Dec 28 to Jan 25';
  assertEquals(alertTelegramText('reply_twice', { nowMs: NOW + 60_000, guestName: 'Ana', text: 'x', source: { page: true }, openDates: dates }), `${CARD}\n\n📅 Open nights now\n${dates}`);
  const none = alertTelegramText('reply_twice', { nowMs: NOW + 60_000, source: { page: true }, openDates: OPEN_NIGHTS_NONE });
  assertEquals(none, `${CARD}\n\n📅 Open nights now\nNo open nights in the next 60 nights`);
  assertEquals(maskMoney(dates), dates); // not mangled even by the money mask itself
});
Deno.test('Telegram reply_twice: null / missing / empty dates = today exact card; guest_answered never carries dates', () => {
  for (const openDates of [undefined, null, '']) assertEquals(alertTelegramText('reply_twice', { nowMs: NOW + 60_000, source: { page: true }, openDates }), CARD);
  const base = alertTelegramText('guest_answered', { nowMs: NOW, guestName: 'Ana', text: 'Hello', source: { page: true } });
  assertEquals(alertTelegramText('guest_answered', { nowMs: NOW, guestName: 'Ana', text: 'Hello', source: { page: true }, openDates: 'Dec 14 to 22' }), base);
  assertFalse(base.includes('Open nights'));
});
Deno.test('probe psid stays silent: no alert decision, so no dates read is ever started', () => {
  assertEquals(decide({ psid: 'probe:abc', prevHostAt: iso(NOW - 60_000) }), null);
});
const fakeDb = (res: () => Promise<{ data: unknown; error: unknown }>, seen: string[] = []) => ({
  from: (t: string) => { seen.push(t); const q: any = { select: () => q, neq: () => q, lt: () => q, gt: () => q, limit: () => res() }; return q; },
});
Deno.test('readOpenDatesLine: reads calendar_events once and formats; error, partial (row cap), unusable row, no db = null', async () => {
  const seen: string[] = [];
  assertEquals(await readOpenDatesLine(fakeDb(() => Promise.resolve({ data: [{ checkin_date: '2026-12-04', checkout_date: '2026-12-14' }], error: null }), seen), NOW), 'Dec 14 to Feb 1');
  assertEquals(seen, ['calendar_events']);
  assertEquals(await readOpenDatesLine(fakeDb(() => Promise.resolve({ data: [{ checkin_date: '2026-12-04', checkout_date: '2026-12-14' }], error: { message: 'boom' } })), NOW), null);
  assertEquals(await readOpenDatesLine(fakeDb(() => Promise.resolve({ data: Array.from({ length: 400 }, () => ({ checkin_date: '2026-12-04', checkout_date: '2026-12-05' })), error: null })), NOW), null);
  assertEquals(await readOpenDatesLine(fakeDb(() => Promise.resolve({ data: [{ checkin_date: null, checkout_date: '2026-12-05' }], error: null })), NOW), null);
  assertEquals(await readOpenDatesLine(fakeDb(() => Promise.reject(new Error('net'))), NOW), null);
  assertEquals(await readOpenDatesLine({ from: () => { throw new Error('x'); } }, NOW), null);
  assertEquals(await readOpenDatesLine(null, NOW), null);
});
Deno.test('readOpenDatesLine: a read slower than 1.5 s total = null (today card), and it returns at about 1.5 s', async () => {
  const t0 = Date.now();
  const r = await readOpenDatesLine(fakeDb(() => new Promise(() => {})), NOW);
  const dt = Date.now() - t0;
  assertEquals(r, null);
  assert(dt >= 1400 && dt < 2500, `took ${dt} ms`);
});
