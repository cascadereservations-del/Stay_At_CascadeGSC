// notify-staff-inbox kind door_code (door_codes_20270206): parsing, the claim key, the lock-screen words and who gets it. Frozen clock, fake phones.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { claimKey, type InboxDeps, parseEvent, runInbox, type Sub } from './inbox.ts';
import { codeUpdateBody, DOOR_CODE_REASONS, doorCodeBody, type DoorCodeStay, doorCodeTag, stayDates } from './door-code.ts';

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
  assertEquals(f.sent[0], { title: 'Cascade Staff', body: '2 Airbnb stays need a door code.', url: './#home', tag: 'door-code' });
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

Deno.test('booking_missing (door_code_safeguards_20270206): accepted, says the code is kept and asks Keep or Remove, no number for one', () => {
  const p = parseEvent({ kind: 'door_code', reason: 'booking_missing', n: 1, key: 'booking_missing:0011223344556677', code: '5307' });
  assert(p.ok);
  assertEquals(p.value, { kind: 'door_code', reason: 'booking_missing', n: 1, key: 'booking_missing:0011223344556677' });
  const one = doorCodeBody('booking_missing', 1), many = doorCodeBody('booking_missing', 2);
  assertEquals(one, 'A booking is missing or cancelled. Its door code is kept: tap Keep or Remove.');
  assert(!/\d/.test(one), one);
  assert(many.startsWith('2 bookings are missing or cancelled.') && many.includes('kept'), many);
});

Deno.test('safeguards: the new reasons are accepted (keys up to 20 letters), with words and no number for one', () => {
  for (const reason of ['window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h', 'no_code_today', 'tick_error', 'checkout_recent_use']) {
    const p = parseEvent({ kind: 'door_code', reason, n: 1, key: `${reason}:0011223344556677` });
    assert(p.ok, reason);
    assert(!/\d{2,}/.test(doorCodeBody(reason as never, 1)), reason);
  }
  assertEquals(doorCodeBody('no_code_today', 1), 'A guest arrives today without a door code on the lock.');
  assertEquals(doorCodeBody('late_not_on_lock', 1), 'A late check-out is not on the lock yet. The code still ends at the old time.');
});

Deno.test('safeguards: a critical door alert has its own push tag per reason (never replaced by another kind); the rest share door-code', async () => {
  assertEquals(doorCodeTag('booking_missing'), 'door-urgent-booking-missing');
  assertEquals(doorCodeTag('no_code_today'), 'door-urgent-no-code-today');
  assertEquals(doorCodeTag('battery_low'), 'door-code');
  assertEquals(doorCodeTag('no_code_48h'), 'door-code');
  assertEquals(new Set(DOOR_CODE_REASONS.map((r) => doorCodeTag(r))).size, 13, 'twelve critical tags plus the shared one (door_lock_codes: still open, missing and ends early are critical)');
  const f = fake();
  const p = parseEvent({ kind: 'door_code', reason: 'booking_missing', n: 1, key: 'booking_missing:0011223344556677' });
  assert(p.ok);
  await runInbox(p.value, f.deps);
  assertEquals(f.sent[0], { title: 'Cascade Staff', body: 'A booking is missing or cancelled. Its door code is kept: tap Keep or Remove.', url: './#home', tag: 'door-urgent-booking-missing' });
});

Deno.test('checkout_recent_use (owner pick 1, 25 Dec 08:17 the 6-hour rule): accepted, its own urgent tag, says kept up to six hours and the three endings; no Keep; no name, no number for one', async () => {
  const p = parseEvent({ kind: 'door_code', reason: 'checkout_recent_use', n: 1, key: 'checkout_recent_use:0011223344556677' });
  assert(p.ok);
  const one = doorCodeBody('checkout_recent_use', 1, true), many = doorCodeBody('checkout_recent_use', 3, true);
  assertEquals(one, 'Door code used before check-out: kept up to six hours, until checked out, room ready or next guest.');
  assert(!/\d/.test(one) && !one.includes('Keep') && one.length < 100, one);
  assert(many.startsWith('3 door codes used before check-out') && many.includes('six hours') && many.includes('checked out') && many.includes('next guest'), many);
  assert(doorCodeBody('checkout_recent_use', 99, true).length < 100);
  assertEquals(doorCodeTag('checkout_recent_use'), 'door-urgent-checkout-recent-use');
  const f = fake();
  await runInbox(p.value, f.deps);
  assertEquals((f.sent[0] as { tag: string }).tag, 'door-urgent-checkout-recent-use');
});

