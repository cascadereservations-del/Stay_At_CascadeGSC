// deno test --no-check --allow-env messenger-concierge/id-capture.test.ts
// SPEC-45 (D-320.6): a guest's ID photo in Messenger. The pure plan (id-capture.ts) and the real handle() with the probe effects and
// an in-memory db (no network): id saved as the guest's own, mismatch -> companion, no booking -> nothing, host-held -> no line,
// 3 reads a day, a refused save, a non-ID photo keeps the stray-receipt path.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { bookingIdOf, ID_READS_PER_DAY, idOpsLine, manilaDay, mayRead, planId } from './id-capture.ts';
import { idThanks } from './persona.ts';
import { lintReply, toneRules } from './voice.ts';
import { setProviderKey } from '../_shared/cascade-core/providers.ts';
import type { Flow } from './booking.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, probeEffects, graphPermission, idSave } = await import('./index.ts');

const now = new Date('2026-10-18T01:55:00Z');
const BID = '6f1c2a3b-0000-4000-8000-000000000001';
const GUEST = 'Angeleen Luz Villanueva';

// ---- the pure plan -------------------------------------------------------------------------------------------------------
Deno.test('planId: an ID whose name matches the booking is the guest\'s own; a mismatch is a companion', () => {
  const own = planId({ kind: 'id', name: 'Angeleen Villanueva', idType: 'passport' }, { bookingId: BID, bookingName: GUEST, hostHeld: false });
  assertEquals(own, { act: 'save', bookingId: BID, name: 'Angeleen Villanueva', idType: 'passport', own: true, guestLine: true });
  const other = planId({ kind: 'id', name: 'Maria Santos Cruz', idType: 'national_id' }, { bookingId: BID, bookingName: GUEST, hostHeld: false });
  assertEquals(other.act === 'save' && other.own, false);
  // a first name alone never proves it is the guest: companion, ID on file not marked
  const thin = planId({ kind: 'id', name: 'Angeleen Villanueva', idType: 'passport' }, { bookingId: BID, bookingName: 'Angel', hostHeld: false });
  assertEquals(thin.act === 'save' && thin.own, false);
});
Deno.test('planId: chat and other reads save nothing; no booking saves nothing; a host-held chat saves with no guest line', () => {
  assertEquals(planId({ kind: 'other' }, { bookingId: BID, bookingName: GUEST, hostHeld: false }), { act: 'none', reason: 'not_id' });
  assertEquals(planId({ kind: 'chat', names: [GUEST], phone: null }, { bookingId: BID, bookingName: GUEST, hostHeld: false }), { act: 'none', reason: 'not_id' });
  assertEquals(planId({ kind: 'id', name: GUEST, idType: 'passport' }, { bookingId: null, bookingName: null, hostHeld: false }), { act: 'none', reason: 'no_booking' });
  const held = planId({ kind: 'id', name: GUEST, idType: 'passport' }, { bookingId: BID, bookingName: GUEST, hostHeld: true });
  assertEquals(held.act === 'save' && held.guestLine, false);
});
Deno.test('mayRead: no booking, then 3 reads per Manila day, the count resets the next day', () => {
  assertEquals(mayRead(null, null, now), { ok: false, reason: 'no_booking' });
  const day = manilaDay(now);
  assertEquals(mayRead(BID, undefined, now), { ok: true, next: { day, n: 1 } });
  assertEquals(mayRead(BID, { day, n: ID_READS_PER_DAY - 1 }, now), { ok: true, next: { day, n: ID_READS_PER_DAY } });
  assertEquals(mayRead(BID, { day, n: ID_READS_PER_DAY }, now), { ok: false, reason: 'cap' });
  assertEquals(mayRead(BID, { day: '2026-10-17', n: 9 }, now), { ok: true, next: { day, n: 1 } });
  assertEquals(manilaDay(new Date('2026-10-17T16:30:00Z')), '2026-10-18'); // 00:30 in Manila
});
Deno.test('bookingIdOf: a uuid at any age, or the probe marker; anything else is no booking', () => {
  assertEquals(bookingIdOf({ booking_id: BID }), BID);
  assertEquals(bookingIdOf({ booking_id: 'probe' }), 'probe');
  assertEquals(bookingIdOf({ booking_id: 'b-angel' }), null);
  assertEquals(bookingIdOf(null), null);
});
Deno.test('the guest line: calm, no exclamation, no name read, no number, passes the voice rules in every register', () => {
  for (const l of ['en', 'tl', 'bis'] as const) {
    const m = idThanks(l);
    assertEquals(lintReply(m), [], `${l}: ${m}`);
    assertEquals(toneRules(m, l), [], `${l}: ${m}`);
    assert(!/!|\d/.test(m), m);
  }
  assertEquals(idThanks('en'), 'Thank you, we have your ID for the reservation. It is kept privately and only the host sees it.');
});
Deno.test('the OPS notice: what happened first, the ID type, match or companion, never the name read', () => {
  const p = (own: boolean, guestLine = true) => ({ act: 'save' as const, bookingId: BID, name: 'Maria Santos Cruz', idType: 'national_id' as const, own, guestLine });
  const own = idOpsLine('Angel', p(true), { ok: true }, 'L');
  assert(own.startsWith('Angel sent an ID in Messenger; saved to the guest record as a national ID.'), own);
  const comp = idOpsLine('Angel', p(false), { ok: true }, 'L');
  assert(/as a companion \(a national ID\)/.test(comp) && /does not match the booking name/.test(comp), comp);
  const no = idOpsLine(null, p(true), { ok: false, reason: 'not_confirmed' }, 'L');
  assert(no.startsWith('A guest sent an ID in Messenger; it was not saved (the booking is not confirmed yet).'), no);
  const held = idOpsLine('Angel', p(true, false), { ok: true }, 'L', { held: true, said: 'ID ko po, call 09171234567, paid PHP 2,500' });
  assert(/handling this chat/.test(held) && /> ID ko po/.test(held) && !/09171234567|2,500/.test(held), held);
  // a safety hold is quiet too, but nobody took the chat over: no "you are handling" line, no relay (the safety alert carries the text)
  const quiet = idOpsLine('Angel', p(true, false), { ok: true }, 'L', { held: false, said: 'hello' });
  assert(!/handling this chat|hello/.test(quiet), quiet);
  assert(/not saved \(the name read was not accepted\)/.test(idOpsLine('Angel', p(true), { ok: false, reason: 'bad_name' }, 'L')));
  for (const t of [own, comp, no]) assert(!/Maria|Santos|Cruz|PHP|₱/.test(t), t);
});
Deno.test('graphPermission: (#10) and 2xx permission codes, not other Graph errors', () => {
  assert(graphPermission({ code: 10, message: '(#10) Application does not have permission for this action' }));
  assert(graphPermission({ code: 230, message: 'Requires pages_messaging permission' }));
  assert(!graphPermission({ code: 100, message: 'Invalid parameter' }));
  assert(!graphPermission(undefined));
});

