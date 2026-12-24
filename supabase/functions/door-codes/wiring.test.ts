// door-codes wiring: the REAL index.ts and supabase-js against a fake network. Checks the caller gate, the exact RPC names and argument keys, that
// nothing reaches TTLock while lock_writes is false, the config.toml entry, and that no file of the function can open the door. Invented values only.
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
const realFetch = globalThis.fetch;
globalThis.fetch = (async (input: Request | URL | string, init?: RequestInit) => {
  const req = new Request(input, init);
  const u = new URL(req.url);
  hits.push({ host: u.host, path: u.pathname, body: await req.text() });
  if (u.pathname === '/rest/v1/rpc/door_codes_tick_v1') return new Response(JSON.stringify(tickAnswer), { headers: { 'Content-Type': 'application/json' } });
  if (u.pathname === '/rest/v1/rpc/record_job_heartbeat') return new Response('null', { headers: { 'Content-Type': 'application/json' } });
  return new Response(JSON.stringify({ ok: true, nudges: [] }), { headers: { 'Content-Type': 'application/json' } });
}) as typeof fetch;

const post = (h: Record<string, string>) => handler(new Request('https://wiring.test/functions/v1/door-codes', { method: 'POST', headers: h, body: '{}' }));

Deno.test('a caller without the cron secret or the service key gets 401 and nothing is read', async () => {
  hits.length = 0;
  assertEquals((await post({ 'x-cascade-cron-secret': 'wrong' })).status, 401);
  assertEquals((await post({ authorization: 'Bearer anon-key' })).status, 401);
  assertEquals(hits.length, 0);
});

Deno.test('lock_writes false: the pass reads the database and never calls TTLock', async () => {
  hits.length = 0;
  tickAnswer = { ok: true, enabled: true, lock_writes: false, nudges: [],
    jobs: [{ id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', op: 'add', code: '4821', name: 'Za', start_ms: 1, end_ms: 2, pwd_id: null }],
    tests: [{ id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', code: '4821', since_ms: 1, expired: true }] };
  const r = await post({ 'x-cascade-cron-secret': ENV.CASCADE_CRON_SHARED_SECRET });
  assertEquals(r.status, 200);
  const out = await r.json();
  assertEquals([out.ok, out.lock_writes, out.jobs, out.tests], [true, false, 0, 0]);
  assertEquals(hits.filter((h) => h.host !== 'wiring.test'), [], 'no host but the project');
  assert(!hits.some((h) => h.path.startsWith('/v3/') || h.path.startsWith('/oauth2/')), 'no TTLock path');
  assertEquals(hits.filter((h) => h.path.startsWith('/rest/v1/rpc/')).map((h) => h.path.slice(13)),
    ['record_job_heartbeat', 'door_codes_tick_v1', 'record_job_heartbeat']);
  assertEquals(JSON.parse(hits.find((h) => h.path.endsWith('door_codes_tick_v1'))!.body), {});
});

Deno.test('deps: the report and the alert go where and how they should', async () => {
  hits.length = 0;
  const calls: [string, unknown][] = [];
  const d = makeDeps({ rpc: (fn, args) => { calls.push([fn, args]); return Promise.resolve({ data: { ok: true, nudges: [] }, error: null }); } },
    (k) => ENV[k], (i, o) => globalThis.fetch(i, o), () => 0);
  await d.report({ nudges_sent: [{ reason: 'lock_failed', ref: 'x' }] });
  assertEquals(calls, [['door_codes_report_v1', { p_report: { nudges_sent: [{ reason: 'lock_failed', ref: 'x' }] } }]]);
  assertEquals(await d.notify('lock_failed', 1, 'lock_failed:00ff'), true);
  assertEquals(hits[0].path, '/functions/v1/notify-staff-inbox');
  assertEquals(JSON.parse(hits[0].body), { kind: 'door_code', reason: 'lock_failed', n: 1, key: 'lock_failed:00ff' });
});

Deno.test('no file of the function can open the door, and TTLock paths are only the six allowed', async () => {
  const dir = new URL('.', import.meta.url);
  const needle = ['un', 'lock'].join('');
  for await (const e of Deno.readDir(dir)) {
    if (!e.isFile || !e.name.endsWith('.ts') || e.name.endsWith('.test.ts')) continue;
    const src = await Deno.readTextFile(new URL(e.name, dir));
    assert(!src.toLowerCase().includes(needle), `${e.name} mentions ${needle}`);
    for (const m of src.matchAll(/'(\/(?:v3|oauth2)\/[A-Za-z0-9/]+)'/g)) assert((PATHS as readonly string[]).includes(m[1]), `${e.name}: ${m[1]} is not allowed`);
  }
  assertEquals([...PATHS].sort(), ['/oauth2/token', '/v3/keyboardPwd/add', '/v3/keyboardPwd/change', '/v3/keyboardPwd/delete', '/v3/lock/list', '/v3/lockRecord/list']);
});

Deno.test('config.toml: door-codes runs without a JWT check, like the other cron functions', async () => {
  const toml = await Deno.readTextFile(new URL('../../config.toml', import.meta.url));
  assert(/\[functions\.door-codes\]\s*\nverify_jwt = false/.test(toml));
});

addEventListener('unload', () => { globalThis.fetch = realFetch; });
