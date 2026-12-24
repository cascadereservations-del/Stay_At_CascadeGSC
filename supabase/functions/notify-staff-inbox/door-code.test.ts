// notify-staff-inbox kind door_code (door_codes_20270206): parsing, the claim key, the lock-screen words and who gets it. Frozen clock, fake phones.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { claimKey, type InboxDeps, parseEvent, runInbox, type Sub } from './inbox.ts';
import { DOOR_CODE_REASONS, doorCodeBody, type DoorCodeStay, stayDates } from './door-code.ts';

const NOW = Date.UTC(2027, 0, 5, 3, 0, 0);
const subs: Sub[] = [{ id: 's1', endpoint: 'https://fcm.googleapis.com/fcm/send/a', p256dh: 'p', auth: 'a' }];
const KEY = 'lock_failed:00112233445566ff';

function fake() {
  const calls: string[] = [], sent: unknown[] = [];
  const deps: InboxDeps = {
    nowMs: () => NOW,
    recipients: async () => { calls.push('recipients'); return subs; },
    noticeRecipients: async () => { calls.push('noticeRecipients'); return subs; },
    notice: async () => undefined,
    claim: async (k) => { calls.push(`claim:${k}`); return true; },
    deleteSub: async () => {}, touchSub: async () => {},
    push: async (_s, m) => { sent.push(m); return { ok: true, status: 201, gone: false, transient: false }; },
    log: () => {},
  };
  return { deps, calls, sent };
}

Deno.test('door_code: parsed with its reason, count and key; anything else is refused', () => {
  assertEquals(parseEvent({ kind: 'door_code', reason: 'lock_failed', n: 2, key: KEY, code: '4821', stay: 'x' }),
    { ok: true, value: { kind: 'door_code', reason: 'lock_failed', n: 2, key: KEY } });
  assertEquals(parseEvent({ kind: 'door_code', reason: 'open_door', n: 1, key: KEY }), { ok: false, reason: 'bad_reason' });
  assertEquals(parseEvent({ kind: 'door_code', reason: 'lock_failed', n: 0, key: KEY }), { ok: false, reason: 'bad_n' });
  assertEquals(parseEvent({ kind: 'door_code', reason: 'lock_failed', n: 1, key: 'test_failed:00112233445566ff' }), { ok: false, reason: 'bad_key' });
  assertEquals(parseEvent({ kind: 'door_code', reason: 'lock_failed', n: 1, key: 'lock_failed:4821' }), { ok: false, reason: 'bad_key' });
});

Deno.test('door_code: one push per batch key, to the owner/admin inbox phones, with no guest detail', async () => {
  const f = fake();
  const p = parseEvent({ kind: 'door_code', reason: 'airbnb_no_code', n: 2, key: 'airbnb_no_code:0011223344556677' });
  assert(p.ok);
  assertEquals(claimKey(p.value, NOW), 'door_code:airbnb_no_code:0011223344556677');
  const out = await runInbox(p.value, f.deps);
  assertEquals(out.push.sent, 1);
  assertEquals(f.calls, ['recipients', 'claim:door_code:airbnb_no_code:0011223344556677']);
  assertEquals(f.sent[0], { title: 'Cascade Staff', body: '2 stays in the next 7 days need a door code.', url: './#home', tag: 'door-code' });
});

Deno.test('door_code: every reason has words for one and for several, and none carries digits', () => {
  for (const r of DOOR_CODE_REASONS) {
    for (const n of [1, 3]) {
      const b = doorCodeBody(r, n);
      assert(b.length > 10 && b.length < 100, `${r} ${n}`);
      assert(!/\d{2,}/.test(b), `${r} ${n}: ${b}`);
    }
  }
});

