// deno test --node-modules-dir=none --allow-env notify-staff-inbox/inbox.test.ts
// Lane XS: the order of events, the exact lock-screen payload, the claim keys, the caller check and the exact RPC names and argument keys.
// Frozen clock: no Date.now() anywhere; the bucket maths runs on NOW below.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { claimKey, CORS_H, handle, INBOX_BODY, type InboxDeps, parseEvent, runInbox, type Sub } from './inbox.ts';
import { type DbLike, makeDeps } from './deps.ts';
import type { PushResult } from '../_shared/C_webpush.ts';

const NOW = Date.UTC(2026, 9, 14, 3, 7, 0); // 2026-10-14 03:07:00Z
const H = '3f2a9c1e-7b6d-4e0a-8c55-0d1e2f3a4b5c';
const subs: Sub[] = [
  { id: 's1', endpoint: 'https://fcm.googleapis.com/fcm/send/a', p256dh: 'p', auth: 'a' },
  { id: 's2', endpoint: 'https://fcm.googleapis.com/fcm/send/b', p256dh: 'p', auth: 'a' },
];
const ok: PushResult = { ok: true, status: 201, gone: false, transient: false };

function fake(o: Partial<InboxDeps> & { results?: PushResult[] } = {}) {
  const calls: string[] = [], sent: Array<{ id: string; m: unknown }> = [], results = [...(o.results ?? [])];
  const deps: InboxDeps = {
    nowMs: () => NOW,
    recipients: async () => { calls.push('recipients'); return subs; },
    noticeRecipients: async () => subs,
    notice: async () => undefined,
    claim: async (k) => { calls.push(`claim:${k}`); return true; },
    deleteSub: async (id) => { calls.push(`delete:${id}`); },
    touchSub: async (id) => { calls.push(`touch:${id}`); },
    push: async (s, m) => { sent.push({ id: s.id, m }); return results.shift() ?? ok; },
    log: () => {},
    ...o,
  };
  return { deps, calls, sent };
}
const ev = (kind: 'handover' | 'guest_wrote') => ({ kind, psid: '1234567890', handoffId: kind === 'handover' ? H : null });

Deno.test('the payload has exactly the paid notice keys and no guest detail', async () => {
  const f = fake();
  await runInbox(ev('guest_wrote'), f.deps);
  assertEquals(f.sent[0].m, { title: 'Cascade Staff', body: 'A guest wrote on Messenger', url: './#inbox', tag: 'inbox' });
  assertEquals(Object.keys(f.sent[0].m as object), ['title', 'body', 'url', 'tag']);
  const g = fake();
  await runInbox(ev('handover'), g.deps);
  assertEquals((g.sent[0].m as { body: string }).body, 'Cassy needs you on a guest chat');
  for (const b of Object.values(INBOX_BODY)) assert(!/[!]|1234567890|PHP|@/.test(b));
  assert(!JSON.stringify(f.sent[0].m).includes('1234567890'));
});

Deno.test('claim keys: handover per handoff, guest_wrote per guest per 15-minute bucket', () => {
  assertEquals(claimKey(ev('handover'), NOW), `handover:${H}`);
  const b = Math.floor(NOW / 900_000);
  assertEquals(claimKey(ev('guest_wrote'), NOW), `guest_wrote:1234567890:${b}`);
  assertEquals(claimKey(ev('guest_wrote'), NOW + 7 * 60_000), `guest_wrote:1234567890:${b}`); // 03:14, same bucket
  assertEquals(claimKey(ev('guest_wrote'), NOW + 8 * 60_000), `guest_wrote:1234567890:${b + 1}`); // 03:15, next bucket
});

Deno.test('the order: recipients, claim, then every send, then touch', async () => {
  const f = fake();
  const out = await runInbox(ev('handover'), f.deps);
  assertEquals(f.calls, ['recipients', `claim:handover:${H}`, 'touch:s1', 'touch:s2']);
  assertEquals(out, { ok: true, push: { sent: 2, gone: 0, failed: 0, subscriptions: 2 } });
});

Deno.test('a second ask of the same key sends nothing', async () => {
  const f = fake({ claim: async () => false });
  const out = await runInbox(ev('handover'), f.deps);
  assertEquals(f.sent.length, 0);
  assertEquals(out.skipped, 'already_sent');
});

Deno.test('no phone listening: nothing is claimed and nothing is sent', async () => {
  const f = fake({ recipients: async () => [] });
  const out = await runInbox(ev('guest_wrote'), f.deps);
  assertEquals(out.skipped, 'no_recipients');
  assertEquals(f.calls, []);
});

Deno.test('VAPID secrets missing: skipped before any read', async () => {
  const f = fake({ push: null });
  const out = await runInbox(ev('guest_wrote'), f.deps);
  assertEquals(out.skipped, 'push_not_configured');
  assertEquals(f.calls, []);
});

Deno.test('a failed read or claim answers rpc_failed and sends nothing', async () => {
  const a = fake({ recipients: async () => null });
  assertEquals((await runInbox(ev('handover'), a.deps)).reason, 'rpc_failed');
  const b = fake({ claim: async () => null });
  assertEquals((await runInbox(ev('handover'), b.deps)).reason, 'rpc_failed');
  assertEquals(a.sent.length + b.sent.length, 0);
});

