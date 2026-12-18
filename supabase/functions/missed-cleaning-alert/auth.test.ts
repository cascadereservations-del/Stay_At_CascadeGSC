// v4 (cleaning_alert_cron_sig): the cron-secret gate on missed-cleaning-alert. Stubs Deno.serve, imports the real index.ts and drives the captured handler.
const SECRET = 'cascade-test-cron-secret';
let handler: (r: Request) => Response | Promise<Response>;
const realServe = Deno.serve;
// deno-lint-ignore no-explicit-any
(Deno as any).serve = (h: typeof handler) => { handler = h; return { finished: Promise.resolve(), shutdown: () => Promise.resolve() }; };
Deno.env.set('SUPABASE_URL', 'http://127.0.0.1:9');
Deno.env.set('SUPABASE_SERVICE_ROLE_KEY', 'service-role-test');
Deno.env.set('TELEGRAM_BOT_TOKEN', 'tg-test-token');
Deno.env.set('TELEGRAM_CHAT_ID', '-100test');
await import('./index.ts');
// deno-lint-ignore no-explicit-any
(Deno as any).serve = realServe;

// Every outbound fetch (Supabase or Telegram) is recorded and refused, so a 401 test proves nothing was called.
const calls: string[] = [];
globalThis.fetch = (i: Request | URL | string) => { calls.push(String(i instanceof Request ? i.url : i)); return Promise.reject(new Error('network blocked in test')); };

const call = (headers: Record<string, string> = {}, secret: string | null = SECRET) => {
  if (secret === null) Deno.env.delete('CASCADE_CRON_SHARED_SECRET'); else Deno.env.set('CASCADE_CRON_SHARED_SECRET', secret);
  calls.length = 0;
  return Promise.resolve(handler(new Request('https://x.test/functions/v1/missed-cleaning-alert', { method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: '{}' })));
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
