// deno test --allow-env --allow-read airbnb-email-sync/index.test.ts
// The real handler. Every outbound call (database and Telegram) goes through fetch, so a fake fetch sees all of them and nothing leaves the process.
// Invented secrets and names only (public repo).
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { createHmac } from 'node:crypto';

const SECRET = 'test-only-index-secret-not-real';
const ENV: Record<string, string> = {
  AIRBNB_SYNC_SECRET: SECRET, SUPABASE_URL: 'http://db.invalid', SUPABASE_SERVICE_ROLE_KEY: 'test-only-key',
  TELEGRAM_BOT_TOKEN: 'test-only-token', TELEGRAM_CHAT_ID: '-1', TELEGRAM_FINANCE_CHAT_ID: '-2',
};

// Deno.env is shared by every test file in the run: set for the length of one call, then put back.
async function withEnv<T>(over: Record<string, string | undefined>, run: () => Promise<T>): Promise<T> {
  const before = Object.keys(ENV).map((k) => [k, Deno.env.get(k)] as const);
  const put = (k: string, v: string | undefined) => v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v);
  for (const [k, v] of Object.entries({ ...ENV, ...over })) put(k, v);
  try { return await run(); } finally { for (const [k, v] of before) put(k, v); }
}

let handler: ((req: Request) => Promise<Response>) | null = null;
async function load() {
  if (handler) return handler;
  const serve = Deno.serve;
  (Deno as unknown as { serve: unknown }).serve = (h: (req: Request) => Promise<Response>) => { handler = h; };
  try { await import('./index.ts'); } finally { (Deno as unknown as { serve: unknown }).serve = serve; }
  return handler!;
}

type Call = { method: string; url: string; body?: string };
type Fake = (c: Call) => Response | undefined;
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

const call = (init: RequestInit, fake: Fake = () => undefined, env: Record<string, string | undefined> = {}) => withEnv(env, async () => {
  const h = await load();
  const real = globalThis.fetch;
  const calls: Call[] = [];
  globalThis.fetch = ((input: Request | URL | string, opts?: RequestInit) => {
    const c = { method: String(opts?.method ?? (input instanceof Request ? input.method : 'GET')), url: String(input instanceof Request ? input.url : input), body: typeof opts?.body === 'string' ? opts.body : undefined };
    calls.push(c);
    return Promise.resolve(fake(c) ?? reply([]));
  }) as typeof fetch;
  try {
    const res = await h(new Request('http://localhost/airbnb-email-sync', { method: 'POST', ...init }));
    return { status: res.status, body: await res.json(), calls, cors: res.headers.get('access-control-allow-origin') };
  } finally { globalThis.fetch = real; }
});

const nowS = () => Math.floor(Date.now() / 1000);
const sign = (body: string, ts = nowS(), secret = SECRET) => ({
  'x-airbnb-sync-timestamp': String(ts), 'x-airbnb-sync-signature': createHmac('sha256', secret).update(`${ts}.${body}`, 'utf8').digest('hex'),
});
const signed = (events: unknown[], fake?: Fake) => { const body = JSON.stringify({ events }); return call({ body, headers: sign(body) }, fake); };
const base = { gmail_message_id: 'idx-1', email_date: '2026-11-29T00:00:00.000Z', subject: 'Invented' };
const BOOKING = { ...base, email_type: 'booking', guest_name: 'Juana Peña Example', confirmation_code: 'HMTEST0001', checkin_date: '2026-12-01', checkout_date: '2026-12-03', host_payout: 1000 };
const PAYOUT = { ...base, email_type: 'payout', payout_amount: 1000, detail_lines: [] };
const EVENTS = [BOOKING, PAYOUT,
  { ...base, email_type: 'cancellation', cancelled_code: 'HMTEST0001' },
  { ...base, email_type: 'message', guest_first_name: 'Juana', text: 'my number is 0917 123 4567' },
];

for (const ev of EVENTS) {
  const body = JSON.stringify({ events: [ev] });
  Deno.test(`unsigned ${ev.email_type} event: 401, no detail, no database or Telegram call`, async () => {
    for (const headers of [{}, { 'x-airbnb-sync-secret': SECRET }, sign(body, nowS(), 'wrong-invented-secret'), sign(body, nowS() - 3600)] as Record<string, string>[]) {
      const r = await call({ body, headers });
      assertEquals([r.status, r.body, r.calls], [401, { error: 'Unauthorized' }, []]);
    }
  });
}