Deno.test('404/410 drops that subscription; a transient answer is retried once; one failure never blocks the next phone', async () => {
  const gone: PushResult = { ok: false, status: 410, gone: true, transient: false };
  const slow: PushResult = { ok: false, status: 503, gone: false, transient: true };
  const f = fake({ results: [gone, slow, ok] });
  const out = await runInbox(ev('guest_wrote'), f.deps);
  assertEquals(f.calls.filter((c) => c.startsWith('delete') || c.startsWith('touch')), ['delete:s1', 'touch:s2']);
  assertEquals(f.sent.map((s) => s.id), ['s1', 's2', 's2']);
  assertEquals(out.push, { sent: 1, gone: 1, failed: 0, subscriptions: 2 });
  const g = fake({ results: [slow, slow, ok] });
  assertEquals((await runInbox(ev('guest_wrote'), g.deps)).push, { sent: 1, gone: 0, failed: 1, subscriptions: 2 });
  const t = fake({ push: async () => { throw new Error('boom'); } });
  assertEquals((await runInbox(ev('guest_wrote'), t.deps)).push.failed, 2);
});

Deno.test('the body is validated; nothing echoes the input', () => {
  assertEquals(parseEvent(null), { ok: false, reason: 'bad_request' });
  assertEquals(parseEvent({ kind: 'paid', psid: '1' }), { ok: false, reason: 'bad_kind' });
  assertEquals(parseEvent({ kind: 'guest_wrote', psid: 'a b' }), { ok: false, reason: 'bad_psid' });
  assertEquals(parseEvent({ kind: 'guest_wrote' }), { ok: false, reason: 'bad_psid' });
  assertEquals(parseEvent({ kind: 'handover', psid: '1' }), { ok: false, reason: 'bad_handoff_id' });
  assertEquals(parseEvent({ kind: 'handover', psid: '1', handoff_id: 'x' }), { ok: false, reason: 'bad_handoff_id' });
  assertEquals(parseEvent({ kind: 'guest_wrote', psid: '1', handoff_id: 'x' }), { ok: true, value: { kind: 'guest_wrote', psid: '1', handoffId: null } });
});

Deno.test('the request: preflight allows the browser headers, a stranger gets 401, a good call gets 200', async () => {
  const f = fake();
  const o = { authorized: (r: Request) => r.headers.get('x-test') === 'yes', deps: f.deps };
  const pre = await handle(new Request('https://x.test/', { method: 'OPTIONS' }), o);
  assertEquals(pre.status, 200);
  for (const h of ['authorization', 'apikey', 'x-client-info', 'content-type']) assert(CORS_H['Access-Control-Allow-Headers'].includes(h));
  assertEquals((await handle(new Request('https://x.test/', { method: 'GET' }), o)).status, 405);
  const body = JSON.stringify({ kind: 'guest_wrote', psid: '1234567890' });
  assertEquals((await handle(new Request('https://x.test/', { method: 'POST', body }), o)).status, 401);
  assertEquals(f.calls, []);
  assertEquals((await handle(new Request('https://x.test/', { method: 'POST', body: '{', headers: { 'x-test': 'yes' } }), o)).status, 400);
  const good = await handle(new Request('https://x.test/', { method: 'POST', body, headers: { 'x-test': 'yes' } }), o);
  assertEquals(good.status, 200);
  assertEquals((await good.json()).push.sent, 2);
  const bad = fake({ recipients: async () => null });
  assertEquals((await handle(new Request('https://x.test/', { method: 'POST', body, headers: { 'x-test': 'yes' } }), { ...o, deps: bad.deps })).status, 502);
});

Deno.test('the database calls use the exact RPC names and argument keys', async () => {
  const rpcs: Array<{ fn: string; args: unknown }> = [], tables: string[] = [];
  const chain = (t: string) => ({
    delete: () => ({ eq: async (c: string, v: string) => { tables.push(`${t}.delete.${c}=${v}`); } }),
    update: (row: Record<string, unknown>) => ({ eq: async (c: string, v: string) => { tables.push(`${t}.update.${Object.keys(row)}.${c}=${v}.${row.last_ok_at}`); } }),
  });
  const db: DbLike = {
    rpc: async (fn, args) => { rpcs.push({ fn, args }); return fn === 'staff_push_claim_v1' ? { data: true, error: null } : { data: subs, error: null }; },
    from: chain,
  };
  const d = makeDeps(db, async () => ok, () => NOW);
  assertEquals(await d.recipients(), subs);
  assertEquals(await d.claim('k1'), true);
  await d.deleteSub('s1');
  await d.touchSub('s2');
  assertEquals(rpcs, [{ fn: 'staff_push_inbox_recipients_v1', args: undefined }, { fn: 'staff_push_claim_v1', args: { p_key: 'k1' } }]);
  assertEquals(tables, ['staff_push_subscriptions.delete.id=s1', 'staff_push_subscriptions.update.last_ok_at.id=s2.2026-10-14T03:07:00.000Z']);
  const failing = makeDeps({ rpc: async () => ({ data: null, error: { code: '42883' } }), from: chain }, async () => ok, () => NOW);
  assertEquals(await failing.recipients(), null);
  assertEquals(await failing.claim('k'), null);
});

