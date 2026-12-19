// Runs the REAL index.ts (and supabase-js) against a fake network: the session check comes before any service-role call, the PIN check uses its
// own client and ends only its own session, and the link is never sent anywhere. Invented values only.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { makeDeps, type Wiring } from './deps.ts';

const URL_ = 'https://wiring.test', U = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', RID = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const FAKE_LINK = 'https://e.example.test/ekey/web/FAKEFAKEFAKE1234';
const ENV: Record<string, string> = { SUPABASE_URL: URL_, SUPABASE_ANON_KEY: 'anon-key', SUPABASE_SERVICE_ROLE_KEY: 'service-key',
  TTLOCK_UNLOCK_KEY_B: FAKE_LINK, TELEGRAM_BOT_TOKEN: 'tg-fake', TELEGRAM_FINANCE_CHAT_ID: '1' };
function setEnv(): () => void {
  const before = Object.keys(ENV).map((k) => [k, Deno.env.get(k)] as const);
  for (const [k, v] of Object.entries(ENV)) Deno.env.set(k, v);
  for (const k of ['VAPID_PUBLIC_KEY', 'VAPID_PRIVATE_KEY', 'VAPID_SUBJECT']) Deno.env.delete(k);
  return () => { for (const [k, v] of before) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v); };
}

let handler!: (req: Request) => Promise<Response>;
const realServe = Deno.serve;
// deno-lint-ignore no-explicit-any
(Deno as any).serve = (h: typeof handler) => { handler = h; };
await import('./index.ts');
// deno-lint-ignore no-explicit-any
(Deno as any).serve = realServe;

type Call = { path: string; search: string; auth: string; body: string; host: string };
async function run(o: { session?: boolean; pinOk?: boolean } = {}) {
  const calls: Call[] = [];
  const reply = (d: unknown, status = 200) => new Response(JSON.stringify(d), { status, headers: { 'content-type': 'application/json' } });
  const real = globalThis.fetch;
  globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
    const r = new Request(input, init), u = new URL(r.url);
    calls.push({ path: u.pathname, search: u.search, auth: r.headers.get('authorization') ?? '', body: r.method === 'POST' ? await r.text() : '', host: u.host });
    if (u.host === 'api.telegram.org') return reply({ ok: true });
    if (u.pathname === '/auth/v1/user') return o.session === false ? reply({ message: 'session not found' }, 403) : reply({ id: U, aud: 'authenticated' });
    if (u.pathname === '/rest/v1/rpc/current_staff_authorized') return reply(true);
    if (u.pathname === `/auth/v1/admin/users/${U}`) return reply({ id: U, email: 'staff1@staff.cascade.invalid' });
    if (u.pathname === '/auth/v1/token') return o.pinOk === false ? reply({ error: 'invalid_grant', error_description: 'Invalid login credentials' }, 400)
      : reply({ access_token: 'check-session', refresh_token: 'r', token_type: 'bearer', expires_in: 3600, expires_at: 9999999999, user: { id: U, aud: 'authenticated' } });
    if (u.pathname === '/auth/v1/logout') return new Response(null, { status: 204 });
    if (u.pathname === '/rest/v1/rpc/entry_unlock_gate_v1') return reply({ ok: true, key_name: 'key_b', adapter: 'link', owner_user_id: U, name: 'Staff One' });
    if (u.pathname === '/rest/v1/rpc/entry_unlock_finish_v1') return reply({ ok: true, wrong_15m: o.pinOk === false ? 1 : 0 });
    return reply({ message: 'unexpected' }, 500);
  }) as typeof fetch;
  const restore = setEnv();
  try {
    const res = await handler(new Request('https://fn.test/entry-unlock', { method: 'POST', headers: { authorization: 'Bearer phone-token', 'content-type': 'application/json' },
      body: JSON.stringify({ action: 'unlock', entry_key: 'front_door', request_id: RID, pin: '1234' }) }));
    return { status: res.status, json: await res.json(), calls };
  } finally { globalThis.fetch = real; restore(); }
}

