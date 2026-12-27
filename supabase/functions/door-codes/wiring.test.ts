// door-codes wiring: the REAL index.ts and supabase-js against a fake network. Checks the caller gate, the exact RPC names and argument keys, that
// while lock_writes is false TTLock sees only the read-only lock state reads (no code written), the config.toml entry, and that no file of the
// function can open the door. Invented values only.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { makeDeps } from './deps.ts';
import { PATHS } from './ttlock.ts';

const ENV: Record<string, string> = { SUPABASE_URL: 'https://wiring.test', SUPABASE_SERVICE_ROLE_KEY: 'service-key-fake', CASCADE_CRON_SHARED_SECRET: 'cron-secret-fake-0123456789',
  TTLOCK_CLIENT_ID: 'cid-fake', TTLOCK_CLIENT_SECRET: 'csec-fake', TTLOCK_USERNAME: 'user-fake', TTLOCK_PASSWORD: 'pw-fake' };
for (const [k, v] of Object.entries(ENV)) Deno.env.set(k, v);

let handler!: (req: Request) => Promise<Response>;
const realServe = Deno.serve;
// deno-lint-ignore no-explicit-any
(Deno as any).serve = (h: typeof handler) => { handler = h; };
await import('./index.ts');
(Deno as unknown as { serve: typeof realServe }).serve = realServe;

const hits: { host: string; path: string; body: string }[] = [];
let tickAnswer: unknown = {};
let tokenAnswer: unknown = null;       // door_lock_token_v1: null (no saved sign-in) or {token}
let lockListAnswer: unknown = null;    // set to make /v3/lock/list refuse (a saved token TTLock no longer takes)
const realFetch = globalThis.fetch;
globalThis.fetch = (async (input: Request | URL | string, init?: RequestInit) => {
  const req = new Request(input, init);
  const u = new URL(req.url);
  hits.push({ host: u.host, path: u.pathname, body: await req.text() });
  if (u.host === 'euapi.ttlock.com') {
    const tt: Record<string, unknown> = { '/oauth2/token': { access_token: 'tok-fake' }, '/v3/lock/list': { list: [{ lockId: 77, electricQuantity: 40, hasGateway: 1 }] },
      '/v3/gateway/list': { list: [{ gatewayId: 5, isOnline: 1 }] }, '/v3/lockRecord/list': { list: [] },
      '/v3/lock/listKeyboardPwd': { list: [{ keyboardPwdId: 9001, keyboardPwd: '4821', keyboardPwdName: 'Za', keyboardPwdType: 3, startDate: 1_000_000_000_000, endDate: 1_000_086_400_000 }], pages: 1, total: 1 } };
    if (u.pathname === '/v3/lock/list' && lockListAnswer) {
      const body = new URLSearchParams(hits[hits.length - 1].body);
      if (body.get('accessToken') === 'tok-cached') return new Response(JSON.stringify(lockListAnswer), { headers: { 'Content-Type': 'application/json' } });
    }
    return new Response(JSON.stringify(tt[u.pathname] ?? { errcode: -1 }), { headers: { 'Content-Type': 'application/json' } });
  }
  if (u.pathname === '/rest/v1/rpc/door_codes_tick_v1') return new Response(JSON.stringify(tickAnswer), { headers: { 'Content-Type': 'application/json' } });
  if (u.pathname === '/rest/v1/rpc/record_job_heartbeat') return new Response('null', { headers: { 'Content-Type': 'application/json' } });
  if (u.pathname === '/rest/v1/rpc/door_lock_token_v1') return new Response(JSON.stringify(tokenAnswer), { headers: { 'Content-Type': 'application/json' } });
  if (u.pathname === '/rest/v1/rpc/door_lock_token_put_v1') return new Response('true', { headers: { 'Content-Type': 'application/json' } });
  return new Response(JSON.stringify({ ok: true, nudges: [] }), { headers: { 'Content-Type': 'application/json' } });
}) as typeof fetch;

const post = (h: Record<string, string>) => handler(new Request('https://wiring.test/functions/v1/door-codes', { method: 'POST', headers: h, body: '{}' }));

Deno.test('a caller without the cron secret or the service key gets 401 and nothing is read', async () => {
  hits.length = 0;
  assertEquals((await post({})).status, 401, 'a POST with no header (the release check after the deploy)');
  assertEquals((await post({ 'x-cascade-cron-secret': 'wrong' })).status, 401);
  assertEquals((await post({ authorization: 'Bearer anon-key' })).status, 401);
  assertEquals(hits.length, 0);
});