// ---- s104: meter_resend, a push to the ONE cleaner who submitted the report ----
const U = '9c1e4a52-3b7d-4f08-8a21-5e6f7a8b9c0d';
const R = '1b2c3d4e-5f60-4a71-8b92-a3b4c5d6e7f8';
Deno.test('meter_resend: parses, rejects bad ids and a bad stay', () => {
  assertEquals(parseEvent({ kind: 'meter_resend', user_id: U.toUpperCase(), reading_id: R, stay: '2026-10-22' }), { ok: true, value: { kind: 'meter_resend', userId: U, readingId: R, stay: '2026-10-22' } });
  assertEquals(parseEvent({ kind: 'meter_resend', user_id: U, reading_id: R }), { ok: true, value: { kind: 'meter_resend', userId: U, readingId: R, stay: null } });
  assertEquals(parseEvent({ kind: 'meter_resend', user_id: 'x', reading_id: R }), { ok: false, reason: 'bad_user_id' });
  assertEquals(parseEvent({ kind: 'meter_resend', user_id: U, reading_id: 'x' }), { ok: false, reason: 'bad_reading_id' });
  assertEquals(parseEvent({ kind: 'meter_resend', user_id: U, reading_id: R, stay: '22 Oct' }), { ok: false, reason: 'bad_stay' });
});

Deno.test('meter_resend: one claim per reading per 15 minutes, the payload is the plain sentence, only that user phones are asked', async () => {
  const e = { kind: 'meter_resend' as const, userId: U, readingId: R, stay: '2026-10-22' };
  assertEquals(claimKey(e, NOW), `meter_resend:${R}:${Math.floor(NOW / 900_000)}`);
  const asked: string[] = [];
  const f = fake({ userRecipients: async (u) => { asked.push(u); return subs; } });
  const out = await runInbox(e, f.deps);
  assertEquals(out.push.sent, 2);
  assertEquals(asked, [U]);
  assert(!f.calls.includes('recipients'));
  assertEquals(f.sent[0].m, { title: 'Cascade Staff', body: 'New meter photo needed for the Thu 22 Oct stay.', url: './#calendar/notices', tag: 'meter-resend' });
  assert(!/[!]|PHP|@/.test((f.sent[0].m as { body: string }).body));
  const none = await runInbox({ ...e, stay: null }, fake({ userRecipients: async () => subs }).deps);
  assertEquals(none.ok, true);
});

Deno.test('meter_resend: no phone for that user sends and claims nothing; a failed read is a 502; a second ask in the bucket sends nothing', async () => {
  const f = fake({ userRecipients: async () => [] });
  const e = { kind: 'meter_resend' as const, userId: U, readingId: R, stay: null };
  assertEquals((await runInbox(e, f.deps)).skipped, 'no_recipients');
  assert(!f.calls.some((c) => c.startsWith('claim:')));
  assertEquals((await runInbox(e, fake({ userRecipients: async () => null }).deps)).reason, 'rpc_failed');
  const g = fake({ userRecipients: async () => subs, claim: async () => false });
  assertEquals((await runInbox(e, g.deps)).skipped, 'already_sent');
  assertEquals(g.sent.length, 0);
});

Deno.test('meter_resend: userRecipients reads staff_push_subscriptions by user and notices topic, falls back when topics is absent', async () => {
  const seen: string[] = [];
  const mk = (firstErr: { code?: string; message?: string } | null) => {
    // deno-lint-ignore no-explicit-any
    const q: any = { select: () => q, eq: (c: string, v: string) => { seen.push(`${c}=${v}`); return q; }, contains: (c: string, v: string[]) => { seen.push(`${c}~${v}`); return Promise.resolve({ data: firstErr ? null : subs, error: firstErr }); }, then: (r: (x: unknown) => void) => r({ data: subs, error: null }) };
    return { rpc: async () => ({ data: null, error: null }), from: (t: string) => { seen.push(`from:${t}`); return q; } } as unknown as DbLike;
  };
  assertEquals(await makeDeps(mk(null), null, () => NOW).userRecipients!(U), subs);
  assertEquals(seen, ['from:staff_push_subscriptions', `user_id=${U}`, 'topics~notices']);
  assertEquals(await makeDeps(mk({ code: '42703' }), null, () => NOW).userRecipients!(U), subs);
  assertEquals(await makeDeps(mk({ code: '57014' }), null, () => NOW).userRecipients!(U), null);
});

// ---- D-471 lane D: guide_name, one push per 15-minute bucket to the inbox phones, no detail from the request ----
const GN = { kind: 'guide_name' as const };
const GN_BODY = 'A guest name in the guide needs a check. Tap to open.';
Deno.test('guide_name: parses from exactly {"kind":"guide_name"}; extra fields are ignored like the other kinds, never carried', () => {
  assertEquals(parseEvent({ kind: 'guide_name' }), { ok: true, value: { kind: 'guide_name' } });
  const x = parseEvent({ kind: 'guide_name', name: 'Maria Santos', phone: '09171234567', code: 'ABC123', psid: '1' });
  assertEquals(x, { ok: true, value: { kind: 'guide_name' } });
  assertEquals(Object.keys((x as { value: object }).value), ['kind']);
  assertEquals(parseEvent([{ kind: 'guide_name' }]), { ok: false, reason: 'bad_request' });
  assertEquals(parseEvent({ kind: 'guide_names' }), { ok: false, reason: 'bad_kind' });
  assertEquals(parseEvent({ kind: 'Guide_Name' }), { ok: false, reason: 'bad_kind' });
});

