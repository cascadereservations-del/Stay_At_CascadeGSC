// deno test --no-lock --node-modules-dir=auto --allow-env --allow-read _shared/cascade-core/reply-alert.test.ts
// D-472 contract sections 1-3: the alert rule edge by edge (hand-computed times), the claim key, the lock-screen words, the Telegram words. Frozen clock: NOW below.
import { assert, assertEquals, assertFalse } from 'jsr:@std/assert@1';
import { alertClaimKey, alertDecision, ALERT_PUSH, alertPushBody, alertTelegramText, firstName, manilaClock, quoteLine, validGuestAt, type AlertTurn } from './reply-alert.ts';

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