// ---- the real handle() ----------------------------------------------------------------------------------------------------
type Call = { fx: string; text?: string; detail?: Record<string, unknown> };
// deno-lint-ignore no-explicit-any
function fakeDb(row: any, booking: any) {
  // deno-lint-ignore no-explicit-any
  const writes: Array<{ table: string; v: any }> = [];
  // deno-lint-ignore no-explicit-any
  const q = (table: string): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: [], error: null });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve({ data: table === 'concierge_threads' ? row : table === 'booking_inquiries' ? booking : null, error: null });
    // deno-lint-ignore no-explicit-any
    if (k === 'upsert' || k === 'insert' || k === 'update') return (v: any) => { writes.push({ table, v }); return q(table); };
    return () => q(table);
  } });
  return { db: { from: (t: string) => q(t), rpc: () => Promise.resolve({ data: [], error: null }) }, writes };
}
const realFetch = globalThis.fetch;
const ago = (m: number) => new Date(now.getTime() - m * 60_000).toISOString();
/** A confirmed booking well past lastRef's 8 days (an ID often comes near check-in). */
const booked = (extra: Partial<Flow> = {}): Flow => ({ step: 'confirmed', checkin: '2026-10-19', checkout: '2026-10-22', pax: 2, lang: 'en', name: GUEST, ref: 'DIR-ANGEL', booking_id: BID,
  started_at: ago(20 * 1440), updated_at: ago(15 * 1440), ...extra });