Deno.test('guide_name: claim key is the 15-minute bucket, edges at :00 :15 :30 :45', () => {
  const t0 = Date.UTC(2026, 11, 4, 3, 0, 0); // 03:00:00Z is a bucket start
  const b = t0 / 900_000;
  assertEquals(Number.isInteger(b), true);
  assertEquals(claimKey(GN, t0), `guide_name:${b}`);
  assertEquals(claimKey(GN, t0 + 899_999), `guide_name:${b}`); // 03:14:59.999
  assertEquals(claimKey(GN, t0 + 900_000), `guide_name:${b + 1}`); // 03:15:00
  assertEquals(claimKey(GN, t0 - 1), `guide_name:${b - 1}`); // 02:59:59.999
  assertEquals(claimKey(GN, t0 + 1_800_000), `guide_name:${b + 2}`);
  assertEquals(claimKey(GN, t0 + 2_700_000), `guide_name:${b + 3}`);
});

Deno.test('guide_name: inbox phones only, exact text, url and tag, claim before send, nothing from the request', async () => {
  const asked: string[] = [];
  const f = fake({ recipients: async () => { asked.push('inbox'); return subs; }, noticeRecipients: async () => { asked.push('notices'); return subs; }, userRecipients: async (u) => { asked.push(`user:${u}`); return subs; } });
  const parsed = parseEvent({ kind: 'guide_name', name: 'Maria Santos', phone: '09171234567' });
  assert(parsed.ok);
  const out = await runInbox(parsed.value, f.deps);
  assertEquals(asked, ['inbox']);
  assertEquals(out, { ok: true, push: { sent: 2, gone: 0, failed: 0, subscriptions: 2 } });
  assertEquals(f.calls, [`claim:guide_name:${Math.floor(NOW / 900_000)}`, 'touch:s1', 'touch:s2']); // recipients is read first (asked), then the claim, then the sends
  assertEquals(f.sent[0].m, { title: 'Cascade Staff', body: GN_BODY, url: './#home', tag: 'guide-name' });
  assertEquals(Object.keys(f.sent[0].m as object), ['title', 'body', 'url', 'tag']);
  assert(!/Maria|Santos|0917|ABC123/.test(JSON.stringify(f.sent)));
});

Deno.test('guide_name: sent at any hour (no quiet hours), the second call in the same bucket sends nothing, the next bucket sends', async () => {
  for (let manilaHour = 0; manilaHour < 24; manilaHour++) {
    const t = Date.UTC(2026, 11, 4, manilaHour, 5, 0) - 8 * 3_600_000; // Manila hour H at :05
    const f = fake({ nowMs: () => t });
    assertEquals((await runInbox(GN, f.deps)).push.sent, 2);
  }
  const seen = new Set<string>();
  let now = NOW;
  const claim = async (k: string) => { if (seen.has(k)) return false; seen.add(k); return true; };
  const f = fake({ claim, nowMs: () => now });
  assertEquals((await runInbox(GN, f.deps)).push.sent, 2);
  now = NOW + 60_000;
  const second = await runInbox(GN, f.deps);
  assertEquals(second.skipped, 'already_sent');
  assertEquals(f.sent.length, 2);
  now = NOW + 8 * 60_000; // 03:15, next bucket
  assertEquals((await runInbox(GN, f.deps)).push.sent, 2);
  assertEquals(f.sent.length, 4);
});

Deno.test('guide_name: no phone claims nothing; failed read or claim is rpc_failed; VAPID missing skips', async () => {
  const a = fake({ recipients: async () => [] });
  assertEquals((await runInbox(GN, a.deps)).skipped, 'no_recipients');
  assertEquals(a.calls, []);
  assertEquals((await runInbox(GN, fake({ recipients: async () => null }).deps)).reason, 'rpc_failed');
  const c = fake({ claim: async () => null });
  assertEquals((await runInbox(GN, c.deps)).reason, 'rpc_failed');
  assertEquals(c.sent.length, 0);
  assertEquals((await runInbox(GN, fake({ push: null }).deps)).skipped, 'push_not_configured');
});

Deno.test('guide_name: same auth as the other kinds through handle(); stranger gets 401, good call 200', async () => {
  const f = fake();
  const o = { authorized: (r: Request) => r.headers.get('x-test') === 'yes', deps: f.deps };
  const body = JSON.stringify({ kind: 'guide_name' });
  assertEquals((await handle(new Request('https://x.test/', { method: 'POST', body }), o)).status, 401);
  assertEquals(f.calls, []);
  const good = await handle(new Request('https://x.test/', { method: 'POST', body, headers: { 'x-test': 'yes' } }), o);
  assertEquals(good.status, 200);
  assertEquals((await good.json()).push.sent, 2);
});

Deno.test('existing kinds unchanged beside guide_name', async () => {
  assertEquals(claimKey(ev('guest_wrote'), NOW), `guest_wrote:1234567890:${Math.floor(NOW / 900_000)}`);
  assertEquals(claimKey(ev('handover'), NOW), `handover:${H}`);
  assertEquals(INBOX_BODY, { guest_wrote: 'A guest wrote on Messenger', handover: 'Cassy needs you on a guest chat' });
  assertEquals(parseEvent({ kind: 'guest_wrote', psid: '1' }), { ok: true, value: { kind: 'guest_wrote', psid: '1', handoffId: null } });
  const f = fake();
  await runInbox(ev('guest_wrote'), f.deps);
  assertEquals(f.sent[0].m, { title: 'Cascade Staff', body: 'A guest wrote on Messenger', url: './#inbox', tag: 'inbox' });
});

