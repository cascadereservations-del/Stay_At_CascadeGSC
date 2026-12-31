// deno test --no-lock --allow-env --allow-read messenger-concierge/audit-b4.test.ts
// Audit B4 (2026-12-31): one test per fault. The database and the network are fakes; nothing is sent.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const mc = await import('./index.ts');

const now = new Date('2026-12-31T04:00:00Z'); // noon, Dec 31 in Manila
// deno-lint-ignore no-explicit-any
type Any = any;
/** A thread row per read (the last one repeats); every write and table read is recorded. */
function fakeDb(o: { rows?: Any[]; claim?: { data: unknown; error: unknown }; handoffs?: Any[]; insert?: { data: unknown; error: unknown } } = {}) {
  const writes: Array<{ table: string; op: string; v: Any }> = [], rpcs: Array<{ name: string; args: Any }> = [];
  let reads = 0;
  const rows = o.rows ?? [null];
  const q = (table: string, op = 'select'): Any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: table === 'concierge_handoffs' && op === 'select' ? o.handoffs ?? [] : [], error: null });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve(
      table === 'concierge_threads' ? { data: rows[Math.min(reads++, rows.length - 1)], error: null }
      : table === 'concierge_handoffs' && op === 'insert' ? o.insert ?? { data: { id: 'aaaaaaaa-0000-4000-8000-000000000000' }, error: null } : { data: null, error: null });
    if (k === 'upsert' || k === 'insert' || k === 'update') return (v: Any) => { writes.push({ table, op: String(k), v }); return q(table, String(k)); };
    return () => q(table, op);
  } });
  const db = { from: (t: string) => q(t), rpc: (name: string, args: Any) => { rpcs.push({ name, args }); return Promise.resolve(name === 'staff_push_claim_v1' && o.claim ? o.claim : { data: null, error: { message: 'not in test' } }); } };
  return { db: db as Any, writes, rpcs, saved: () => writes.filter((w) => w.table === 'concierge_threads' && w.op === 'upsert').at(-1)?.v };
}
const row = (extra: Any = {}) => ({ psid: '900100', guest_name: 'Ana', human_until: null, bot_turns: 1, last_risk: null, last_mid: null, booking_flow: null,
  history: [{ role: 'guest', text: 'hello', at: new Date(now.getTime() - 3_600_000).toISOString() }, { role: 'bot', text: 'Hello, Ana.', at: new Date(now.getTime() - 3_600_000).toISOString() }], ...extra });
async function turn(db: Any, text: string, accepted = true, mid = 'm1') {
  const calls: Array<{ fx: string; text?: string; detail?: Any }> = [];
  const fx = mc.probeEffects(calls as Any, 'Ana', now);
  const send = fx.send;
  fx.send = async (p, t, c) => { await send(p, t, c); return accepted; };
  fx.wait = () => Promise.resolve();
  await mc.handle(db, { sender: { id: '900100' }, recipient: { id: 'page' }, message: { mid, text } }, 'auto', fx, now);
  return { calls, sends: calls.filter((c) => c.fx === 'send'), ops: calls.filter((c) => c.fx === 'ops') };
}

Deno.test('C8: "3 days 2 nights" is priced as 2 nights', () => {
  for (const [said, out] of [['Jan 19, 3 days 2 nights, how much?', '2027-01-21'], ['how much 3 days 2 nights Jan 19', '2027-01-21'],
    ['Jan 19 5 days 4 nights po magkano', '2027-01-23'], ['3 days 2 nights from Jan 19 how much', '2027-01-21']]) {
    assertEquals(mc.pricedStay([said], now), { checkin: '2027-01-19', checkout: out }, said);
  }
});

Deno.test('C1: a host reply during the run wins; the hold and the host line are kept', async () => {
  const hold = new Date(now.getTime() + 30 * 86_400_000).toISOString();
  const hostLine = { role: 'bot', text: 'Host here.', at: now.toISOString() };
  const f = fakeDb({ rows: [row(), row({ human_until: hold, history: [...row().history, hostLine] })] });
  const r = await turn(f.db, 'thank you');
  assertEquals(r.sends.length, 0);
  assertEquals('human_until' in f.saved(), false);
  assertEquals(f.saved().history.map((h: Any) => h.text), ['hello', 'Hello, Ana.', 'Host here.', 'thank you']);
});

Deno.test('C2: a refused send is not shown as sent, and the host is told once', async () => {
  const f = fakeDb({ rows: [row()] });
  const r = await turn(f.db, 'thank you', false);
  assertEquals(r.ops.length, 1);
  assert(/did not accept/.test(r.ops[0].text!), r.ops[0].text);
  assertEquals(f.saved().history.at(-1).role, 'guest');
  assertEquals(f.saved().bot_turns, 1);
});

Deno.test('C3: a message id that is already claimed is not answered again; a claim error still answers', async () => {
  const dup = fakeDb({ rows: [row()], claim: { data: false, error: null } });
  assertEquals((await turn(dup.db, 'thank you')).sends.length, 0);
  assertEquals(dup.saved(), undefined);
  assertEquals(dup.rpcs.find((c) => c.name === 'staff_push_claim_v1')?.args, { p_key: 'turn:900100:m1' });
  const down = fakeDb({ rows: [row()], claim: { data: null, error: { message: 'down' } } });
  assertEquals((await turn(down.db, 'thank you')).sends.length, 1);
});