// deno-lint-ignore no-explicit-any
async function photo(o: { flow?: Flow | null; idName?: string; human?: string | null; url?: string; saveFails?: string; booking?: any; text?: string; profile?: string } = {}) {
  globalThis.fetch = (() => Promise.resolve(new Response('{}', { status: 500 }))) as typeof fetch; // no network
  setProviderKey('test');
  const row = { psid: 'probe:id45', guest_name: o.profile ?? 'Angel', human_until: o.human ?? null, bot_turns: 1, last_risk: null, last_mid: null, booking_flow: o.flow === undefined ? booked() : o.flow,
    history: [{ role: 'guest', text: 'Here is my ID po', at: ago(5) }, { role: 'bot', text: 'Thank you.', at: ago(4) }] };
  const { db, writes } = fakeDb(row, o.booking === undefined ? { guest_name: GUEST, checkout_date: '2026-10-22' } : o.booking);
  const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  const fx = probeEffects(calls as any, o.idName ?? GUEST, now);
  if (o.saveFails) fx.idSave = (_db, plan) => { calls.push({ fx: 'id_save', detail: { own: plan.own } }); return Promise.resolve({ ok: false, reason: o.saveFails }); };
  try {
    // deno-lint-ignore no-explicit-any
    await handle(db as any, { sender: { id: 'probe:id45' }, recipient: { id: 'page' }, message: { mid: 'm-' + Math.random(), text: o.text, attachments: [{ type: 'image', payload: { url: o.url ?? 'https://example.invalid/id.jpg' } }] } }, 'auto', fx, now);
  } finally { globalThis.fetch = realFetch; setProviderKey(null); }
  const reply = calls.filter((c) => c.fx === 'send').map((c) => c.text).join('\n\n');
  const ops = calls.filter((c) => c.fx === 'ops').map((c) => c.text ?? '');
  const saved = writes.filter((w) => w.table === 'concierge_threads').at(-1)?.v;
  return { reply, ops, calls, saved };
}