// ---- D-472: guest_answered and reply_twice. Body { kind, psid, guest_at }; claim key <kind>:<psid>:<guest_at>; recipients, url and tag as the inbox kinds. ----
const GA = Date.UTC(2026, 11, 4, 0, 0, 0);
Deno.test('D-472 parse: both kinds read kind, psid and an integer guest_at; nothing else is carried', () => {
  for (const kind of ['guest_answered', 'reply_twice'] as const) {
    const r = parseEvent({ kind, psid: '1234567890', guest_at: GA, text: 'secret', name: 'Ana' });
    assertEquals(r, { ok: true, value: { kind, psid: '1234567890', guestAt: GA } });
  }
});
Deno.test('D-472 parse: a bad psid, a missing, fractional, string or out-of-range guest_at is refused with a short code', () => {
  assertEquals(parseEvent({ kind: 'guest_answered', psid: 'bad psid!', guest_at: GA }), { ok: false, reason: 'bad_psid' });
  for (const g of [undefined, null, 1.5, String(GA), 0, -1, 5, 9e15]) assertEquals(parseEvent({ kind: 'reply_twice', psid: '12', guest_at: g }), { ok: false, reason: 'bad_guest_at' });
});
Deno.test('D-472 claim key: once per waiting guest message, and the existing keys are unchanged', () => {
  assertEquals(claimKey({ kind: 'guest_answered', psid: '12', guestAt: GA }, NOW), `guest_answered:12:${GA}`);
  assertEquals(claimKey({ kind: 'reply_twice', psid: '12', guestAt: GA }, NOW + 3_600_000), `reply_twice:12:${GA}`); // the clock does not move the key
  assertEquals(claimKey(ev('handover'), NOW), `handover:${H}`);
  assertEquals(claimKey(ev('guest_wrote'), NOW), `guest_wrote:1234567890:${Math.floor(NOW / 900_000)}`);
});
Deno.test('D-472 push: title and body per kind, inbox url and tag, inbox recipients; no name, contact, text or amount', async () => {
  const f = fake();
  await runInbox({ kind: 'guest_answered', psid: '1234567890', guestAt: GA }, f.deps);
  assertEquals(f.sent[0].m, { title: '💬 A guest has been answered', body: 'Please read the reply before adding another.', url: './#inbox', tag: 'inbox' });
  assertEquals(f.calls, ['recipients', `claim:guest_answered:1234567890:${GA}`, 'touch:s1', 'touch:s2']);
  const g = fake();
  await runInbox({ kind: 'reply_twice', psid: '1234567890', guestAt: GA }, g.deps);
  assertEquals(g.sent[0].m, { title: '⚖️ Two replies were sent', body: 'Please check that both say the same thing.', url: './#inbox', tag: 'inbox' });
  assert(!JSON.stringify(g.sent[0].m).includes('1234567890'));
});
Deno.test('D-472 push: a second ask for the same waiting message sends nothing (claim lost)', async () => {
  const f = fake({ claim: async () => false });
  const out = await runInbox({ kind: 'reply_twice', psid: '12', guestAt: GA }, f.deps);
  assertEquals(out.skipped, 'already_sent');
  assertEquals(f.sent.length, 0);
});

// ---- pricing_part_two: a booking earned an extra discount; one push a booking to the inbox phones, no name or amount ----
Deno.test('discount: parses with a booking id only, one claim a booking, and the lock screen says no name or amount', async () => {
  const id = 'AAAAAAAA-0000-4000-8000-000000000001', v = { kind: 'discount' as const, bookingId: id.toLowerCase() };
  assertEquals(parseEvent({ kind: 'discount', booking_id: id, guest: 'Maria', amount: 153 }), { ok: true, value: v });
  assertEquals(parseEvent({ kind: 'discount', booking_id: 'x' }), { ok: false, reason: 'bad_booking_id' });
  assertEquals(claimKey(v, 1), claimKey(v, 9e12));
  const sent: { body: string; url: string }[] = [];
  const out = await runInbox(v, { nowMs: () => 0, recipients: () => Promise.resolve([{ id: 's', endpoint: 'e', p256dh: 'p', auth: 'a' }]), noticeRecipients: () => Promise.resolve([]), notice: () => Promise.resolve(undefined), claim: () => Promise.resolve(true),
    deleteSub: () => Promise.resolve(), touchSub: () => Promise.resolve(), push: (_s, m) => { sent.push(m); return Promise.resolve({ ok: true } as never); }, log: () => {} });
  assertEquals([out.push.sent, sent[0].body, sent[0].url], [1, 'A guest discount needs you. Tap to open.', './#pricing/confirm']);
});

// unit_out, unit_check, unit_away and unit_ready: NOW is 11:07 am Manila.
const HOUSE = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
const AT = NOW / 1000 - 120; // 11:05 am
const out = (at: number = AT, early = false) => ({ kind: 'unit_out' as const, propertyId: HOUSE, at, early });
const chk = (at: number = AT) => ({ kind: 'unit_check' as const, propertyId: HOUSE, at });
const away = (at: number = AT) => ({ kind: 'unit_away' as const, propertyId: HOUSE, at });
const rdy = (at: number = AT) => ({ kind: 'unit_ready' as const, propertyId: HOUSE, at });
const zon = (at: number = AT) => ({ kind: 'unit_zones' as const, propertyId: HOUSE, at });
const off = (at: number = AT, on: ('tv' | 'lamp' | 'stove')[] = ['tv'], unknown: ('tv' | 'lamp' | 'stove')[] = [], air = false) => ({ kind: 'unit_off' as const, propertyId: HOUSE, at, on, unknown, air });