Deno.test('door_code: the lock alerts (battery, lost connection, back) are accepted and carry no number', () => {
  for (const reason of ['battery_low', 'lock_unreachable', 'lock_back']) {
    const p = parseEvent({ kind: 'door_code', reason, n: 1, key: `${reason}:0011223344556677` });
    assert(p.ok, reason);
    assert(!/\d/.test(doorCodeBody(reason as never, 1)), reason);
  }
  assertEquals(doorCodeBody('battery_low', 1), 'The door lock battery is low. A to-do to replace the batteries is open for the team.');
});

// door_code_notices_20270206: the stay notices (made-up guests and dates). Exact words, no digits but the day numbers and the count, owner/admin only.
const st = (first: string | null, from: string | null, to: string | null, what: DoorCodeStay['what'] = null): DoorCodeStay => ({ first, from, to, what });
const CODES = ['4821', '5294', '7361', '3719'];
const noDigits = (b: string) => { assert(!/\d{3,}/.test(b), b); for (const c of CODES) assert(!b.includes(c), `${c} in ${b}`); };

Deno.test('door_code notices: the exact words for one stay', () => {
  assertEquals(doorCodeBody('code_update', 1, [st('Reven', '2027-12-26', '2027-12-27', 'set')]), 'Door code set for Reven, 26 to 27 Dec.');
  assertEquals(doorCodeBody('code_update', 1, [st('Reven', '2027-12-26', '2027-12-27', 'changed')]), 'Door code changed for Reven, 26 to 27 Dec.');
  assertEquals(doorCodeBody('code_update', 1, [st('Reven', '2027-12-26', '2027-12-27', 'removed')]), 'Door code removed at check-out for Reven, 26 to 27 Dec.');
  assertEquals(doorCodeBody('code_update', 1, [st('Reven', '2027-12-26', '2027-12-27', 'cancelled')]), 'Door code removed for Reven, 26 to 27 Dec: booking cancelled.');
  assertEquals(doorCodeBody('airbnb_no_code', 1, [st('Justinas', '2027-12-29', '2028-01-08')]), 'Door code needed for Justinas, 29 Dec to 8 Jan.');
  assertEquals(doorCodeBody('airbnb_no_code', 1, [st(null, '2027-12-29', '2027-12-30')]), 'Door code needed for a guest, 29 to 30 Dec.');
  assertEquals(doorCodeBody('code_update', 1, [st('Reven', null, null, 'set')]), 'Door code set for Reven.');
});

Deno.test('door_code notices: a batch is one sentence, three stays named, the rest counted', () => {
  const five = [st('Reven', '2027-12-26', '2027-12-27'), st('Jackie', '2027-12-27', '2027-12-28'), st('Justinas', '2027-12-29', '2028-01-08'),
    st('Samuel', '2027-12-30', '2027-12-31'), st('Cage', '2028-01-02', '2028-01-04')];
  assertEquals(doorCodeBody('airbnb_no_code', 5, five),
    '5 stays need a door code: Reven 26 to 27 Dec; Jackie 27 to 28 Dec; Justinas 29 Dec to 8 Jan; and 2 more.');
  assertEquals(doorCodeBody('code_update', 2, [st('Reven', '2027-12-26', '2027-12-27', 'set'), st('Jackie', '2027-12-27', '2027-12-28', 'removed')]),
    '2 door code updates: set for Reven 26 to 27 Dec; removed at check-out for Jackie 27 to 28 Dec.');
  // a count larger than the stays described (an older line dropped) still counts every stay
  assertEquals(doorCodeBody('airbnb_no_code', 4, [st('Reven', '2027-12-26', '2027-12-27')]), '4 stays need a door code: Reven 26 to 27 Dec; and 3 more.');
});