Deno.test('signed booking event reaches the database (proves the fake sees calls)', async () => {
  const r = await signed([BOOKING]);
  assertEquals([r.status, r.body.signed], [200, true]);
  assert(r.calls.some((c) => c.method === 'POST' && c.url.startsWith('http://db.invalid/rest/v1/airbnb_email_events')));
});

Deno.test('signed empty list: 200 inserted 0 with no call; unsigned empty list: 401 (the signature is checked before the early return)', async () => {
  const ok = await signed([]);
  // `signed: true` is the proof the Apps Script waits for before it moves to 5-minute runs; the old function's 200 does not carry it.
  assertEquals([ok.status, ok.body, ok.calls], [200, { signed: true, inserted: 0, skipped: 0, errors: [] }, []]);
  assertEquals((await call({ body: JSON.stringify({ events: [] }) })).status, 401);
});

Deno.test('unset secret on the server refuses a correctly signed request', async () => {
  const body = JSON.stringify({ events: [BOOKING] });
  const r = await call({ body, headers: sign(body) }, undefined, { AIRBNB_SYNC_SECRET: undefined });
  assertEquals([r.status, r.calls], [401, []]);
});

Deno.test('unsigned junk is 401 (never parsed); signed junk is 400; oversize is 413; GET is 405; no CORS grant', async () => {
  assertEquals((await call({ body: 'not json' })).status, 401);
  assertEquals((await call({ body: 'not json', headers: sign('not json') })).status, 400);
  const big = await call({ body: 'x'.repeat(512 * 1024 + 1) });
  assertEquals([big.status, big.calls], [413, []]);
  const get = await call({ method: 'GET' });
  assertEquals([get.status, get.cors, get.calls], [405, null, []]);
});

// ---- a failed money-or-booking write must not burn the e-mail -------------------------------------------------------------------------------
const released = (calls: Call[]) => calls.filter((c) => c.method === 'DELETE' && c.url.includes('/airbnb_email_events?gmail_message_id=eq.idx-1')).length;
const telegrams = (calls: Call[]) => calls.filter((c) => c.url.includes('api.telegram.org')).length;
const failing = (method: string, table: string, code = 'XX000'): Fake => (c) =>
  c.method === method && c.url.includes(`/rest/v1/${table}`) ? reply({ code, message: 'invented failure' }, 500) : undefined;

for (const [what, ev, table, label] of [
  ['reservation upsert', BOOKING, 'airbnb_reservations', 'reservation upsert'],
  ['booking income insert', BOOKING, 'transactions', 'transaction insert'],
  ['payout income insert', PAYOUT, 'transactions', 'payout transaction'],
] as const) {
  Deno.test(`a failed ${what} releases the e-mail's log row so the next run retries it; nothing was sent`, async () => {
    const r = await signed([ev], failing('POST', table));
    assertEquals(r.status, 200);
    assert(r.body.errors[0].includes(label), r.body.errors[0]);
    assertEquals([r.body.inserted, released(r.calls), telegrams(r.calls)], [0, 1, 0]);
  });
}

Deno.test('a successful booking keeps its log row and sends both cards; an already-logged e-mail is skipped and sends nothing', async () => {
  const ok = await signed([BOOKING]);
  assertEquals([ok.body.inserted, released(ok.calls), telegrams(ok.calls)], [1, 0, 2]);
  const dup = await signed([BOOKING], (c) => c.method === 'POST' && c.url.includes('/airbnb_email_events') ? reply({ code: '23505', message: 'duplicate' }, 409) : undefined);
  assertEquals([dup.body.skipped, released(dup.calls), telegrams(dup.calls), dup.calls.length], [1, 0, 0, 1]);
});

Deno.test('a failed log insert writes and releases nothing', async () => {
  const r = await signed([BOOKING], failing('POST', 'airbnb_email_events'));
  assertEquals([r.calls.length, released(r.calls), telegrams(r.calls)], [1, 0, 0]);
  assert(r.body.errors[0].includes('log insert'));
});

Deno.test('a booking retried after its cancellation was logged does not bring the stay back', async () => {
  const r = await signed([BOOKING], (c) => c.method === 'GET' && c.url.includes('/airbnb_email_events') && c.url.includes('cancelled_code')
    ? reply([{ gmail_message_id: 'idx-cancel' }]) : undefined);
  assertEquals(r.status, 200);
  assertEquals(r.calls.filter((c) => c.method !== 'GET' && /\/(airbnb_reservations|transactions|guests)\b/.test(c.url)), []);
  assertEquals(telegrams(r.calls), 0);
});