Deno.test('unit kinds: parse the house, an integer at and a boolean early; nothing else is carried', () => {
  assertEquals(parseEvent({ kind: 'unit_out', property_id: HOUSE, at: AT, name: 'Juan' }), { ok: true, value: out() });
  assertEquals(parseEvent({ kind: 'unit_out', property_id: HOUSE, at: AT, early: true }), { ok: true, value: out(AT, true) });
  assertEquals(parseEvent({ kind: 'unit_check', property_id: HOUSE, at: AT, early: true, name: 'Juan' }), { ok: true, value: chk() });
  assertEquals(parseEvent({ kind: 'unit_away', property_id: HOUSE, at: AT, early: true, name: 'Juan' }), { ok: true, value: away() });
  assertEquals(parseEvent({ kind: 'unit_ready', property_id: HOUSE, at: AT, name: 'Juan' }), { ok: true, value: rdy() });
  assertEquals(parseEvent({ kind: 'unit_zones', property_id: HOUSE, at: AT, name: 'Juan' }), { ok: true, value: zon() });
  for (const early of [null, 'true', 1]) assertEquals(parseEvent({ kind: 'unit_out', property_id: HOUSE, at: AT, early }), { ok: false, reason: 'bad_early' });
  for (const kind of ['unit_out', 'unit_check', 'unit_away', 'unit_ready', 'unit_zones']) {
    for (const property_id of [undefined, 'x', '11111111-1111-4111-8111-111111111111']) {
      assertEquals(parseEvent({ kind, property_id, at: AT }), { ok: false, reason: 'bad_property_id' });
    }
    for (const at of [undefined, null, '1791961500', 1.5, NaN]) assertEquals(parseEvent({ kind, property_id: HOUSE, at }), { ok: false, reason: 'bad_at' });
  }
});

Deno.test('unit kinds: the staff notice phones get one push with fixed words and no guest detail', async () => {
  for (const [e, key, body, url = './#unit', tag = 'unit-out'] of [
    [out(), `unit_out:${HOUSE}:${AT}`, 'Guest left 11:05 am. Knock first, then start.'],
    [out(AT, true), `unit_out:${HOUSE}:${AT}`, 'Guest may have left 11:05 am. Knock first.'],
    [chk(), `unit_check:${HOUSE}:${AT}`, 'Check-out time has passed. Please check, then tap Guest has left.'],
    [away(), `unit_away:${HOUSE}:${AT}`, 'Guest out since 11:05 am. This is still a stay. Do not go in.'],
    [rdy(), `unit_ready:${HOUSE}:${AT}`, 'The room is not marked ready for the next guest. If it is ready, please mark it in the app.', './#home', 'unit-ready'],
    [zon(), `unit_zones:${HOUSE}:${AT}`, 'Check-out is today. You can now see the zones in the app. Do not go in until the guest has left.', './#home', 'unit-zones'],
    [off(), `unit_off:${HOUSE}:${AT}`, 'The TV is still on after check-out. Please switch it off.', './#unit', 'unit-off'],
  ] as const) {
    const asked: string[] = [];
    const f = fake({ noticeRecipients: async (p, zones) => { asked.push(zones ? p + ' zones' : p); return subs; }, recipients: async () => { throw new Error('not the inbox phones'); } });
    assertEquals((await runInbox(e, f.deps)).push.sent, 2);
    assertEquals(asked, [e.kind === 'unit_zones' ? HOUSE + ' zones' : HOUSE]);
    assertEquals(f.calls[0], `claim:${key}`);
    assertEquals(f.sent[0].m, { title: 'Cascade Staff', body, url, tag });
  }
});

Deno.test('unit kinds: a second ask sends nothing, also when the same departure is sure later', async () => {
  const seen = new Set<string>();
  const f = fake({ claim: async (k) => !seen.has(k) && !!seen.add(k) });
  for (const e of [out(AT, true), out(AT, true), out(), out(), chk(), chk(), away(), away(), rdy(), rdy(), zon(), zon(), off(), off(AT, ['tv', 'lamp'])]) await runInbox(e, f.deps);
  assertEquals(f.sent.length, 12); // six messages (left, reminder, out, not ready, zones, still on), two phones
});

Deno.test('unit kinds: quiet hours (before 06:00, from 20:00 Manila) send and claim nothing', async () => {
  for (const [h, quiet] of [[21, true], [22, false], [11, false], [12, true]] as const) { // 05:00, 06:00, 19:00, 20:00 Manila
    const now = Date.UTC(2026, 9, 14, h, 0, 0);
    for (const e of [out(now / 1000 - 60), chk(now / 1000 - 60), away(now / 1000 - 60), rdy(now / 1000 - 60), zon(now / 1000 - 60), off(now / 1000 - 60)]) {
      const f = fake({ nowMs: () => now });
      const r = await runInbox(e, f.deps);
      assertEquals(r.skipped, quiet ? 'quiet_hours' : undefined);
      assertEquals(f.sent.length, quiet ? 0 : 2);
      if (quiet) assertEquals(f.calls, []);
    }
  }
});

