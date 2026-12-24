// ttlock-unlock-test: fakes only.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { handle, manilaDay } from './run.ts';
const TOK = 't'.repeat(40);
const ENV: Record<string, string> = { TTLOCK_TEST_TOKEN: TOK, TTLOCK_CLIENT_ID: 'cid', TTLOCK_CLIENT_SECRET: 'csec', TTLOCK_USERNAME: 'u', TTLOCK_PASSWORD: 'pw', SUPABASE_URL: 'https://db.test', SUPABASE_SERVICE_ROLE_KEY: 'SR', TTLOCK_API_BASE: 'https://api.test' };
const env = (k: string) => ENV[k];
const req = (auth = TOK) => new Request('https://fn.test/x', { method: 'POST', headers: { authorization: `Bearer ${auth}` } });
const nosleep = () => Promise.resolve();
function cloud(o: { stays?: unknown[]; unlock?: unknown; lock?: unknown; states?: number[] } = {}) {
  const seen: string[] = []; const states = [...(o.states ?? [0, 1, 0])];
  const f = async (url: string) => {
    const p = new URL(url).pathname; seen.push(p);
    if (p === '/rest/v1/calendar_events') return new Response(JSON.stringify(o.stays ?? []));
    if (p === '/v3/lock/queryOpenState') return new Response(JSON.stringify({ state: states.shift() ?? 2 }));
    const r: Record<string, unknown> = { '/oauth2/token': { access_token: 'TOKEN' }, '/v3/lock/list': { list: [{ lockId: 77 }] }, '/v3/lock/unlock': o.unlock ?? { errcode: 0 }, '/v3/lock/lock': o.lock ?? { errcode: 0 }, '/v3/lockRecord/list': { list: [{ recordType: 37, success: 1, lockDate: 5, keyboardPwd: '1234' }] } };
    return new Response(JSON.stringify(r[p] ?? {}));
  };
  return { f, seen };
}
Deno.test('token only', async () => { assertEquals((await handle(req('x'), env, cloud().f, () => 1, nosleep)).status, 403); });
Deno.test('a stay touching today stops before anything reaches the lock', async () => {
  const c = cloud({ stays: [{ checkin_date: '2026-12-24', checkout_date: '2026-12-26', source: 'airbnb' }] });
  const r = await (await handle(req(), env, c.f, () => 1, nosleep)).json();
  assertEquals(r.unlock_called, false); assert(!c.seen.some((p) => p.startsWith('/v3/') || p === '/oauth2/token'));
});
Deno.test('one unlock, one lock, end state read; no codes in the answer', async () => {
  const c = cloud(); const r = await (await handle(req(), env, c.f, () => 1, nosleep)).json();
  assertEquals(c.seen.filter((p) => p === '/v3/lock/unlock').length, 1); assertEquals(c.seen.filter((p) => p === '/v3/lock/lock').length, 1);
  assertEquals([r.state_before, r.state_after_unlock, r.state_end], ['locked', 'unlocked', 'locked']); assertEquals(r.ok, true); assertEquals(r.check_the_door, false);
  assert(!JSON.stringify(r).includes('1234') && !JSON.stringify(r).includes('TOKEN') && !JSON.stringify(r).includes('csec'));
});
Deno.test('a refused unlock still tries one lock, passes the error word for word, no retry', async () => {
  const c = cloud({ unlock: { errcode: -4043, errmsg: 'The function is not supported for this lock' }, states: [0, 0, 0] });
  const r = await (await handle(req(), env, c.f, () => 1, nosleep)).json();
  assertEquals(r.unlock, { ok: false, http: 200, errcode: -4043, errmsg: 'The function is not supported for this lock' });
  assertEquals(c.seen.filter((p) => p === '/v3/lock/unlock').length, 1); assertEquals(r.lock_called, true); assertEquals(r.ok, false);
});
Deno.test('end state not locked raises check_the_door', async () => {
  const r = await (await handle(req(), env, cloud({ lock: { errcode: -1, errmsg: 'fail' }, states: [0, 1, 1] }).f, () => 1, nosleep)).json();
  assertEquals(r.check_the_door, true);
});
Deno.test('Manila day', () => { assertEquals(manilaDay(Date.UTC(2026, 11, 24, 17, 0)), '2026-12-25'); });

Deno.test('a failed state read after the unlock still sends the lock command', async () => {
  const seen: string[] = []; let n = 0;
  const f = async (url: string) => {
    const p = new URL(url).pathname; seen.push(p);
    if (p === '/rest/v1/calendar_events') return new Response('[]');
    if (p === '/v3/lock/queryOpenState') { n++; if (n === 2) throw new DOMException('timeout', 'TimeoutError'); return new Response(JSON.stringify({ state: 0 })); }
    const r: Record<string, unknown> = { '/oauth2/token': { access_token: 'TOKEN' }, '/v3/lock/list': { list: [{ lockId: 77 }] }, '/v3/lock/unlock': { errcode: 0 }, '/v3/lock/lock': { errcode: 0 }, '/v3/lockRecord/list': { list: [] } };
    return new Response(JSON.stringify(r[p] ?? {}));
  };
  const r = await (await handle(req(), env, f, () => 1, nosleep)).json();
  assert(String(r.state_after_unlock).startsWith('not read')); assertEquals(seen.filter((p) => p === '/v3/lock/lock').length, 1); assertEquals(r.state_end, 'locked');
});

Deno.test('allow_stay lets the run go ahead with a stay and still reports it', async () => {
  const c = cloud({ stays: [{ checkin_date: '2026-12-23', checkout_date: '2026-12-26', source: 'airbnb' }] });
  const r = await (await handle(new Request('https://fn.test/x', { method: 'POST', headers: { authorization: `Bearer ${TOK}` }, body: JSON.stringify({ allow_stay: true }) }), env, c.f, () => 1, nosleep)).json();
  assertEquals(r.unlock_called, true); assertEquals(r.stays_allowed_by_owner.length, 1); assertEquals(r.state_end, 'locked');
});