Deno.test('lock_writes false: TTLock sees only the read-only state reads; the state goes back to the database', async () => {
  hits.length = 0;
  tickAnswer = { ok: true, enabled: true, lock_writes: false, nudges: [],
    jobs: [{ id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', op: 'add', code: '4821', name: 'Za', start_ms: 1, end_ms: 2, pwd_id: null }], tests: [] };
  const r = await post({ 'x-cascade-cron-secret': ENV.CASCADE_CRON_SHARED_SECRET });
  assertEquals(r.status, 200);
  const out = await r.json();
  assertEquals([out.ok, out.lock_writes, out.jobs, out.tests], [true, false, 0, 0]);
  assertEquals([...new Set(hits.map((h) => h.host))].sort(), ['euapi.ttlock.com', 'wiring.test'], 'no host but the project and TTLock');
  assertEquals(hits.filter((h) => h.host === 'euapi.ttlock.com').map((h) => h.path), ['/oauth2/token', '/v3/lock/list', '/v3/gateway/list', '/v3/lockRecord/list'],
    'sign-in and reads only: no code is added, changed or deleted');
  assert(!hits.some((h) => h.body.includes('4821')), 'the code never leaves the database');
  assertEquals(hits.filter((h) => h.path.startsWith('/rest/v1/rpc/')).map((h) => h.path.slice(13)),
    ['record_job_heartbeat', 'door_codes_tick_v1', 'door_lock_token_v1', 'door_lock_token_put_v1', 'door_codes_report_v4', 'record_job_heartbeat']);
  assertEquals(JSON.parse(hits.find((h) => h.path.endsWith('door_codes_tick_v1'))!.body), {});
  assertEquals(JSON.parse(hits.find((h) => h.path.endsWith('door_codes_report_v4'))!.body),
    { p_report: { status: { ok: true, battery: 40, gateway_online: true, entry_read: true, last_entry_at_ms: null, last_entry_type: null } } });
  assertEquals(JSON.parse(hits.find((h) => h.path.endsWith('door_lock_token_put_v1'))!.body).p_token, 'tok-fake', 'the new sign-in is saved for the next runs');
});

Deno.test('adopt only (lock_writes false): the passcode list is read, the code found there goes back with its id and window; nothing is written', async () => {
  hits.length = 0;
  tickAnswer = { ok: true, enabled: true, lock_writes: false, nudges: [], jobs: [], tests: [], reads: { gateway: false, entry: false },
    adopt: [{ id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', code: '4821', name: 'Za 5-8 Jan 3F2A' }] };
  const r = await post({ 'x-cascade-cron-secret': ENV.CASCADE_CRON_SHARED_SECRET });
  assertEquals(r.status, 200);
  const out = await r.json();
  assertEquals([out.ok, out.lock_writes, out.jobs, out.done, out.failed, out.adopt_checked, out.adopted], [true, false, 0, 0, 0, 1, 1]);
  assertEquals(hits.filter((h) => h.host === 'euapi.ttlock.com').map((h) => h.path), ['/oauth2/token', '/v3/lock/list', '/v3/lock/listKeyboardPwd'],
    'sign-in and reads only: no keyboardPwd add, change or delete');
  assert(!hits.some((h) => h.host === 'euapi.ttlock.com' && h.body.includes('4821')), 'the digits are never sent to TTLock');
  assertEquals(JSON.parse(hits.find((h) => h.path.endsWith('door_codes_report_v4'))!.body).p_report.lock,
    [{ id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', op: 'add', ok: true, pwd_id: 9001, adopted: true, hand: true, start_ms: 1_000_000_000_000, end_ms: 1_000_086_400_000 }]);
});

Deno.test('TTLock call budget: with nothing due, a run is the sign-in and the lock list only', async () => {
  hits.length = 0;
  tickAnswer = { ok: true, enabled: true, lock_writes: false, nudges: [], jobs: [], tests: [], reads: { gateway: false, entry: false } };
  const r = await post({ 'x-cascade-cron-secret': ENV.CASCADE_CRON_SHARED_SECRET });
  assertEquals(r.status, 200);
  assertEquals(hits.filter((h) => h.host === 'euapi.ttlock.com').map((h) => h.path), ['/oauth2/token', '/v3/lock/list']);
  assertEquals(JSON.parse(hits.find((h) => h.path.endsWith('door_codes_report_v4'))!.body), { p_report: { status: { ok: true, battery: 40 } } });
});

Deno.test('door lock codes: the passcode list read when the database asks goes to report v4 whole (digits to the database only); nothing written', async () => {
  hits.length = 0;
  tickAnswer = { ok: true, enabled: true, lock_writes: false, nudges: [], jobs: [], tests: [], adopt: [], reads: { gateway: false, entry: false, list: true } };
  const r = await post({ 'x-cascade-cron-secret': ENV.CASCADE_CRON_SHARED_SECRET });
  assertEquals(r.status, 200);
  assertEquals((await r.json()).list_read, true);
  assertEquals(hits.filter((h) => h.host === 'euapi.ttlock.com').map((h) => h.path), ['/oauth2/token', '/v3/lock/list', '/v3/lock/listKeyboardPwd'], 'reads only');
  assertEquals(JSON.parse(hits.find((h) => h.path.endsWith('door_codes_report_v4'))!.body).p_report.list,
    { ok: true, entries: [{ id: 9001, name: 'Za', type: 3, start_ms: 1_000_000_000_000, end_ms: 1_000_086_400_000, code: '4821' }] });
  assert(!hits.some((h) => h.host === 'euapi.ttlock.com' && h.body.includes('4821')), 'the digits never go to TTLock');
});

Deno.test('door lock codes: a saved sign-in is reused (no /oauth2/token); one TTLock refuses signs in again and replaces it', async () => {
  hits.length = 0;
  tokenAnswer = { token: 'tok-cached', expires_at: '2027-03-01T00:00:00Z' };
  tickAnswer = { ok: true, enabled: true, lock_writes: false, nudges: [], jobs: [], tests: [], reads: { gateway: false, entry: false } };
  let r = await post({ 'x-cascade-cron-secret': ENV.CASCADE_CRON_SHARED_SECRET });
  assertEquals(r.status, 200);
  assertEquals(hits.filter((h) => h.host === 'euapi.ttlock.com').map((h) => h.path), ['/v3/lock/list'], 'one call: the lock list with the saved sign-in');
  assert(!hits.some((h) => h.path.endsWith('door_lock_token_put_v1')));
  hits.length = 0;
  lockListAnswer = { errcode: 10004, errmsg: 'invalid token' };
  r = await post({ 'x-cascade-cron-secret': ENV.CASCADE_CRON_SHARED_SECRET });
  assertEquals(r.status, 200);
  assertEquals(hits.filter((h) => h.host === 'euapi.ttlock.com').map((h) => h.path), ['/v3/lock/list', '/oauth2/token', '/v3/lock/list']);
  assertEquals(hits.filter((h) => h.path.endsWith('door_lock_token_put_v1')).map((h) => JSON.parse(h.body).p_token), [null, 'tok-fake'], 'cleared, then the new one saved');
  tokenAnswer = null; lockListAnswer = null;
});

Deno.test('deps: the report and the alert go where and how they should', async () => {
  hits.length = 0;
  const calls: [string, unknown][] = [];
  const d = makeDeps({ from: () => ({}), rpc: (fn, args) => { calls.push([fn, args]); return Promise.resolve({ data: { ok: true, nudges: [] }, error: null }); } },
    (k) => ENV[k], (i, o) => globalThis.fetch(i, o), () => 0);
  await d.report({ nudges_sent: [{ reason: 'lock_failed', ref: 'x' }] });
  assertEquals(calls, [['door_codes_report_v4', { p_report: { nudges_sent: [{ reason: 'lock_failed', ref: 'x' }] } }]]);
  assertEquals(await d.notify('lock_failed', 1, 'lock_failed:00ff', false), true);
  assertEquals(hits[0].path, '/functions/v1/notify-staff-inbox');
  assertEquals(JSON.parse(hits[0].body), { kind: 'door_code', reason: 'lock_failed', n: 1, key: 'lock_failed:00ff', lock_writes: false });
  assertEquals(await d.notify('checkout_recent_use', 1, 'checkout_recent_use:00ff', true), true);
  assertEquals(JSON.parse(hits[1].body).lock_writes, true, 'the lock-writes state goes with the push (its words for a held check-out)');
});

Deno.test('deps: report v4, v3 or v2 missing (not applied yet): the report goes to the next one down (list, history, entries left out); any other error stops', async () => {
  const calls: [string, unknown][] = [];
  const d = makeDeps({ from: () => ({}), rpc: (fn, a) => { calls.push([fn, a]); return Promise.resolve(fn === 'door_codes_report_v4' || fn === 'door_codes_report_v3' || fn === 'door_codes_report_v2' ? { data: null, error: { code: fn.endsWith('3') ? '42883' : 'PGRST202' } } : { data: { ok: true, nudges: [{ reason: 'lock_failed', ref: 'y', stay_uid: null }] }, error: null }); } },
    (k) => ENV[k], (i, o) => globalThis.fetch(i, o), () => 0);
  const lock = [{ id: 'x', op: 'add' as const, ok: true, pwd_id: 1, adopted: true as const }];
  const list = { ok: false as const }, backfill = [{ id: 'x', at_ms: [1] }];
  assertEquals(await d.report({ lock, entries: [{ id: 'x', at_ms: 1 }], list, backfill }), { nudges: [{ reason: 'lock_failed', ref: 'y', stay_uid: null }] });
  assertEquals(calls, [['door_codes_report_v4', { p_report: { lock, entries: [{ id: 'x', at_ms: 1 }], list, backfill } }],
    ['door_codes_report_v3', { p_report: { lock, entries: [{ id: 'x', at_ms: 1 }] } }], ['door_codes_report_v2', { p_report: { lock } }], ['door_codes_report_v1', { p_report: { lock } }]]);
  const e = makeDeps({ from: () => ({}), rpc: (fn) => { calls.push([fn, null]); return Promise.resolve({ data: null, error: { code: '42501' } }); } }, (k) => ENV[k], (i, o) => globalThis.fetch(i, o), () => 0);
  calls.length = 0;
  assertEquals(await e.report({}), null);
  assertEquals(calls.map((c) => c[0]), ['door_codes_report_v4']);
});

Deno.test('no file of the function can open the door, and TTLock paths are only the eight allowed', async () => {
  const dir = new URL('.', import.meta.url);
  const needle = ['un', 'lock'].join('');
  for await (const e of Deno.readDir(dir)) {
    if (!e.isFile || !e.name.endsWith('.ts') || e.name.endsWith('.test.ts')) continue;
    const src = await Deno.readTextFile(new URL(e.name, dir));
    assert(!src.toLowerCase().includes(needle), `${e.name} mentions ${needle}`);
    for (const m of src.matchAll(/'(\/(?:v3|oauth2)\/[A-Za-z0-9/]+)'/g)) assert((PATHS as readonly string[]).includes(m[1]), `${e.name}: ${m[1]} is not allowed`);
  }
  assertEquals([...PATHS].sort(), ['/oauth2/token', '/v3/gateway/list', '/v3/keyboardPwd/add', '/v3/keyboardPwd/change', '/v3/keyboardPwd/delete', '/v3/lock/list',
    '/v3/lock/listKeyboardPwd', '/v3/lockRecord/list']);
});

Deno.test('config.toml: door-codes runs without a JWT check, like the other cron functions', async () => {
  const toml = await Deno.readTextFile(new URL('../../config.toml', import.meta.url));
  assert(/\[functions\.door-codes\]\s*\nverify_jwt = false/.test(toml));
});

addEventListener('unload', () => { globalThis.fetch = realFetch; });

Deno.test('deps: an arrival today is one confirmed stay on the Manila date; a failed read counts as an arrival', async () => {
  const seen: unknown[][] = [];
  // deno-lint-ignore no-explicit-any
  const db = (res: unknown) => ({ rpc: () => Promise.resolve({ data: null, error: null }), from: (t: string) => { seen.push(['from', t]); const q: any = {}; for (const m of ['select', 'eq']) q[m] = (...a: unknown[]) => { seen.push([m, ...a]); return q; }; q.limit = () => Promise.resolve(res); return q; } });
  const at = Date.UTC(2026, 11, 26, 16, 5); // 00:05 on 27 Dec in Manila
  const ask = (res: unknown) => makeDeps(db(res), (k) => ENV[k], (i, o) => globalThis.fetch(i, o), () => at).arrivalToday();
  assertEquals(await ask({ data: [{ uid: 'x' }], error: null }), true);
  assertEquals(seen, [['from', 'calendar_events'], ['select', 'uid'], ['eq', 'status', 'confirmed'], ['eq', 'checkin_date', '2026-12-27']]);
  assertEquals([await ask({ data: [], error: null }), await ask({ data: null, error: { code: '42501' } })], [false, true]);
});