Deno.test('unit kinds: a departure up to 12 hours back, a reminder up to 1 hour, an absence up to 24 hours, 5 minutes ahead for all', async () => {
  const s = NOW / 1000;
  for (const [e, sends] of [
    [out(s - 43200), true], [out(s - 43201), false], [out(s + 300), true], [out(s + 301), false],
    [chk(s - 3600), true], [chk(s - 3601), false], [chk(s + 300), true], [chk(s + 301), false],
    [zon(s - 3600), true], [zon(s - 3601), false], [rdy(s - 3600), true], [rdy(s - 3601), false], [rdy(s + 301), false],
    [off(s - 43200), true], [off(s - 43201), false], [off(s + 301), false],
    [away(s - 86400), true], [away(s - 86401), false], [away(s + 301), false],
  ] as const) {
    const f = fake();
    const r = await runInbox(e, f.deps);
    assertEquals(f.sent.length, sends ? 2 : 0);
    if (!sends) assertEquals([r.skipped, f.calls.length], ['not_important', 0]);
  }
});

Deno.test('unit_off: only known things pass, and at least one problem', () => {
  const b = { kind: 'unit_off', property_id: HOUSE, at: AT, on: ['tv'], unknown: ['stove'], air: true };
  assertEquals(parseEvent({ ...b, name: 'Juan' }), { ok: true, value: off(AT, ['tv'], ['stove'], true) });
  for (const bad of [{ on: ['fridge'] }, { on: ['toString'] }, { on: ['tv', 'tv'] }, { on: 'tv' }, { on: undefined }, { unknown: [1] }, { unknown: null }, { air: 'true' }, { on: [], unknown: [], air: false }]) {
    assertEquals(parseEvent({ ...b, ...bad }), { ok: false, reason: 'bad_things' });
  }
});

// Lloyd 2026-12-29: everyone is told when the guest checks in.
const inn = (at: number = AT) => ({ kind: 'unit_in' as const, propertyId: HOUSE, at });
Deno.test('unit_in: parse carries the house and the time only', () => {
  assertEquals(parseEvent({ kind: 'unit_in', property_id: HOUSE, at: AT, name: 'Juan', early: true }), { ok: true, value: inn() });
  assertEquals(parseEvent({ kind: 'unit_in', property_id: 'x', at: AT }), { ok: false, reason: 'bad_property_id' });
  assertEquals(parseEvent({ kind: 'unit_in', property_id: HOUSE, at: '1' }), { ok: false, reason: 'bad_at' });
});
Deno.test('unit_in: owner, admin and staff phones, each once; fixed words, no name; claimed once', async () => {
  const s = (id: string) => ({ id, endpoint: 'https://push.example/' + id, p256dh: 'p', auth: 'a' });
  const seen = new Set<string>();
  const f = fake({ recipients: async () => [s('owner'), s('admin')], noticeRecipients: async () => [s('admin'), s('cleaner')], claim: async (k) => !seen.has(k) && !!seen.add(k) });
  assertEquals((await runInbox(inn(), f.deps)).push.sent, 3);
  assertEquals([...seen], [`unit_in:${HOUSE}:${AT}`]);
  assertEquals(f.sent[0].m, { title: 'Cascade Staff', body: 'Guest checked in 11:05 am. Knock before you go in.', url: './#home', tag: 'unit-in' });
  await runInbox(inn(), f.deps);
  assertEquals(f.sent.length, 3);
});
Deno.test('unit_in: at night owner and admin only; a failed staff read still tells them; a failed admin read fails; an old check-in is not told', async () => {
  const s = (id: string) => ({ id, endpoint: 'https://push.example/' + id, p256dh: 'p', auth: 'a' });
  const night = Date.UTC(2026, 9, 14, 13, 0, 0); // 21:00 Manila
  const o = { recipients: async () => [s('owner')], noticeRecipients: async () => [s('cleaner')] };
  assertEquals((await runInbox(inn(night / 1000 - 60), fake({ ...o, nowMs: () => night }).deps)).push.sent, 1);
  assertEquals((await runInbox(inn(), fake({ ...o, noticeRecipients: async () => null }).deps)).push.sent, 1);
  assertEquals((await runInbox(inn(), fake({ ...o, recipients: async () => null }).deps)).ok, false);
  assertEquals((await runInbox(inn(AT - 13 * 3600), fake(o).deps)).push.sent, 0);
});