/** openHandoff with the network faked: every outward call is recorded. */
async function handoff(db: Any, text: string, risk: string, anyWording = false) {
  const net: Array<{ url: string; body: string }> = [];
  const real = globalThis.fetch;
  globalThis.fetch = ((u: Any, i: Any) => { net.push({ url: String(u), body: String(i?.body ?? '') }); return Promise.resolve(new Response('{"ok":true,"result":{}}')); }) as typeof fetch;
  Deno.env.set('TELEGRAM_BOT_TOKEN', 't'); Deno.env.set('TELEGRAM_CHAT_ID', '-1'); Deno.env.set('CASCADE_GEMINI_BOT_KEY', 'k');
  try { await mc.openHandoff(db, row() as Any, text, risk as Any, 'https://chat/900100', '', anyWording); await new Promise((r) => setTimeout(r, 20)); }
  finally { globalThis.fetch = real; for (const k of ['TELEGRAM_BOT_TOKEN', 'TELEGRAM_CHAT_ID', 'CASCADE_GEMINI_BOT_KEY']) Deno.env.delete(k); }
  return net;
}

Deno.test('C4: a failed handoff save still reaches the OPS chat', async () => {
  const net = await handoff(fakeDb({ insert: { data: null, error: { message: 'boom' } } }).db, 'can we bring a dog?', 'policy_exception');
  const ops = net.filter((c) => c.url.includes('api.telegram.org'));
  assertEquals(ops.length, 1);
  assert(ops[0].body.includes('https://chat/900100'), ops[0].body);
});

Deno.test('C5: an open question card does not swallow a later request for help', async () => {
  const f = fakeDb({ handoffs: [{ id: 'bbbbbbbb-1', guest_text: 'is there a hair dryer?' }] });
  await handoff(f.db, 'Priority help asked, stay not matched (check-in ?, initial ?)', 'uncertain', true);
  assertEquals(f.writes.filter((w) => w.table === 'concierge_handoffs' && w.op === 'insert').length, 1);
  const again = fakeDb({ handoffs: [{ id: 'bbbbbbbb-2', guest_text: 'Priority help asked, stay not matched (check-in ?, initial ?)' }] });
  await handoff(again.db, 'Priority help asked, stay not matched (check-in ?, initial B)', 'uncertain', true);
  assertEquals(again.writes.filter((w) => w.table === 'concierge_handoffs' && w.op === 'insert').length, 0);
});

Deno.test('C6: a safety report asks no model before the card goes out', async () => {
  const f = fakeDb();
  const net = await handoff(f.db, 'There is smoke', 'safety');
  assertEquals(net.filter((c) => !c.url.includes('api.telegram.org')).map((c) => new URL(c.url).host), []);
  assertEquals(f.writes.find((w) => w.table === 'concierge_handoffs' && w.op === 'insert')?.v.options, []);
});

Deno.test('C3: a claimed message whose turn never ended is told to the host once; an ended turn is not', async () => {
  const claims = (done: boolean) => {
    const f = fakeDb({ rows: [row()] });
    const taken = new Set<string>(['turn:900100:m1', ...(done ? ['done:900100:m1'] : [])]);
    f.db.rpc = (name: string, a: Any) => Promise.resolve(name === 'staff_push_claim_v1' ? { data: !taken.has(a.p_key) && !!taken.add(a.p_key), error: null } : { data: null, error: { message: 'no' } });
    return { f, taken };
  };
  const lost = claims(false);
  const first = await turn(lost.f.db, 'There is smoke');
  assertEquals([first.sends.length, first.ops.length], [0, 1]);
  assert(first.ops[0].text!.includes('https://www.facebook.com/messages/t/900100'));
  assertEquals((await turn(lost.f.db, 'There is smoke')).ops.length, 0);
  assertEquals((await turn(claims(true).f.db, 'There is smoke')).ops.length, 0);
  const ran = claims(false); ran.taken.delete('turn:900100:m1');
  await turn(ran.f.db, 'thank you');
  assert(ran.taken.has('done:900100:m1'));
});

Deno.test('C1: a late host hold pages the host, and an unsent reply does not advance the booking', async () => {
  const hold = new Date(now.getTime() + 30 * 86_400_000).toISOString();
  const late = fakeDb({ rows: [row(), row({ human_until: hold })] });
  const r = await turn(late.db, 'I want to book Jan 19 to 21');
  assertEquals([r.sends.length, r.ops.length, r.calls.filter((c) => c.fx === 'inbox').length], [0, 1, 1]);
  assertEquals(late.saved().booking_flow, null);
  const refused = fakeDb({ rows: [row()] });
  await turn(refused.db, 'I want to book Jan 19 to 21', false);
  assertEquals(refused.saved().booking_flow, null);
  const ok = fakeDb({ rows: [row()] });
  await turn(ok.db, 'I want to book Jan 19 to 21');
  assert(ok.saved().booking_flow, 'a delivered reply starts the booking');
});

Deno.test('C8: nights in words and 3D2N', () => {
  for (const [said, out] of [['3 days two nights', '21'], ['two nights', '21'], ['dalawang gabi', '21'], ['3D2N', '21'], ['3d/2n', '21'],
    ['3 days', '22'], ['2-3 nights', '22'], ['3 nights 4 days', '22'], ['3 araw 2 gabi', '21'], ['tatlong gabi', '22'], ['seven nights', '26'], ['3 days one night', '20'], ['isang gabi', '20']]) {
    assertEquals(mc.pricedStay([`Jan 19, ${said}, how much?`], now), { checkin: '2027-01-19', checkout: `2027-01-${out}` }, said);
  }
});