Deno.test('wiring: session and role first (caller token), then the gate (service role), PIN on its own client, the link page only to this phone', async () => {
  const { json, calls } = await run();
  assertEquals(json, { ok: true, opened: false, code: 'link_page', open_url: FAKE_LINK, in_app: false });
  const order = calls.map((c) => c.host === 'api.telegram.org' ? 'telegram' : c.path);
  assertEquals(order.slice(0, 2), ['/auth/v1/user', '/rest/v1/rpc/current_staff_authorized']);
  assert(calls[0].auth.endsWith('phone-token') && calls[1].auth.endsWith('phone-token'));
  const gate = calls.find((c) => c.path === '/rest/v1/rpc/entry_unlock_gate_v1')!;
  assert(gate.auth.endsWith('service-key'));
  assertEquals(JSON.parse(gate.body), { p_user_id: U, p_entry_key: 'front_door', p_request_id: RID });
  const token = calls.find((c) => c.path === '/auth/v1/token')!;
  assertEquals(JSON.parse(token.body).password, '88881234');
  const logout = calls.find((c) => c.path === '/auth/v1/logout')!;
  assertEquals(logout.search, '?scope=local');
  assert(logout.auth.endsWith('check-session'), 'only the check session is ended, never the phone');
  assert(order.includes('telegram'));
  for (const c of calls) assert(!c.body.includes('FAKEFAKEFAKE') && !c.search.includes('FAKEFAKEFAKE') && !c.path.includes('FAKEFAKEFAKE'), 'the link went somewhere');
  assertEquals(calls.filter((c) => c.host === 'e.example.test').map((c) => c.path + c.search), ['/'], 'only the host root page is asked (frame check), never the key link');
});

Deno.test('wiring: signed out means nothing else is called', async () => {
  const { status, calls } = await run({ session: false });
  assertEquals(status, 401);
  assertEquals(calls.map((c) => c.path), ['/auth/v1/user']);
});

Deno.test('wiring: a wrong PIN is logged and nothing is unlocked or alerted', async () => {
  const { json, calls } = await run({ pinOk: false });
  assertEquals(json, { ok: false, error: 'wrong_pin', tries_left: 2 });
  assertEquals(JSON.parse(calls.find((c) => c.path === '/rest/v1/rpc/entry_unlock_finish_v1')!.body).p_result, 'wrong_pin');
  assert(!calls.some((c) => c.host === 'api.telegram.org' || c.path === '/auth/v1/logout'));
});

// The alert: app push first, then Telegram Finance; the reply does not wait on it where Edge gives us waitUntil.
function alertWiring(order: string[], pushGate?: Promise<void>): Wiring {
  const env: Record<string, string> = { TELEGRAM_BOT_TOKEN: 'tg-fake', TELEGRAM_FINANCE_CHAT_ID: '1' };
  const q = { eq: () => Promise.resolve({ data: [{ id: 's1', endpoint: 'e', p256dh: 'p', auth: 'a' }], error: null }) };
  // deno-lint-ignore no-explicit-any
  const db: any = { from: () => ({ select: () => q, delete: () => q }) };
  return {
    db, anonClient: () => { throw new Error('unused'); }, requireStaff: () => Promise.reject(new Error('unused')), env: (k) => env[k], envNames: () => [],
    fetch: (i) => { order.push(String(i).includes('api.telegram.org') ? 'telegram' : 'other'); return Promise.resolve(new Response('{"ok":true}')); },
    push: async () => { if (pushGate) await pushGate; order.push('push'); return { ok: true } as never; },
  };
}
const withEdgeRuntime = async (er: unknown, f: () => Promise<void>) => {
  // deno-lint-ignore no-explicit-any
  const g = globalThis as any, before = g.EdgeRuntime;
  g.EdgeRuntime = er;
  try { await f(); } finally { if (before === undefined) delete g.EdgeRuntime; else g.EdgeRuntime = before; }
};

Deno.test('wiring: the alert sends the app push BEFORE the Telegram message', async () => {
  const order: string[] = [];
  await makeDeps(alertWiring(order)).alert(U, { title: 't', body: 'b' });
  assertEquals(order, ['push', 'telegram']);
});

Deno.test('wiring: with waitUntil the reply returns before a slow alert finishes, and the alert still completes in order', async () => {
  const order: string[] = [];
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  const held: Promise<unknown>[] = [];
  await withEdgeRuntime({ waitUntil: (p: Promise<unknown>) => { held.push(p); } }, async () => {
    await makeDeps(alertWiring(order, gate)).alert(U, { title: 't', body: 'b' }); // resolves while the push is still blocked
    assertEquals(held.length, 1);
    assertEquals(order, []);
    release();
    await Promise.all(held);
    assertEquals(order, ['push', 'telegram']);
  });
});

Deno.test('wiring: an alert that throws is logged, never an unhandled rejection', async () => {
  const w = alertWiring([]);
  w.fetch = () => Promise.reject(new Error('net down'));
  const held: Promise<unknown>[] = [];
  await withEdgeRuntime({ waitUntil: (p: Promise<unknown>) => { held.push(p); } }, async () => {
    await makeDeps(w).alert(U, { title: 't', body: 'b' });
    await Promise.all(held); // would reject if the alert error escaped
  });
});