// unit_alert: the result check of the unit. AT is 11:05 am Manila, NOW 11:07 am.
const alr = (code = 'still_on', things = ['tv', 'kettle'], at: number = AT) => ({ kind: 'unit_alert', property_id: HOUSE, at, code, things });
const alrEvent = (b: unknown) => { const p = parseEvent(b); if (!p.ok) throw new Error(p.reason); return p.value; };
Deno.test('unit_alert: only known codes and things pass, and nothing else is carried', () => {
  assertEquals(parseEvent({ ...alr(), text: 'Juan' }), { ok: true, value: { kind: 'unit_alert', propertyId: HOUSE, at: AT, code: 'still_on', things: ['tv', 'kettle'] } });
  for (const code of [undefined, 'x', 'toString', 1]) assertEquals(parseEvent({ ...alr(), code }), { ok: false, reason: 'bad_code' });
  for (const things of [undefined, 'tv', [], ['fridge'], ['toString'], ['tv', 'tv'], [1]]) assertEquals(parseEvent({ ...alr(), things }), { ok: false, reason: 'bad_things' });
  assertEquals(parseEvent(alr('fridge', ['tv'])), { ok: false, reason: 'bad_things' });
  assertEquals(parseEvent({ ...alr(), property_id: 'x' }), { ok: false, reason: 'bad_property_id' });
  assertEquals(parseEvent({ ...alr(), at: '1' }), { ok: false, reason: 'bad_at' });
});
Deno.test('unit_alert: the exact words, one claim for each event and code, the inbox phones', async () => {
  for (const [code, things, body] of [
    ['still_on', ['tv', 'kettle'], 'The guest seems to be out since 11:05 am. Still on: TV, kettle plug. Check first, then switch off in the app.'],
    ['came_on', ['purifier'], 'Came on with the guest out: purifier. Last at 11:05 am. Please check.'],
    ['not_on', ['tv', 'exhaust', 'aircon'], 'Did not switch on: TV, exhaust, aircon. Please check.'],
    ['not_off', ['lamp', 'stove'], 'Did not switch off: lamp, stove. Please check.'],
    ['fridge', [], 'The fridge plug is off. Please switch it on.'],
    ['plugs', [], 'Three or more plugs went off in a stay. Please check the unit.'],
    ['air_warm', [], 'The aircon is on, but the room does not cool. Please check it.'],
    ['air_cool', [], 'The aircon still cools after the check-out. Please check it.'],
  ] as [string, string[], string][]) {
    const f = fake({ noticeRecipients: async () => { throw new Error('staff phones are not asked'); } });
    const out = await runInbox(alrEvent(alr(code, things)), f.deps);
    assertEquals(out.push.sent, 2);
    assertEquals(f.sent[0].m, { title: 'Cascade Staff', body, url: './#unit', tag: `unit-alert-${code}` });
    assert(f.calls.includes(`claim:unit_alert:${HOUSE}:${code}:${AT}`));
  }
});
Deno.test('unit_alert: a room that does not cool goes out at night, to owner and admin only; no Ready mark waits for the day and goes to staff too', async () => {
  const night = Date.UTC(2026, 9, 14, 19, 10), at = night / 1000 - 60; // 03:10 Manila
  const f = fake({ nowMs: () => night, noticeRecipients: async () => { throw new Error('staff phones are not asked'); } });
  assertEquals((await runInbox(alrEvent(alr('air_warm', [], at)), f.deps)).push.sent, 2);
  assertEquals((await runInbox(alrEvent(alr('no_ready', [], at)), fake({ nowMs: () => night }).deps)).skipped, 'quiet_hours');
  const g = fake({ noticeRecipients: async () => [subs[1], { ...subs[1], id: 's3' }] });
  await runInbox(alrEvent(alr('no_ready', [])), g.deps);
  assertEquals(g.sent.map((s) => s.id), ['s1', 's2', 's3']);
  assertEquals((g.sent[0].m as { body: string }).body, 'A guest may be arriving and the room has no Ready mark. Please check the room and mark it Ready.');
});
Deno.test('unit_alert: the stove goes out at night, to owner and admin only; other codes wait', async () => {
  const night = Date.UTC(2026, 9, 14, 19, 10), at = night / 1000 - 60; // 03:10 Manila
  const f = fake({ nowMs: () => night, noticeRecipients: async () => { throw new Error('staff phones are not asked'); } });
  assertEquals((await runInbox(alrEvent(alr('stove', [], at)), f.deps)).push.sent, 2);
  assertEquals((await runInbox(alrEvent(alr('fridge', [], at)), fake({ nowMs: () => night }).deps)).skipped, 'quiet_hours');
});
Deno.test('unit_alert: the stove also goes to the staff phones, each phone once', async () => {
  const f = fake({ noticeRecipients: async () => [subs[1], { ...subs[1], id: 's3' }] });
  await runInbox(alrEvent(alr('stove', [])), f.deps);
  assertEquals(f.sent.map((s) => s.id), ['s1', 's2', 's3']);
  assertEquals((f.sent[0].m as { body: string }).body, 'The stove is on and nobody is seen in the kitchen. Please ask the guest.');
});
Deno.test('unit_alert: too old, too far ahead or in the quiet hours sends and claims nothing; already claimed sends nothing', async () => {
  const sec = NOW / 1000;
  for (const [at, now, skipped] of [
    [sec - 7201, NOW, 'not_important'], [sec + 301, NOW, 'not_important'], [sec - 7199, NOW, undefined],
    [Date.UTC(2026, 9, 14, 12, 0) / 1000 - 60, Date.UTC(2026, 9, 14, 12, 0), 'quiet_hours'], [Date.UTC(2026, 9, 14, 12, 0) / 1000 - 60, Date.UTC(2026, 9, 14, 11, 59, 59), undefined],
  ] as [number, number, string | undefined][]) {
    const f = fake({ nowMs: () => now });
    assertEquals((await runInbox(alrEvent(alr('still_on', ['tv'], at)), f.deps)).skipped, skipped);
    if (skipped) assertEquals([f.calls, f.sent], [[], []]);
  }
  const g = fake({ claim: async () => false });
  assertEquals((await runInbox(alrEvent(alr()), g.deps)).skipped, 'already_sent');
  assertEquals(g.sent, []);
});

Deno.test('audit B4 A8: no phone got the push, so the claim goes back; one phone is enough to keep it', async () => {
  const dead: PushResult = { ok: false, status: 500, gone: false, transient: false };
  const freed: string[] = [];
  const f = fake({ results: [dead, dead], unclaim: async (k) => { freed.push(k); } });
  const out = await runInbox(ev('handover'), f.deps);
  assertEquals([out.ok, out.reason, freed], [false, 'push_failed', [`handover:${H}`]]);
  const g = fake({ results: [dead, ok], unclaim: async (k) => { freed.push(k); } });
  assertEquals((await runInbox(ev('handover'), g.deps)).ok, true);
  assertEquals(freed.length, 1);
});