Deno.test('door_code notices: never a door code or any long number in the words', () => {
  const names = ['Reven', 'Jackie', null], whats = ['set', 'changed', 'removed', 'cancelled', null] as const;
  for (const r of ['airbnb_no_code', 'code_update'] as const) for (const n of [1, 2, 7, 99]) for (const f of names) for (const w of whats) {
    const stays = Array.from({ length: Math.min(n, 20) }, () => st(f, '2027-12-26', '2028-01-08', w));
    noDigits(doorCodeBody(r, n, stays));
    noDigits(doorCodeBody(r, n));
    assert(doorCodeBody(r, n, stays).length < 240);
  }
  assertEquals(stayDates('2027-12-26', '2027-12-27'), '26 to 27 Dec');
  assertEquals(stayDates('2027-12-29', '2028-01-08'), '29 Dec to 8 Jan');
  assertEquals(stayDates('2027-12-29', null), '29 Dec');
  assertEquals(stayDates('not a day', '2028-01-08'), '');
});

Deno.test('door_code notices: a name with a digit, a code in a field, or an unknown key never gets through', () => {
  const p = parseEvent({ kind: 'door_code', reason: 'code_update', n: 3, key: 'code_update:0011223344556677', stays: [
    { first: 'R3ven', from: '2027-12-26', to: '2027-12-27', what: 'set', code: '4821' },
    { first: '4821', from: '4821', to: '2027-12-27', what: '4821' },
    { first: 'Jackie', from: '2027-12-27', to: '2027-12-28', what: 'changed', phone: '09170004821' },
  ] });
  assert(p.ok);
  assertEquals((p.value as { stays?: unknown }).stays, [
    { first: null, from: '2027-12-26', to: '2027-12-27', what: 'set' },
    { first: 'Jackie', from: '2027-12-27', to: '2027-12-28', what: 'changed' },
  ]);
  const body = doorCodeBody('code_update', 3, (p.value as { stays: DoorCodeStay[] }).stays);
  assertEquals(body, '3 door code updates: set for a guest 26 to 27 Dec; changed for Jackie 27 to 28 Dec; and 1 more.');
  noDigits(body);
  // stays on a lock alert are ignored; a stays that is not a list is ignored
  const q = parseEvent({ kind: 'door_code', reason: 'lock_failed', n: 1, key: 'lock_failed:0011223344556677', stays: [{ first: 'Reven' }] });
  assert(q.ok); assertEquals((q.value as { stays?: unknown }).stays, undefined);
  const r = parseEvent({ kind: 'door_code', reason: 'airbnb_no_code', n: 1, key: 'airbnb_no_code:0011223344556677', stays: 'Reven' });
  assert(r.ok); assertEquals((r.value as { stays?: unknown }).stays, undefined);
});

Deno.test('door_code notices: one push per batch to the owner/admin inbox phones, the update under its own tag', async () => {
  const f = fake();
  const p = parseEvent({ kind: 'door_code', reason: 'code_update', n: 1, key: 'code_update:0011223344556677',
    stays: [{ first: 'Reven', from: '2027-12-26', to: '2027-12-27', what: 'set' }] });
  assert(p.ok);
  const out = await runInbox(p.value, f.deps);
  assertEquals(out.push.sent, 1);
  assertEquals(f.calls, ['recipients', 'claim:door_code:code_update:0011223344556677']); // never noticeRecipients (every staff), never one person
  assertEquals(f.sent[0], { title: 'Cascade Staff', body: 'Door code set for Reven, 26 to 27 Dec.', url: './#home', tag: 'door-code-update' });
  const again = await runInbox(p.value, { ...f.deps, claim: async () => false });
  assertEquals(again.skipped, 'already_sent');
  const g = fake();
  const q = parseEvent({ kind: 'door_code', reason: 'airbnb_no_code', n: 2, key: 'airbnb_no_code:8899aabbccddeeff',
    stays: [{ first: 'Reven', from: '2027-12-26', to: '2027-12-27' }, { first: 'Jackie', from: '2027-12-27', to: '2027-12-28' }] });
  assert(q.ok);
  await runInbox(q.value, g.deps);
  assertEquals(g.sent, [{ title: 'Cascade Staff', body: '2 stays need a door code: Reven 26 to 27 Dec; Jackie 27 to 28 Dec.', url: './#home', tag: 'door-code' }]);
});
