// ttlock-api-check: fakes only. Nothing reaches TTLock.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { handle } from './check.ts';

const SR = 'service-role-fake';
const ENV: Record<string, string> = { SUPABASE_SERVICE_ROLE_KEY: SR, TTLOCK_CLIENT_ID: 'cid', TTLOCK_CLIENT_SECRET: 'csec', TTLOCK_USERNAME: 'owner_user', TTLOCK_PASSWORD: 'pw-secret', TTLOCK_API_BASE: 'https://api.example.test' };
const env = (o: Record<string, string>) => (k: string) => o[k];
const req = (auth = SR, method = 'POST') => new Request('https://fn.test/ttlock-api-check', { method, headers: { authorization: `Bearer ${auth}` } });
function cloud(o: { token?: unknown; list?: unknown; records?: unknown } = {}) {
  const seen: string[] = [];
  const f = async (url: string) => {
    const p = new URL(url).pathname; seen.push(p);
    if (p === '/oauth2/token') return new Response(JSON.stringify(o.token ?? { access_token: 'TOKEN-SECRET' }));
    if (p === '/v3/lock/list') return new Response(JSON.stringify(o.list ?? { list: [{ lockId: 77, lockAlias: 'Front door', electricQuantity: 81, hasGateway: 1, lockKey: 'KEYDATA' }] }));
    if (p === '/v3/lockRecord/list') return new Response(JSON.stringify(o.records ?? { total: 2, list: [{ recordType: 4, success: 1, lockDate: 1766563200000, username: 'guest@x', keyboardPwd: '123456' }, { recordType: 37, success: 1, lockDate: 1766560000000 }] }));
    return new Response('{}');
  };
  return { f, seen };
}

Deno.test('only the service role may run it; POST only', async () => {
  assertEquals((await handle(req('wrong'), env(ENV), cloud().f, () => 1)).status, 403);
  assertEquals((await handle(req(SR, 'GET'), env(ENV), cloud().f, () => 1)).status, 405);
  assertEquals((await handle(req(''), env({ ...ENV, SUPABASE_SERVICE_ROLE_KEY: '' }), cloud().f, () => 1)).status, 403);
});

Deno.test('a one-time test token of 32+ characters is accepted; a short one is not', async () => {
  const tok = 'x'.repeat(40);
  assertEquals((await handle(req(tok), env({ ...ENV, TTLOCK_TEST_TOKEN: tok }), cloud().f, () => 1)).status, 200);
  assertEquals((await handle(req('short'), env({ ...ENV, TTLOCK_TEST_TOKEN: 'short' }), cloud().f, () => 1)).status, 403);
  assertEquals((await handle(req(''), env({ ...ENV, TTLOCK_TEST_TOKEN: '' }), cloud().f, () => 1)).status, 403);
});

Deno.test('signs in, lists locks, reads records; never unlocks; no secret, token, username or passcode in the answer', async () => {
  const c = cloud();
  const r = await (await handle(req(), env(ENV), c.f, () => 5)).json();
  assertEquals(r.ok, true); assertEquals(r.unlock_called, false);
  assertEquals(r.sign_in, { ok: true });
  assertEquals(r.locks, [{ lock_id: 77, name: 'Front door', battery: 81, gateway: true }]);
  assertEquals(r.records.total, 2);
  assertEquals(r.records.newest[0], { type: 'passcode', success: true, at: '2025-12-24T08:00:00.000Z' });
  assertEquals(c.seen, ['/oauth2/token', '/v3/lock/list', '/v3/lockRecord/list']);
  const s = JSON.stringify(r);
  for (const bad of ['TOKEN-SECRET', 'csec', 'pw-secret', 'owner_user', 'guest@x', '123456', 'KEYDATA']) assert(!s.includes(bad), bad);
});

Deno.test("TTLock's own error is passed on word for word (cleaned), and the run stops there", async () => {
  const c = cloud({ token: { errcode: 10003, errmsg: 'invalid account or invalid password' } });
  const r = await (await handle(req(), env(ENV), c.f, () => 5)).json();
  assertEquals(r.sign_in, { ok: false, http: 200, errcode: 10003, errmsg: 'invalid account or invalid password' });
  assertEquals(c.seen, ['/oauth2/token']);
  const m = await (await handle(req(), env({ ...ENV, TTLOCK_PASSWORD: '' }), cloud().f, () => 5)).json();
  assertEquals(m, { ok: false, step: 'secrets', missing: ['TTLOCK_PASSWORD'] });
});

Deno.test('more than one lock without TTLOCK_LOCK_ID: lists them, reads no records', async () => {
  const c = cloud({ list: { list: [{ lockId: 1 }, { lockId: 2 }] } });
  const r = await (await handle(req(), env(ENV), c.f, () => 5)).json();
  assertEquals(r.records, { ok: false, reason: 'more than one lock: set TTLOCK_LOCK_ID' });
  assert(!c.seen.includes('/v3/lockRecord/list'));
});
