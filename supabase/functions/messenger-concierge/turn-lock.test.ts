// deno test --no-lock --allow-env --allow-read messenger-concierge/turn-lock.test.ts
// One turn at a time for a guest. The database keeps real state (thread row, claim rows); nothing is sent.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const mc = await import('./index.ts');

const now = new Date('2026-12-31T04:00:00Z'); // noon, Dec 31 in Manila
const BUSY = 'busy:900100';
// deno-lint-ignore no-explicit-any
type Any = any;
function world(o: { claimsDown?: boolean; row?: Any } = {}) {
  const state: { row: Any } = { row: o.row ?? null }, claims = new Map<string, string>();
  let stamp = 0;
  const from = (table: string): Any => {
    let op = 'select', value: Any; const eq: Record<string, string> = {};
    const run = () => {
      if (table === 'concierge_threads') {
        if (op === 'upsert') state.row = { ...(state.row ?? {}), ...structuredClone(value) };
        return { data: op === 'select' ? structuredClone(state.row) : null, error: null };
      }
      if (table === 'staff_push_claims') {
        if (o.claimsDown) return { data: null, error: { message: 'down' } };
        const at = claims.get(eq.key);
        if (op === 'delete' && at && (!eq.claimed_at || eq.claimed_at === at)) claims.delete(eq.key);
        return { data: op === 'select' && at ? { claimed_at: at } : null, error: null };
      }
      return { data: op === 'insert' ? { id: 'aaaaaaaa-0000-4000-8000-000000000000' } : [], error: null };
    };
    const q: Any = new Proxy({}, { get(_t, k) {
      if (k === 'then') return (res: (x: unknown) => void) => res(run());
      if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve(((r) => ({ ...r, data: Array.isArray(r.data) ? null : r.data }))(run()));
      if (k === 'upsert' || k === 'insert' || k === 'update' || k === 'delete') return (v: Any) => { op = String(k); value = v; return q; };
      if (k === 'eq') return (c: string, v: string) => { eq[c] = v; return q; };
      return () => q;
    } });
    return q;
  };
  const rpc = (name: string, a: Any) => {
    if (name !== 'staff_push_claim_v1' || o.claimsDown) return Promise.resolve({ data: null, error: { message: 'no' } });
    const free = !claims.has(a.p_key);
    if (free) claims.set(a.p_key, `t${++stamp}`);
    return Promise.resolve({ data: free, error: null });
  };
  return { db: { from, rpc } as Any, state, claims };
}
let mid = 0;
function send(db: Any, text: string, o: { onSend?: () => Promise<void>; onWait?: (n: number) => Promise<void> | void } = {}) {
  const calls: Any[] = [], waits: number[] = [];
  const fx = mc.probeEffects(calls, 'Ana', now);
  const real = fx.send;
  fx.send = async (p, t, c) => { await o.onSend?.(); return await real(p, t, c); };
  fx.wait = async (ms) => { waits.push(ms); await o.onWait?.(waits.length); await new Promise((r) => setTimeout(r, 1)); };
  const done = mc.handle(db, { sender: { id: '900100' }, recipient: { id: 'page' }, message: { mid: `m${++mid}`, text } }, 'auto', fx, now);
  return { done, waits, sends: () => calls.filter((c) => c.fx === 'send') };
}
const texts = (w: ReturnType<typeof world>, role: string) => w.state.row.history.filter((h: Any) => h.role === role).map((h: Any) => h.text);

Deno.test('two messages at the same time: two answers, both kept in order, and the booking has both steps', async () => {
  const w = world();
  let open = () => {};
  const gate = new Promise<void>((r) => open = r);
  const first = send(w.db, 'I want to book Jan 19 to 21', { onSend: () => gate });
  await new Promise((r) => setTimeout(r, 20));
  const second = send(w.db, '2 adults', { onWait: () => open() });
  setTimeout(open, 200); // the old code never waits
  await Promise.all([first.done, second.done]);
  assertEquals([first.sends().length, second.sends().length], [1, 1]);
  assertEquals(texts(w, 'guest'), ['I want to book Jan 19 to 21', '2 adults']);
  assertEquals(texts(w, 'bot').length, 2);
  assertEquals([w.state.row.booking_flow.checkin, w.state.row.booking_flow.pax], ['2027-01-19', 2]);
  assertEquals(w.claims.has(BUSY), false);
});

