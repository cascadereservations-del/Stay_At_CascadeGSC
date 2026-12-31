// deno test --no-lock --allow-env rain-alert/noforecast.test.ts
// Audit B4 A2: "no forecast" is a failed run, never "no rain". The database and Google are fakes.
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';

Deno.env.set('SUPABASE_URL', 'https://x.supabase.test');
Deno.env.set('SUPABASE_SERVICE_ROLE_KEY', 'svc-key-test');
Deno.env.set('GOOGLE_WEATHER_API_KEY', 'removed-key');
let handler: (req: Request) => Promise<Response> = () => Promise.reject(new Error('not served'));
(Deno as unknown as { serve: unknown }).serve = (h: (req: Request) => Promise<Response>) => { handler = h; return { finished: Promise.resolve(), shutdown: () => Promise.resolve() }; };
await import('./index.ts');

/** One run at a fixed time: the status and the heartbeat phases it recorded. */
async function run(iso: string, weather: () => Promise<Response>, failures = 0) {
  const RealDate = Date, realFetch = globalThis.fetch;
  const phases: string[] = [];
  const at = RealDate.parse(iso);
  // deno-lint-ignore no-explicit-any
  globalThis.Date = class extends RealDate { constructor(...a: any[]) { a.length ? super(...(a as [number])) : super(at); } static override now() { return at; } } as DateConstructor;
  globalThis.fetch = ((u: Request | URL | string, i?: RequestInit) => {
    const url = String(u instanceof Request ? u.url : u);
    if (url.includes('weather.googleapis.com')) return weather();
    if (url.includes('record_job_heartbeat')) phases.push(JSON.parse(String(i?.body)).p_phase);
    if (url.includes('/job_heartbeats')) return Promise.resolve(Response.json([{ consecutive_failures: failures }]));
    if (url.includes('/calendar_events')) return Promise.resolve(Response.json([{ guest_name: 'Ana' }]));
    return Promise.resolve(Response.json([]));
  }) as typeof fetch;
  try {
    const r = await handler(new Request('https://x.test/rain-alert', { method: 'POST', headers: { Authorization: 'Bearer svc-key-test' }, body: '{}' }));
    await r.body?.cancel();
    return { status: r.status, phases };
  } finally { globalThis.Date = RealDate; globalThis.fetch = realFetch; }
}

Deno.test('a refused weather key records the run as failed', async () => {
  const r = await run('2026-12-31T03:00:00Z', () => Promise.resolve(new Response('denied', { status: 403 }))); // 11:00 Manila
  assertEquals([r.status, r.phases], [502, ['failed']]);
});

Deno.test('one timed-out weather call is retried and the run succeeds', async () => {
  let calls = 0;
  const r = await run('2026-12-31T03:00:00Z', () => ++calls === 1 ? Promise.reject(new DOMException('slow', 'TimeoutError')) : Promise.resolve(Response.json({ forecastHours: [{ displayDateTime: { year: 2026, month: 12, day: 31, hours: 14 }, precipitation: { probability: { percent: 0 } } }] })));
  assertEquals([r.status, r.phases], [200, ['succeeded']]);
});

Deno.test('a night run does not record success after a failed day run', async () => {
  const off = () => Promise.reject(new Error('not called at night'));
  assertEquals((await run('2026-12-31T14:00:00Z', off, 3)).phases, []); // 22:00 Manila
  assertEquals((await run('2026-12-31T14:00:00Z', off, 0)).phases, ['succeeded']);
});
