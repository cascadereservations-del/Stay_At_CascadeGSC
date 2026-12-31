// deno test --no-lock --allow-env rain-alert/noforecast.test.ts
// Audit B4 A2: "no forecast" is a failed run, never "no rain". The database and Google are fakes.
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';

Deno.env.set('SUPABASE_URL', 'https://x.supabase.test');
Deno.env.set('SUPABASE_SERVICE_ROLE_KEY', 'svc-key-test');
Deno.env.set('GOOGLE_WEATHER_API_KEY', 'removed-key');
let handler: (req: Request) => Promise<Response> = () => Promise.reject(new Error('not served'));
(Deno as unknown as { serve: unknown }).serve = (h: (req: Request) => Promise<Response>) => { handler = h; return { finished: Promise.resolve(), shutdown: () => Promise.resolve() }; };
await import('./index.ts');

Deno.test('a refused weather key records the run as failed', async () => {
  const RealDate = Date, realFetch = globalThis.fetch;
  const beats: string[] = [];
  const at = RealDate.parse('2026-12-31T03:00:00Z'); // 11:00 in Manila
  // deno-lint-ignore no-explicit-any
  globalThis.Date = class extends RealDate { constructor(...a: any[]) { a.length ? super(...(a as [number])) : super(at); } static override now() { return at; } } as DateConstructor;
  globalThis.fetch = ((u: Request | URL | string, i?: RequestInit) => {
    const url = String(u instanceof Request ? u.url : u);
    if (url.includes('weather.googleapis.com')) return Promise.resolve(new Response('denied', { status: 403 }));
    if (url.includes('record_job_heartbeat')) beats.push(String(i?.body));
    if (url.includes('/calendar_events')) return Promise.resolve(Response.json([{ guest_name: 'Ana' }]));
    return Promise.resolve(Response.json([]));
  }) as typeof fetch;
  try {
    const r = await handler(new Request('https://x.test/rain-alert', { method: 'POST', headers: { Authorization: 'Bearer svc-key-test' }, body: '{}' }));
    await r.body?.cancel();
    assertEquals(r.status, 502);
    assertEquals(beats.map((b) => JSON.parse(b).p_phase), ['failed']);
  } finally { globalThis.Date = RealDate; globalThis.fetch = realFetch; }
});