Deno.test('handle: the guest\'s own ID is saved (ID on file), the guest gets the thank-you, OPS one text notice; no name, no handoff', async () => {
  const r = await photo();
  assertEquals(r.calls.find((c) => c.fx === 'id_save')?.detail?.own, true);
  assertEquals(r.reply, idThanks('en'));
  assertEquals(r.ops.length, 1);
  assert(r.ops[0].includes('Angel sent an ID in Messenger; saved to the guest record as a national ID.'), r.ops[0]);
  assert(!r.calls.some((c) => c.fx === 'handoff'));
  assertEquals(r.saved.booking_flow.id_reads, { day: manilaDay(now), n: 1 });
  assertEquals(r.saved.booking_flow.updated_at, booked().updated_at); // the read count never revives a lapsed flow
});
Deno.test('handle: a different name on the ID is saved as a companion and OPS says so', async () => {
  const r = await photo({ idName: 'Maria Santos Cruz' });
  assertEquals(r.calls.find((c) => c.fx === 'id_save')?.detail?.own, false);
  assertEquals(r.reply, idThanks('en'));
  assert(/as a companion/.test(r.ops[0]) && !/Maria/.test(r.ops.join('\n')), r.ops[0]);
});
Deno.test('handle: no booking on the thread - no ID read at all (today\'s attachment path)', async () => {
  const r = await photo({ flow: null });
  assert(!r.calls.some((c) => c.fx === 'id_read' || c.fx === 'id_save'));
  assert(r.reply !== idThanks('en'));
});
Deno.test('handle: a host-held chat (D-317) still saves the ID, sends the guest nothing, and OPS gets one notice', async () => {
  const r = await photo({ human: new Date(now.getTime() + 86_400_000).toISOString() });
  assertEquals(r.calls.find((c) => c.fx === 'id_save')?.detail?.guest_line, false);
  assertEquals(r.reply, '');
  assertEquals(r.ops.length, 1);
  assert(/handling this chat/.test(r.ops[0]), r.ops[0]);
});
Deno.test('handle: the fourth photo of the Manila day is not read', async () => {
  const r = await photo({ flow: booked({ id_reads: { day: manilaDay(now), n: ID_READS_PER_DAY } }) });
  assert(!r.calls.some((c) => c.fx === 'id_read'));
  assertEquals(r.saved.booking_flow.id_reads.n, ID_READS_PER_DAY);
});
Deno.test('handle: a refused save - nothing saved, the guest gets the file line, OPS says it was not saved', async () => {
  const r = await photo({ saveFails: 'not_confirmed' });
  assert(r.reply.startsWith('Thank you, we have your file'), r.reply);
  assert(/it was not saved \(the booking is not confirmed yet\)/.test(r.ops[0]), r.ops[0]);
});
Deno.test('handle: a photo that is not an ID keeps the stray-receipt path', async () => {
  const r = await photo({ url: 'https://example.invalid/receipt.jpg', flow: booked({ step: 'receipt_sent', updated_at: ago(60) }) }); // inside lastRef's 8 days
  assertEquals(r.calls.find((c) => c.fx === 'id_read')?.detail?.kind, 'other');
  assert(!r.calls.some((c) => c.fx === 'id_save'));
  assert(r.calls.some((c) => c.fx === 'handoff' && c.detail?.risk === 'payment'));
  assertEquals(r.saved.booking_flow.id_reads.n, 1); // the stray-receipt branch keeps the count: the cap advances
});
Deno.test('handle: a booking whose stay is over, or a missing booking row - no read, no upload', async () => {
  for (const booking of [{ guest_name: GUEST, checkout_date: '2026-10-10' }, null]) {
    const r = await photo({ booking });
    assert(!r.calls.some((c) => c.fx === 'id_read' || c.fx === 'id_save'), JSON.stringify(booking));
  }
  const today = await photo({ booking: { guest_name: GUEST, checkout_date: '2026-10-18' } }); // check-out day still counts
  assertEquals(today.calls.find((c) => c.fx === 'id_save')?.detail?.own, true);
});
Deno.test('handle: no reservation name - companion only, never the Facebook profile name', async () => {
  const r = await photo({ booking: { guest_name: null, checkout_date: '2026-10-22' }, flow: booked({ name: undefined }), profile: GUEST });
  assertEquals(r.calls.find((c) => c.fx === 'id_save')?.detail?.own, false);
});
Deno.test('handle: a host-held chat - the words sent with the ID reach OPS in the notice, money and phone masked', async () => {
  const r = await photo({ human: new Date(now.getTime() + 86_400_000).toISOString(), text: 'ID ko po, 09171234567, paid PHP 2,500' });
  assertEquals(r.ops.length, 1);
  assert(/> ID ko po/.test(r.ops[0]) && !/09171234567|2,500/.test(r.ops[0]), r.ops[0]);
});
Deno.test('handle: a bad_name refusal is not a save', async () => {
  const r = await photo({ saveFails: 'bad_name' });
  assert(r.reply.startsWith('Thank you, we have your file'), r.reply);
  assert(/not saved/.test(r.ops[0]), r.ops[0]);
});