Deno.test('checkout_tight (review fix): a tight turnover\'s recent use: accepted, its own urgent tag, says the code ended on time; no name, no number for one', async () => {
  const p = parseEvent({ kind: 'door_code', reason: 'checkout_tight', n: 1, key: 'checkout_tight:0011223344556677' });
  assert(p.ok);
  const one = doorCodeBody('checkout_tight', 1), many = doorCodeBody('checkout_tight', 2);
  assert(one.includes('ended on time') && !one.includes('Keep or Remove') && !/\d/.test(one), one);
  assert(many.startsWith('2 door codes were used'), many);
  assertEquals(doorCodeTag('checkout_tight'), 'door-urgent-checkout-tight');
  const f = fake();
  await runInbox(p.value, f.deps);
  assertEquals((f.sent[0] as { tag: string }).tag, 'door-urgent-checkout-tight');
});

Deno.test('review fix: checkout_recent_use with lock writes off (or not said) never promises the lock keeps the code: held in the app, extend in TTLock if needed', async () => {
  const one = doorCodeBody('checkout_recent_use', 1), many = doorCodeBody('checkout_recent_use', 99);
  assertEquals(one, 'Door code used before check-out: held in the app up to six hours. Extend in TTLock if needed.');
  assert(!/\d/.test(one) && one.length < 100 && many.length < 100 && many.startsWith('99 door codes') && many.includes('Extend in TTLock'), many);
  assert(!one.includes('kept up to'), 'no promise that the lock keeps it');
  const off = parseEvent({ kind: 'door_code', reason: 'checkout_recent_use', n: 1, key: 'checkout_recent_use:0011223344556677', lock_writes: false });
  const on = parseEvent({ kind: 'door_code', reason: 'checkout_recent_use', n: 1, key: 'checkout_recent_use:0011223344556677', lock_writes: true });
  assert(off.ok && on.ok);
  assertEquals(off.value, { kind: 'door_code', reason: 'checkout_recent_use', n: 1, key: 'checkout_recent_use:0011223344556677' });
  const f = fake(), g = fake();
  await runInbox(off.value, f.deps);
  await runInbox(on.value, g.deps);
  assertEquals((f.sent[0] as { body: string }).body, one);
  assertEquals((g.sent[0] as { body: string }).body, 'Door code used before check-out: kept up to six hours, until checked out, room ready or next guest.');
});

Deno.test('door lock codes: the four alerts from the lock list parse, have plain words without names or digits, and a code still open after check-out is urgent', () => {
  for (const r of ['lock_code_no_end', 'lock_code_still_open', 'lock_code_unclear', 'lock_code_leftover'] as const) {
    const p = parseEvent({ kind: 'door_code', reason: r, n: 1, key: `${r}:0011223344556677` });
    assert(p.ok, r);
    for (const n of [1, 99]) { const b = doorCodeBody(r, n); assert(b.length < 100 && !/\d{3,}/.test(b), b); }
  }
  assertEquals(doorCodeTag('lock_code_still_open'), 'door-urgent-lock-code-still-open');
  assertEquals(doorCodeTag('lock_code_no_end'), 'door-code');
  assertEquals(doorCodeBody('lock_code_still_open', 1), 'A guest checked out and the door code still opens the door. Delete it in TTLock.');
});

Deno.test('door lock codes review fix: a code no longer on the lock, or ending on the lock before check-out, is a critical push with plain words', async () => {
  for (const r of ['lock_code_missing', 'lock_code_ends_early'] as const) {
    const p = parseEvent({ kind: 'door_code', reason: r, n: 1, key: `${r}:0011223344556677` });
    assert(p.ok, r);
    assertEquals(doorCodeTag(r), `door-urgent-${r.replace(/_/g, '-')}`);
    for (const n of [1, 99]) { const b = doorCodeBody(r, n); assert(b.length < 100 && !/\d{3,}/.test(b), b); }
    const f = fake();
    await runInbox(p.value, f.deps);
    assertEquals((f.sent[0] as { tag: string }).tag, doorCodeTag(r));
  }
  assertEquals(doorCodeBody('lock_code_missing', 1), "A guest's door code is no longer on the lock. Tap to check.");
  assertEquals(doorCodeBody('lock_code_ends_early', 1), "A guest's door code ends on the lock before check-out. Fix it in TTLock.");
});

// door_code_notices_20270206: the code update (one push per stay). Made-up guests and dates; 4821 and 6390 are invented codes.
const cs = (what: DoorCodeStay['what'], first: string | null = 'Ana', from: string | null = '2027-12-26', to: string | null = '2027-12-27', tag: string | null = '0a1b2c3d4e5f'): DoorCodeStay =>
  ({ what, first, from, to, tag });

