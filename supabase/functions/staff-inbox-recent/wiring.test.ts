// Runs the REAL index.ts (and supabase-js) against a fake network: who is asked what, in which order, and what the service role reads.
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

type Call = { path: string; search: URLSearchParams; auth: string; body: string };
async function run(o: { body?: string; role?: 'owner' | 'cleaner' | 'nobody'; readFails?: boolean } = {}) {
  const calls: Call[] = [];
  const role = o.role ?? 'owner';
  const reply = (d: unknown, status = 200) => new Response(JSON.stringify(d), { status, headers: { 'content-type': 'application/json' } });
  const real = globalThis.fetch;
  globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
    const r = new Request(input, init), u = new URL(r.url);
    calls.push({ path: u.pathname, search: u.searchParams, auth: r.headers.get('authorization') ?? '', body: r.method === 'POST' ? await r.text() : '' });
    if (u.pathname === '/auth/v1/user') return role === 'nobody' ? reply({ message: 'bad jwt' }, 401) : reply({ id: 'u-1', aud: 'authenticated' });
    if (u.pathname === '/rest/v1/rpc/current_staff_active') return reply(role === 'owner');
    if (u.pathname === '/rest/v1/rpc/current_staff_authorized') return reply(role === 'cleaner');
    if (u.pathname === '/rest/v1/rpc/s_inbox_recent_raw_v1') return reply({ ok: true, stays: [] });
    if (u.pathname === '/rest/v1/airbnb_guest_messages') {
      if (o.readFails) return reply({ message: 'permission denied' }, 403);
      return reply([{ id: 'm1', reservation_id: RES, sent_at: '2026-11-30T01:00:00+00:00', body_masked: 'what time is check-in?', airbnb_reservations: { guest_name: 'Demo Guest', checkin_date: '2026-12-05', checkout_date: '2026-12-07', status: 'confirmed' } }]);
    }
    return reply({ message: 'unexpected' }, 500);
  }) as typeof fetch;
  const log = console.error;
  console.error = () => {};
  const restoreEnv = setEnv();
  try {
    const res = await handler(new Request(`${URL_}/staff-inbox-recent`, { method: 'POST', headers: { authorization: 'Bearer caller-token', 'content-type': 'application/json' }, body: o.body }));
    return { status: res.status, json: await res.json(), calls, paths: calls.map((c) => c.path) };
  } finally { globalThis.fetch = real; console.error = log; restoreEnv(); }
}
const SCOPE = JSON.stringify({ scope: 'airbnb' });

Deno.test('owner, scope airbnb: the caller token is checked first, then the service role reads the messages', async () => {
  const r = await run({ body: SCOPE });
  assertEquals(r.status, 200);
  assertEquals([r.json.ok, r.json.scope, r.json.rows.length], [true, 'airbnb', 1]);
  assertEquals(Object.keys(r.json.rows[0]).sort(), ['channel', 'checkin_date', 'checkout_date', 'first_name', 'last_at', 'need', 'reason', 'stay', 'thread_key', 'turns']);
  assertEquals(r.json.rows[0].thread_key, `a:${RES}`);
  assertEquals(r.paths, ['/auth/v1/user', '/rest/v1/rpc/current_staff_active', '/rest/v1/airbnb_guest_messages']);
  assertEquals([r.calls[0].auth, r.calls[1].auth, r.calls[2].auth], ['Bearer caller-token', 'Bearer caller-token', 'Bearer service-key']);
  assertEquals(JSON.parse(r.calls[1].body), { p_roles: ['owner', 'admin'] });
  const q = r.calls[2].search;
  assertEquals([q.get('property_id'), q.get('airbnb_reservations.status'), q.get('order'), q.get('limit'), q.get('reservation_id')],
    ['eq.6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'in.(confirmed,completed)', 'sent_at.desc,id.desc', '400', null]);
  assert(q.get('select')!.includes('airbnb_reservations!inner('), q.get('select')!);
});

Deno.test('a cleaner asking for scope airbnb gets 403 and nothing is read', async () => {
  const r = await run({ body: SCOPE, role: 'cleaner' });
  assertEquals([r.status, r.json], [403, { ok: false, error: 'staff_access_denied' }]);
  assertEquals(r.paths, ['/auth/v1/user', '/rest/v1/rpc/current_staff_active']);
});

Deno.test('a dead session asking for scope airbnb gets 401 and nothing is read', async () => {
  const r = await run({ body: SCOPE, role: 'nobody' });
  assertEquals([r.status, r.json.error], [401, 'invalid_or_expired_session']);
  assertEquals(r.paths, ['/auth/v1/user']);
});

Deno.test('a failed owner read is 502 inbox_unavailable, never an empty list', async () => {
  const r = await run({ body: SCOPE, readFails: true });
  assertEquals([r.status, r.json], [502, { ok: false, error: 'inbox_unavailable' }]);
});

Deno.test('every other body is the five-recent request: same gate, same read, no scope in the answer, the messages table untouched', async () => {
  for (const body of [undefined, '', 'not json', '{}', 'null', '"airbnb"', '["airbnb"]', '[{"scope":"airbnb"}]', '{"scope":"AIRBNB"}', '{"scope":["airbnb"]}']) {
    const r = await run({ body, role: 'cleaner' });
    assertEquals([r.status, r.json], [200, { ok: true, rows: [] }], String(body));
    assertEquals(r.paths, ['/auth/v1/user', '/rest/v1/rpc/current_staff_authorized', '/rest/v1/rpc/s_inbox_recent_raw_v1'], String(body));
    assertEquals(JSON.parse(r.calls[1].body).p_action, 'read_guest_inbox_limited');
  }
});
