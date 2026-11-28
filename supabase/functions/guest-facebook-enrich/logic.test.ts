// deno test --no-check --no-lock -A supabase/functions/guest-facebook-enrich/logic.test.ts
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { FACT_KEYS, facts, handleEnrich, type Deps, type EnrichResult, type ThreadRead } from './logic.ts';

const BID = '11111111-1111-4111-8111-111111111111';
const SECRET = 's3cret-value-0123456789';
const NOW = new Date('2026-11-29T00:00:00Z');
const req = (body: unknown, secret: string | null = SECRET, method = 'POST') =>
  new Request('http://x/guest-facebook-enrich', { method, headers: { 'Content-Type': 'application/json', ...(secret ? { 'x-cascade-cron-secret': secret } : {}) }, body: method === 'POST' ? JSON.stringify(body) : undefined });

const THREAD: ThreadRead = {
  history: [
    { role: 'guest', text: 'hi we are from Davao' }, { role: 'bot', text: 'call us 0999 000 1111, I live in Hidden Street' },
    { role: 'guest', text: 'my birthday is March 5, 1990. I live in Blk 4 Lot 2 Rizal Street' }, { role: 'guest', text: 'reach me at Ana@Example.com or 0917 123 4567' },
  ],
  booking_flow: { phone: '0917 123 4567', email: null },
};

function deps(over: Partial<Deps> = {}) {
  const calls: { enrich: Array<{ id: string; facts: Record<string, string> }>; logs: string[] } = { enrich: [], logs: [] };
  const d: Deps = {
    cronSecret: SECRET,
    target: () => Promise.resolve({ ok: true, outcome: 'found', booking_id: BID, guest_id: 'g1', psid: '5551234567' }),
    thread: () => Promise.resolve(THREAD),
    fbName: () => Promise.resolve({ name: 'Ana Reyes', status: 200 }),
    enrich: (id, f) => { calls.enrich.push({ id, facts: f }); return Promise.resolve({ result: { ok: true, outcome: 'saved', filled: ['display_name', 'phone'], skipped: [{ field: 'city', reason: 'invalid' }] } as EnrichResult, error: false }); },
    now: () => NOW,
    log: (l) => calls.logs.push(l),
    ...over,
  };
  return { d, calls };
}

Deno.test('rejects a missing or wrong cron secret and a bad method; fails closed when the secret is unset', async () => {
  const { d } = deps();
  assertEquals((await handleEnrich(req({ booking_id: BID }, null), d)).status, 401);
  assertEquals((await handleEnrich(req({ booking_id: BID }, 'wrong-secret-value-0123456'), d)).status, 401);
  assertEquals((await handleEnrich(req({ booking_id: BID }, SECRET), deps({ cronSecret: undefined }).d)).status, 401);
  assertEquals((await handleEnrich(req(null, SECRET, 'GET'), d)).status, 405);
});

Deno.test('rejects a body that is not exactly a uuid booking_id', async () => {
  const { d, calls } = deps();
  for (const b of [{}, { booking_id: 'nope' }, { booking_id: 5 }, null]) assertEquals((await handleEnrich(req(b), d)).status, 400);
  assertEquals(calls.enrich.length, 0);
});

Deno.test('sends only the allowed keys, never an address, and the typed facts from the guest lines only', async () => {
  const { d, calls } = deps();
  const r = await handleEnrich(req({ booking_id: BID }), d);
  assertEquals(r.status, 200);
  const sent = calls.enrich[0].facts;
  for (const k of Object.keys(sent)) assert((FACT_KEYS as readonly string[]).includes(k), `unexpected key ${k}`);
  assert(!('address' in sent));
  assertEquals(sent, {
    psid: '5551234567', messenger_link: 'https://www.facebook.com/messages/t/5551234567', name: 'Ana Reyes',
    phone: '09171234567', email: 'ana@example.com', birthday: '1990-03-05', city: 'Davao',
  });
  assert(!JSON.stringify(sent).includes('Rizal') && !JSON.stringify(sent).includes('Hidden') && !JSON.stringify(sent).includes('0999'));
  assertEquals(await r.json(), { ok: true, outcome: 'saved', filled: ['display_name', 'phone'], skipped: [{ field: 'city', reason: 'invalid' }], reason: null, field: null });
});

Deno.test('works without a Facebook name and without a thread', async () => {
  const { d, calls } = deps({ fbName: () => Promise.resolve({ name: null, status: 400 }), thread: () => Promise.resolve(null) });
  assertEquals((await handleEnrich(req({ booking_id: BID }), d)).status, 200);
  assertEquals(calls.enrich[0].facts, { psid: '5551234567', messenger_link: 'https://www.facebook.com/messages/t/5551234567' });
});

Deno.test('a Graph or thread read that throws never stops the save', async () => {
  const { d, calls } = deps({ fbName: () => Promise.reject(new Error('net')), thread: () => Promise.reject(new Error('db')) });
  assertEquals((await handleEnrich(req({ booking_id: BID }), d)).status, 200);
  assertEquals(calls.enrich.length, 1);
});

Deno.test('target refusals are answered with their code and nothing is saved', async () => {
  const { d, calls } = deps({ target: () => Promise.resolve({ ok: false, outcome: 'no_thread', reason: undefined }) });
  const r = await handleEnrich(req({ booking_id: BID }), d);
  assertEquals((await r.json()).outcome, 'no_thread');
  assertEquals(calls.enrich.length, 0);
  const n = deps({ target: () => Promise.reject(new Error('x')) });
  assertEquals((await handleEnrich(req({ booking_id: BID }), n.d)).status, 502);
});

Deno.test('a failed save answers 502 and logs a code only', async () => {
  const { d, calls } = deps({ enrich: () => Promise.resolve({ result: null, error: true }) });
  assertEquals((await handleEnrich(req({ booking_id: BID }), d)).status, 502);
  assert(calls.logs[0].includes('save_failed'));
});

Deno.test('logs carry ids, counts and codes only: no name, psid, phone, e-mail, city, birthday or guest text', async () => {
  const { d, calls } = deps();
  await handleEnrich(req({ booking_id: BID }), d);
  const all = calls.logs.join('\n');
  for (const s of ['Ana', 'Reyes', '5551234567', '0917', 'example.com', 'Davao', '1990', 'birthday', 'Rizal']) assert(!all.includes(s), `log leaked ${s}`);
  assert(all.includes('"filled":2') && all.includes('"name":"yes"'));
});

Deno.test('facts(): bot lines are never read, flow slots count as typed', () => {
  const f = facts('99999', null, { history: [{ role: 'bot', text: 'we are from Cebu, 0917 111 2222' }], booking_flow: { phone: '0918 000 9999', email: 'x@y.co' } }, NOW);
  assertEquals(f, { psid: '99999', messenger_link: 'https://www.facebook.com/messages/t/99999', phone: '09180009999', email: 'x@y.co' });
});