// ---- W2: idSave goes through the shared store (metadata strip, upload, link, remove on refusal) ----------------------------------------
const W2_JPEG = Uint8Array.from([0xff, 0xd8, 0xff, 0xe0, 0, 4, 0x4a, 0x46, 0xff, 0xe1, 0, 6, 0x45, 0x78, 0x69, 0x66, 0xff, 0xda, 0, 2, 1, 2, 3, 0xff, 0xd9]);
const W2_CLEAN = [0xff, 0xd8, 0xff, 0xe0, 0, 4, 0x4a, 0x46, 0xff, 0xda, 0, 2, 1, 2, 3, 0xff, 0xd9];
function w2Db(rpc: { data?: unknown; error?: unknown }) {
  const up: Array<{ path: string; bytes: Uint8Array; opts: unknown }> = [], removed: string[] = [], rpcs: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const db = { storage: { from: (_b: string) => ({ upload: (path: string, bytes: Uint8Array, opts: unknown) => { up.push({ path, bytes, opts }); return Promise.resolve({ error: null }); }, remove: (p: string[]) => { removed.push(...p); return Promise.resolve({}); } }) },
    rpc: (fn: string, args: Record<string, unknown>) => { rpcs.push({ fn, args }); return Promise.resolve({ data: rpc.data ?? null, error: rpc.error ?? null }); } };
  return { db, up, removed, rpcs };
}
const w2Plan = { act: 'save' as const, bookingId: BID, name: 'Angel Example', idType: 'passport' as const, own: true, guestLine: false };
// deno-lint-ignore no-explicit-any
const w2Img = (bytes: Uint8Array): any => ({ read: { kind: 'id' }, bytes, ext: 'jpg', mime: 'image/jpeg' });
Deno.test('W2 idSave: stripped bytes reach upload, same path shape, the RPC links that path', async () => {
  const r = w2Db({ data: { ok: true } });
  // deno-lint-ignore no-explicit-any
  assertEquals(await idSave(r.db as any, w2Plan as any, w2Img(W2_JPEG)), { ok: true });
  assertEquals(r.up.length, 1);
  assertEquals(Array.from(r.up[0].bytes), W2_CLEAN);
  assertEquals(r.up[0].opts, { contentType: 'image/jpeg', upsert: false });
  assert(/^[0-9a-f-]{36}\/[0-9a-f-]{36}\.jpg$/.test(r.up[0].path));
  assertEquals(r.rpcs[0].fn, 'concierge_save_guest_id_v1');
  assertEquals(r.rpcs[0].args.p_path, r.up[0].path);
  assertEquals(r.rpcs[0].args.p_companion_id, r.up[0].path.split('/')[0]);
  assertEquals([r.rpcs[0].args.p_booking_id, r.rpcs[0].args.p_name, r.rpcs[0].args.p_id_type, r.rpcs[0].args.p_mark_id_on_file], [BID, 'Angel Example', 'passport', true]);
  assertEquals(r.removed, []);
});
Deno.test('W2 idSave: a refused link removes the uploaded object and keeps the reason codes', async () => {
  const r = w2Db({ data: { ok: false, reason: 'too_many' } });
  // deno-lint-ignore no-explicit-any
  assertEquals(await idSave(r.db as any, w2Plan as any, w2Img(W2_JPEG)), { ok: false, reason: 'too_many' });
  assertEquals(r.removed, [r.up[0].path]);
  const e = w2Db({ error: { message: 'boom' } });
  // deno-lint-ignore no-explicit-any
  assertEquals(await idSave(e.db as any, w2Plan as any, w2Img(W2_JPEG)), { ok: false, reason: 'rpc_error' });
  assertEquals(e.removed, [e.up[0].path]);
});
Deno.test('W2 idSave: bytes that cannot be cleaned are never uploaded; OPS reads "could not be stored"', async () => {
  const r = w2Db({ data: { ok: true } });
  // deno-lint-ignore no-explicit-any
  const out = await idSave(r.db as any, w2Plan as any, w2Img(new Uint8Array(40)));
  assertEquals(out, { ok: false, reason: 'upload_failed' });
  assertEquals(r.up.length, 0);
  assert(idOpsLine('Angel', w2Plan, out, 'https://x.invalid').includes('(the photo could not be stored)'));
});
Deno.test('W2: the guest-facing success text is unchanged (exact)', () => {
  assertEquals(idThanks('en'), 'Thank you, we have your ID for the reservation. It is kept privately and only the host sees it.');
});