Deno.test('a single message does not wait and leaves no lock', async () => {
  const w = world();
  const r = send(w.db, 'thank you');
  await r.done;
  assertEquals([r.waits.length, r.sends().length, w.claims.has(BUSY)], [0, 1, false]);
});

Deno.test('a lock left by a stopped run costs one wait, then heals', async () => {
  const w = world();
  w.claims.set(BUSY, 'old');
  const r = send(w.db, 'thank you');
  await r.done;
  assertEquals([r.waits.length, r.sends().length, w.claims.has(BUSY)], [25, 1, false]);
  const next = send(w.db, 'thanks');
  await next.done;
  assertEquals(next.waits.length, 0);
});

Deno.test('a claim error still answers, without a wait', async () => {
  const w = world({ claimsDown: true });
  const r = send(w.db, 'thank you');
  await r.done;
  assertEquals([r.waits.length, r.sends().length], [0, 1]);
});

Deno.test('a host reply during a wait holds at once and silences Cassy', async () => {
  const w = world({ row: { psid: '900100', guest_name: 'Ana', bot_turns: 0, history: [] } }); // the column defaults of a real row
  w.claims.set(BUSY, 'other');
  let held = false;
  const r = send(w.db, 'thank you', { onWait: async (n) => {
    if (n !== 1) return;
    await mc.handle(w.db, { sender: { id: 'page' }, recipient: { id: '900100' }, message: { mid: 'echo1', is_echo: true, text: 'Host here.' } }, 'auto', mc.probeEffects([], 'Ana', now), now);
    held = !!w.state.row.human_until;
    w.claims.delete(BUSY);
  } });
  await r.done;
  assertEquals([held, r.sends().length], [true, 0]);
});

Deno.test('an emergency does not wait, leaves the other lock and does not rewrite its booking step', async () => {
  const flow = { step: 'pax', checkin: '2027-01-19', checkout: '2027-01-21', updated_at: now.toISOString(), started_at: now.toISOString(), lang: 'en' };
  const w = world({ row: { psid: '900100', guest_name: 'Ana', human_until: null, bot_turns: 0, history: [], booking_flow: flow } });
  w.claims.set(BUSY, 'other');
  const upserts: Any[] = [];
  const db = { rpc: w.db.rpc, from: (t: string) => { const q = w.db.from(t); return t !== 'concierge_threads' ? q : new Proxy(q, { get: (x, k) => k === 'upsert' ? (v: Any) => { upserts.push(v); return x.upsert(v); } : x[k] }); } };
  const r = send(db, 'There is smoke in the kitchen');
  await r.done;
  assertEquals(r.waits.length, 0);
  assertEquals(w.claims.get(BUSY), 'other');
  assert(upserts.length === 1 && !('booking_flow' in upserts[0]), JSON.stringify(upserts));
});

Deno.test('a dead lock with two waiters: they never overlap and no line is lost', async () => {
  for (let round = 0; round < 40; round++) {
    const w = world();
    w.claims.set(BUSY, 'old');
    let active = 0, most = 0;
    const onSend = async () => { most = Math.max(most, ++active); await new Promise((r) => setTimeout(r, 5)); active--; };
    const a = send(w.db, 'thank you', { onSend }), b = send(w.db, 'thanks', { onSend });
    await Promise.all([a.done, b.done]);
    assertEquals([most, texts(w, 'guest').length, texts(w, 'bot').length, w.claims.has(BUSY)], [1, 2, 2, false], `round ${round}`);
  }
});

Deno.test('a holder that changes during the wait keeps its lock; the waiter goes on without it', async () => {
  const w = world();
  w.claims.set(BUSY, 'old');
  const r = send(w.db, 'thank you', { onWait: (n) => { if (n === 20) w.claims.set(BUSY, 'new'); } });
  await r.done;
  assertEquals([r.waits.length, r.sends().length, w.claims.get(BUSY)], [40, 1, 'new']);
});

Deno.test('fire and smoke words never wait', async () => {
  for (const said of ['There is smoke', 'may sunog po', 'naay aso sa kusina', 'may usok', 'naay kalayo', 'fire!']) {
    const w = world();
    w.claims.set(BUSY, 'other');
    const r = send(w.db, said);
    await r.done;
    assertEquals([r.waits.length, w.claims.get(BUSY)], [0, 'other'], said);
  }
});

Deno.test('the lost-message watch allows for the lock wait', async () => {
  const w = world();
  w.claims.set('turn:900100:m9001', 'other');
  mid = 9000;
  const r = send(w.db, 'thank you');
  await r.done;
  assertEquals(r.waits, [130_000]);
});