Deno.test('if the cancellation check itself fails, the booking is retried later instead of written blind', async () => {
  const r = await signed([BOOKING], failing('GET', 'airbnb_email_events'));
  assert(r.body.errors[0].includes('cancellation check'));
  assertEquals([released(r.calls), telegrams(r.calls)], [1, 0]);
  assertEquals(r.calls.filter((c) => c.method === 'POST' && c.url.includes('/airbnb_reservations')), []);
});

Deno.test('a payout e-mail for two stays writes each stay its own amount; an unreadable one leaves payout_amount alone', async () => {
  const line = (confirmation_code: string, amount: number | null) => ({ guest_name: 'Invented', line_type: 'Home', confirmation_code, amount: amount as number });
  const saved = async (lines: unknown[]) => (await signed([{ ...PAYOUT, payout_amount: 12125.92, detail_lines: lines }])).calls
    .filter((c) => c.method === 'PATCH' && c.url.includes('/airbnb_reservations') && c.body?.includes('payout_date'))
    .map((c) => [new URL(c.url).searchParams.get('confirmation_code'), JSON.parse(c.body!).payout_amount]);
  assertEquals(await saved([line('HMTEST0001', 1594.12), line('HMTEST0002', 10531.80)]), [['eq.HMTEST0001', 1594.12], ['eq.HMTEST0002', 10531.8]]);
  assertEquals(await saved([line('HMTEST0001', 1594.12)]), [['eq.HMTEST0001', 12125.92]]);
  const bad = [line('HMTEST0001', 5), { ...line('HMTEST0002', 5), amount: 'x' }];
  assertEquals(await saved(bad), [['eq.HMTEST0001', 5], ['eq.HMTEST0002', undefined]]);
});

// stay_times_fees_20270117: the mail's times go onto the calendar row by the stay's dates; a failure there never fails the booking.
Deno.test('a booking with times writes them as HH:MM through airbnb_stay_times_set_v1', async () => {
  const r = await signed([{ ...BOOKING, gmail_message_id: 'idx-times', checkin_time: '2:00 PM', checkout_time: '11:00 AM' }]);
  const rpc = r.calls.filter((c) => c.url.includes('/rpc/airbnb_stay_times_set_v1'));
  assertEquals(rpc.length, 1);
  const args = JSON.parse(rpc[0].body ?? '{}');
  assertEquals([args.p_checkin, args.p_checkout, args.p_checkin_time, args.p_checkout_time], ['2026-12-01', '2026-12-03', '14:00', '11:00']);
  assertEquals(r.body.inserted, 1);
});

Deno.test('no times in the mail: no stay-times call; a failed stay-times call still keeps the booking', async () => {
  const none = await signed([BOOKING]);
  assertEquals(none.calls.filter((c) => c.url.includes('/rpc/airbnb_stay_times_set_v1')).length, 0);
  const bad = await signed([{ ...BOOKING, gmail_message_id: 'idx-times-bad', checkin_time: '3:00 PM' }],
    (c) => c.url.includes('/rpc/airbnb_stay_times_set_v1') ? reply({ code: 'XX000', message: 'invented failure' }, 500) : undefined);
  assertEquals([bad.status, bad.body.inserted, released(bad.calls), telegrams(bad.calls)], [200, 1, 0, 2]);
});

// v16: a published review counts up the rating on the booking site and leaves nothing else behind.
Deno.test('a review e-mail writes only the rating: no e-mail log row, no Telegram; a second copy changes nothing; a failed write is reported', async () => {
  const REVIEW = { ...base, email_type: 'review', email_date: '2026-12-24T01:00:00.000Z', subject: 'left a 5-star review' };
  const r = await signed([REVIEW]), puts = r.calls.filter((c) => c.method === 'POST');
  assertEquals([r.body.inserted, puts.length, telegrams(r.calls)], [1, 1, 0]);
  assert(puts[0].url.includes('/rest/v1/app_settings'));
  const saved = JSON.parse(puts[0].body ?? '{}'); assertEquals([saved.key, saved.value.score, saved.value.count], ['airbnb_rating', 4.97, 71]);
  const again = await signed([REVIEW], (c) => c.method === 'GET' ? reply([{ value: saved.value }]) : undefined);
  assertEquals([again.body.inserted, again.body.skipped, again.calls.filter((c) => c.method === 'POST').length], [0, 1, 0]);
  assertEquals((await signed([REVIEW], failing('POST', 'app_settings'))).body.errors.length, 1);
});
