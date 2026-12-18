// v4 (cleaning_alert_cron_sig): the cron-secret gate on missed-cleaning-alert. Stubs Deno.serve, imports the real index.ts and drives the captured handler.
const SECRET = 'cascade-test-cron-secret';
let handler: (r: Request) => Response | Promise<Response>;
const realServe = Deno.serve;
// deno-lint-ignore no-explicit-any
(Deno as any).serve = (h: typeof handler) => { handler = h; return { finished: Promise.resolve(), shutdown: () => Promise.resolve() }; };
await import('./index.ts');
// deno-lint-ignore no-explicit-any
(Deno as any).serve = realServe;

// The env and the network stub exist only while one call runs, then the old values come back: deno test runs every
// file in one process, and a leaked SUPABASE_URL or fetch would change what later files (ocr-receipt usage rows) see.
const ENV: Record<string, string> = {
  SUPABASE_URL: 'http://127.0.0.1:9', SUPABASE_SERVICE_ROLE_KEY: 'service-role-test',
  TELEGRAM_BOT_TOKEN: 'tg-test-token', TELEGRAM_CHAT_ID: '-100test',
};
// Every outbound fetch (Supabase or Telegram) is recorded and refused, so a 401 test proves nothing was called.
const calls: string[] = [];
const blocked = ((i: Request | URL | string) => { calls.push(String(i instanceof Request ? i.url : i)); return Promise.reject(new Error('network blocked in test')); }) as typeof fetch;

const URL0 = 'https://x.test/functions/v1/missed-cleaning-alert';
const call = async (headers: Record<string, string> = {}, secret: string | null = SECRET, body: string | null = '{}', url = URL0) => {
  const vals: Record<string, string | null> = { ...ENV, CASCADE_CRON_SHARED_SECRET: secret };
  const saved = Object.fromEntries(Object.keys(vals).map((k) => [k, Deno.env.get(k)]));
  const realFetch = globalThis.fetch;
  for (const [k, v] of Object.entries(vals)) { if (v === null) Deno.env.delete(k); else Deno.env.set(k, v); }
  globalThis.fetch = blocked;
  calls.length = 0;
  try {
    return await handler(new Request(url, { method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body }));
  } finally {
    globalThis.fetch = realFetch;
    for (const [k, v] of Object.entries(saved)) { if (v === undefined) Deno.env.delete(k); else Deno.env.set(k, v); }
  }
};
function equal(a: unknown, b: unknown, m: string) { if (a !== b) throw new Error(`${m}: expected ${b}, got ${a}`); }

Deno.test('missed-cleaning-alert: a plain POST with no header is 401 and calls nothing', async () => {
  const r = await call();
  equal(r.status, 401, 'status'); equal((await r.json()).error, 'unauthorized', 'body'); equal(calls.length, 0, 'no outbound call');
});
Deno.test('missed-cleaning-alert: the public publishable bearer is not a credential', async () => {
  const r = await call({ Authorization: 'Bearer sb_publishable_public' });
  equal(r.status, 401, 'bearer only'); equal(calls.length, 0, 'no outbound call');
});
Deno.test('missed-cleaning-alert: a wrong secret is 401 and calls nothing', async () => {
  for (const h of ['nope', SECRET.toUpperCase(), SECRET.slice(0, -1), '']) {
    const r = await call({ 'x-cascade-cron-secret': h });
    equal(r.status, 401, `wrong secret "${h}"`); equal(calls.length, 0, 'no outbound call');
  }
});
Deno.test('missed-cleaning-alert: fails closed when CASCADE_CRON_SHARED_SECRET is unset, even with a header', async () => {
  equal((await call({ 'x-cascade-cron-secret': '' }, null)).status, 401, 'unset + empty header');
  equal((await call({ 'x-cascade-cron-secret': SECRET }, null)).status, 401, 'unset + header');
  equal(calls.length, 0, 'no outbound call');
});
Deno.test('missed-cleaning-alert: the right secret passes the gate (the run then fails on the blocked network, not 401)', async () => {
  const r = await call({ 'x-cascade-cron-secret': SECRET });
  equal(r.status === 401, false, 'not denied');
  equal(r.status, 500, 'the run went on and failed on the unreachable database');
  equal(calls.length > 0, true, 'the run reached the database');
  equal(calls.some((u) => u.includes('api.telegram.org')), false, 'no Telegram call');
});

// v5: the no-op probe the release sends through pg_net with the Vault secret ({"probe":true}, as jsonb::text writes it).
const PROBE = '{"probe": true}';
Deno.test('missed-cleaning-alert probe: signed {"probe":true} is 200 {"ok":true,"probe":true} and calls nothing', async () => {
  for (const b of [PROBE, '{"probe":true}']) {
    const r = await call({ 'x-cascade-cron-secret': SECRET }, SECRET, b);
    equal(r.status, 200, `status for ${b}`);
    equal(await r.text(), '{"ok":true,"probe":true}', 'probe body');
    equal(calls.length, 0, 'no fetch: no database, heartbeat, RPC or Telegram call');
  }
});
Deno.test('missed-cleaning-alert probe: unsigned, wrong secret or unset secret is still 401 and calls nothing', async () => {
  equal((await call({}, SECRET, PROBE)).status, 401, 'unsigned probe'); equal(calls.length, 0, 'no outbound call');
  equal((await call({ Authorization: 'Bearer sb_publishable_public' }, SECRET, PROBE)).status, 401, 'bearer-only probe'); equal(calls.length, 0, 'no outbound call');
  for (const h of ['nope', SECRET.slice(0, -1), '']) {
    equal((await call({ 'x-cascade-cron-secret': h }, SECRET, PROBE)).status, 401, `wrong secret "${h}"`); equal(calls.length, 0, 'no outbound call');
  }
  equal((await call({ 'x-cascade-cron-secret': SECRET }, null, PROBE)).status, 401, 'secret unset'); equal(calls.length, 0, 'no outbound call');
});
Deno.test('missed-cleaning-alert probe: any near-miss is a 400 and runs nothing (never the real job)', async () => {
  const bad: Array<[string, string]> = [
    ['{"probe":"true"}', URL0], ['{"probe":1}', URL0], ['{"probe":false}', URL0], ['{"probe":true,"x":1}', URL0],
    ['{"probe":null}', URL0], ['{}', URL0 + '?probe=1'], [PROBE, URL0 + '?probe=1'],
  ];
  for (const [b, u] of bad) {
    const r = await call({ 'x-cascade-cron-secret': SECRET }, SECRET, b, u);
    equal(r.status, 400, `near-miss ${b} ${u}`); equal((await r.json()).error, 'bad_probe', 'error'); equal(calls.length, 0, 'no outbound call');
  }
});
Deno.test('missed-cleaning-alert probe: a signed call without probe still runs the normal path', async () => {
  for (const b of [null, 'not json', '{"probe_x":true}']) {
    const r = await call({ 'x-cascade-cron-secret': SECRET }, SECRET, b);
    equal(r.status, 500, `normal path for ${JSON.stringify(b)} (fails on the blocked network)`);
    equal(calls.length > 0, true, 'the run reached the database');
    equal(calls.some((u) => u.includes('api.telegram.org')), false, 'no Telegram call');
  }
});