Deno.test('code_update: the exact words, by where the code stands now', () => {
  assertEquals(codeUpdateBody(cs('on_lock')), 'Door code for Ana (26–27 Dec) is on the lock.');
  assertEquals(codeUpdateBody(cs('changed')), 'Door code for Ana (26–27 Dec) changed on the lock.');
  assertEquals(codeUpdateBody(cs('saved')), 'Door code for Ana (26–27 Dec) was saved. Tap to check it on the lock.');
  assertEquals(codeUpdateBody(cs('removed')), 'Door code for Ana (26–27 Dec) was removed.');
  assertEquals(codeUpdateBody(cs('on_lock', null)), 'Door code for a guest (26–27 Dec) is on the lock.');
  assertEquals(codeUpdateBody(cs('on_lock', 'Ana', null, null)), 'Door code for Ana is on the lock.');
  assertEquals(codeUpdateBody(cs('on_lock', 'Ana', '2027-12-29', '2028-01-08')), 'Door code for Ana (29 Dec–8 Jan) is on the lock.');
  assertEquals(codeUpdateBody(undefined), 'A door code was updated. Tap to see.');
  assertEquals(codeUpdateBody(undefined, 3), '3 door codes were updated. Tap to see.');
  assertEquals(doorCodeBody('code_update', 1, false, cs('removed')), 'Door code for Ana (26–27 Dec) was removed.');
  assertEquals(stayDates('2027-12-26', null), '26 Dec');
  assertEquals(stayDates('not a day', '2027-12-27'), '');
});

Deno.test('code_update: parsed with its stay; a code, a digit in a name, a bad date or tag never gets through; other reasons never carry a stay', () => {
  const p = parseEvent({ kind: 'door_code', reason: 'code_update', n: 1, key: 'code_update:0011223344556677', code: '4821',
    stay: { what: 'changed', first: 'Ana', from: '2027-12-26', to: '2027-12-27', tag: '0a1b2c3d4e5f', code: '4821', phone: '09000004821' } });
  assertEquals(p, { ok: true, value: { kind: 'door_code', reason: 'code_update', n: 1, key: 'code_update:0011223344556677', stay: cs('changed') } });
  const q = parseEvent({ kind: 'door_code', reason: 'code_update', n: 1, key: 'code_update:0011223344556677',
    stay: { what: 'on_lock', first: 'An4', from: '4821', to: '2027-13-40', tag: 'zz-a@test.invalid' } });
  assert(q.ok);
  assertEquals((q.value as { stay?: unknown }).stay, { what: 'on_lock', first: null, from: null, to: null, tag: null });
  const r = parseEvent({ kind: 'door_code', reason: 'code_update', n: 1, key: 'code_update:0011223344556677', stay: { what: '6390', first: 'Ana' } });
  assert(r.ok); assertEquals((r.value as { stay?: unknown }).stay, undefined, 'an unknown what: no stay words (the generic words)');
  const s = parseEvent({ kind: 'door_code', reason: 'lock_failed', n: 1, key: KEY, stay: { what: 'on_lock', first: 'Ana' } });
  assert(s.ok); assertEquals((s.value as { stay?: unknown }).stay, undefined);
});

Deno.test('code_update: never a code, a year or any long number in the words', () => {
  for (const w of ['on_lock', 'changed', 'saved', 'removed'] as const) for (const f of ['Ana', null]) for (const [a, b] of [['2027-12-26', '2027-12-27'], ['2027-12-29', '2028-01-08'], [null, null]]) {
    const body = codeUpdateBody(cs(w, f, a, b));
    assert(!/\d{3,}/.test(body), body);
    assert(!body.includes('4821') && !body.includes('2027') && !body.includes('2028'), body);
    assert(body.length < 100, body);
  }
});

Deno.test("code_update: one push to the owner/admin inbox phones, under the stay's own tag (a newer one replaces it); once per key", async () => {
  const f = fake();
  const p = parseEvent({ kind: 'door_code', reason: 'code_update', n: 1, key: 'code_update:0011223344556677',
    stay: { what: 'on_lock', first: 'Ana', from: '2027-12-26', to: '2027-12-27', tag: '0a1b2c3d4e5f' } });
  assert(p.ok);
  const out = await runInbox(p.value, f.deps);
  assertEquals(out.push.sent, 1);
  assertEquals(f.calls, ['recipients', 'claim:door_code:code_update:0011223344556677']); // never noticeRecipients (every staff)
  assertEquals(f.sent[0], { title: 'Cascade Staff', body: 'Door code for Ana (26–27 Dec) is on the lock.', url: './#home', tag: 'door-code-stay-0a1b2c3d4e5f' });
  assertEquals((await runInbox(p.value, { ...f.deps, claim: async () => false })).skipped, 'already_sent');
  assertEquals(doorCodeTag('code_update', cs('on_lock', 'Ana', null, null, null)), 'door-code', 'no tag: the shared door-code tag');
  assertEquals(doorCodeTag('code_update', cs('saved', 'Ana', null, null, 'ffffffffffff')).length <= 40, true, 'the phone keeps 40 characters of a tag');
  assertEquals(doorCodeTag('lock_failed', cs('on_lock')), 'door-urgent-lock-failed', 'other reasons keep their tags');
});
