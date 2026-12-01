// Owner Airbnb tab (3.4.68): runs the REAL index.ts (and supabase-js) against a fake network, to see which thread read each access level reaches.
// The threads here are thank-yous, so the draft answers 'ack' and calls no model.
import { assert, assertEquals } from 'jsr:@std/assert@1';

const URL_ = 'https://wiring.test', RES = '11111111-1111-4111-8111-111111111111';
// The env is shared by every test file of a run, so it is set for one request only (index.ts reads it per request).
const ENV = { SUPABASE_URL: URL_, SUPABASE_ANON_KEY: 'anon-key', SUPABASE_SERVICE_ROLE_KEY: 'service-key' };
function setEnv(): () => void {
  const before = Object.keys(ENV).map((k) => [k, Deno.env.get(k)] as const);
  for (const [k, v] of Object.entries(ENV)) Deno.env.set(k, v);
  return () => { for (const [k, v] of before) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v); };
}

let handler!: (req: Request) => Promise<Response>;
const realServe = Deno.serve;
// deno-lint-ignore no-explicit-any
(Deno as any).serve = (h: typeof handler) => { handler = h; };
await import('./index.ts');
// deno-lint-ignore no-explicit-any
(Deno as any).serve = realServe;

const AT = '2026-11-30T01:00:00+00:00';
const stored = [{ id: 'm1', reservation_id: RES, sent_at: AT, body_masked: 'Thank you!', airbnb_reservations: { guest_name: 'Demo Guest', checkin_date: '2026-12-05', checkout_date: '2026-12-07', status: 'confirmed' } }];
const recent = (stays: unknown[]) => ({ ok: true, stays });
const recentAirbnb = { stay_key: `a:${RES}`, source: 'airbnb', bucket: 2, first_name: 'Demo', checkin_date: '2026-12-05', checkout_date: '2026-12-07', has_booking: true, threads: [{ channel: 'airbnb', thread_ref: RES, open_handoffs: 0, has_booking: true, turns: [{ from: 'guest', text: 'Thank you!', at: AT }] }] };

async function run(body: Record<string, unknown>, o: { access?: 'full' | 'limited'; messages?: unknown[]; readFails?: boolean; stays?: unknown[] } = {}) {
  const paths: string[] = [], searches: URLSearchParams[] = [];
  const full = (o.access ?? 'full') === 'full';
  const reply = (d: unknown, status = 200) => new Response(JSON.stringify(d), { status, headers: { 'content-type': 'application/json' } });
  const real = globalThis.fetch;
  globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
    const r = new Request(input, init), u = new URL(r.url);
    paths.push(u.pathname);
    if (u.pathname === '/auth/v1/user') return reply({ id: 'u-1', aud: 'authenticated' });
    if (u.pathname === '/rest/v1/rpc/current_staff_active') { const { p_roles } = await r.json(); return reply(full || p_roles.includes('cleaner')); }
    if (u.pathname === '/rest/v1/rpc/current_staff_authorized') return reply(true);
    if (u.pathname === '/rest/v1/rpc/s_inbox_recent_raw_v1') return reply(recent(o.stays ?? []));
    if (u.pathname === '/rest/v1/airbnb_guest_messages') { searches.push(u.searchParams); return o.readFails ? reply({ message: 'boom' }, 500) : reply(o.messages ?? stored); }
    return reply({ message: 'unexpected' }, 500);
  }) as typeof fetch;
  const log = console.log, err = console.error;
  console.log = () => {}; console.error = () => {};
  const restoreEnv = setEnv();
  try {
    const res = await handler(new Request(`${URL_}/guest-reply-draft`, { method: 'POST', headers: { authorization: 'Bearer caller-token', 'content-type': 'application/json' }, body: JSON.stringify(body) }));
    return { status: res.status, json: await res.json(), paths, searches };
  } finally { globalThis.fetch = real; console.log = log; console.error = err; restoreEnv(); }
}
const MESSAGES = '/rest/v1/airbnb_guest_messages', RECENT = '/rest/v1/rpc/s_inbox_recent_raw_v1';

Deno.test('full access, a:<uuid>: the owner reader for that stay, even when it is not one of the five recent', async () => {
  const r = await run({ thread_key: `a:${RES}` });
  assertEquals(r.status, 200);
  assertEquals([r.json.ok, r.json.thread_key, r.json.platform, r.json.need, r.json.guest_name], [true, `a:${RES}`, 'airbnb', 'ack', 'Demo']);
  assertEquals(r.searches.map((s) => s.get('reservation_id')), [`eq.${RES}`]);
  assert(!r.paths.includes(RECENT), r.paths.join());
});

Deno.test('full access, answer_ids: the ids of the list row are accepted by the draft read', async () => {
  const { loadAirbnbOwnerRows } = await import('../_shared/cascade-core/inbox-airbnb-owner.ts');
  const q: Record<string, unknown> = { then: (ok: (v: unknown) => unknown) => Promise.resolve({ data: stored, error: null }).then(ok) };
  for (const m of ['select', 'eq', 'in', 'order', 'limit']) q[m] = () => q;
  const [row] = await loadAirbnbOwnerRows({ from: () => q });
  const r = await run({ thread_key: row.thread_key, answer_ids: ['not-a-turn'] });
  assertEquals([r.status, r.json.error], [400, 'bad_answer_ids']);
  assert(/^[0-9a-z]+-[0-9a-f]{6}$/.test(row.turns[0].id));
  // The list row's own id passes the answer_ids check against the draft's read (what the model then does is not this test's subject).
  const own = await run({ thread_key: row.thread_key, answer_ids: [row.turns[0].id] });
  assert(own.json.error !== 'bad_answer_ids' && own.status !== 400 && own.status !== 403, JSON.stringify(own.json));
});

Deno.test('full access, an unknown a: stay is 403 thread_not_allowed', async () => {
  const r = await run({ thread_key: `a:${RES}` }, { messages: [] });
  assertEquals([r.status, r.json.error], [403, 'thread_not_allowed']);
  assert(!r.paths.includes(RECENT), r.paths.join());
});

Deno.test('full access, a failed owner read is 502 draft_failed, not "not allowed"', async () => {
  const r = await run({ thread_key: `a:${RES}` }, { readFails: true });
  assertEquals([r.status, r.json.error], [502, 'draft_failed']);
});

Deno.test('limited access never reaches the owner reader: not for a stay outside the five recent, not for one inside', async () => {
  const out = await run({ thread_key: `a:${RES}` }, { access: 'limited' });
  assertEquals([out.status, out.json.error], [403, 'thread_not_allowed']);
  const inside = await run({ thread_key: `a:${RES}` }, { access: 'limited', stays: [recentAirbnb] });
  assertEquals([inside.status, inside.json.need], [200, 'ack']);
  for (const r of [out, inside]) {
    assert(!r.paths.includes(MESSAGES), r.paths.join());
    assert(r.paths.includes('/rest/v1/rpc/current_staff_authorized') && r.paths.includes(RECENT), r.paths.join());
  }
});

Deno.test('full access, any other key keeps the five-recent read', async () => {
  for (const key of ['a:res-1', `g:${RES}`]) {
    const r = await run({ thread_key: key });
    assertEquals(r.status, 403, key);
    assert(r.paths.includes(RECENT) && !r.paths.includes(MESSAGES), r.paths.join());
  }
});
