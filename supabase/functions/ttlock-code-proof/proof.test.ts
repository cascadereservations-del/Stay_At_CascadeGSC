// ttlock-code-proof: fakes only. Nothing reaches TTLock.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { handle, testCode, TEST_NAME } from './proof.ts';

const TOK = 't'.repeat(40);
const ENV: Record<string, string> = { TTLOCK_TEST_TOKEN: TOK, TTLOCK_CLIENT_ID: 'cid', TTLOCK_CLIENT_SECRET: 'csec', TTLOCK_USERNAME: 'owner_user', TTLOCK_PASSWORD: 'pw', TTLOCK_API_BASE: 'https://api.example.test' };
const env = (o: Record<string, string>) => (k: string) => o[k];
const req = (b: unknown, auth = TOK) => new Request('https://fn.test/p', { method: 'POST', headers: { authorization: `Bearer ${auth}` }, body: JSON.stringify(b) });
function cloud(o: Record<string, unknown> = {}) {
  const seen: { p: string; b: URLSearchParams }[] = [];
  const f = async (url: string, init?: RequestInit) => {
    const p = new URL(url).pathname; const b = new URLSearchParams(String(init?.body ?? '')); seen.push({ p, b });
    const r = (o[p] ?? ({
      '/oauth2/token': { access_token: 'TOKEN' }, '/v3/lock/list': { list: [{ lockId: 77 }] },
      '/v3/keyboardPwd/add': { keyboardPwdId: 555 }, '/v3/keyboardPwd/change': { errcode: 0 }, '/v3/keyboardPwd/delete': { errcode: 0 },
      '/v3/lockRecord/list': { list: [{ recordType: 4, success: 1, keyboardPwd: '4821', lockDate: 1000, serverDate: 4000 }, { recordType: 4, success: 1, keyboardPwd: '9999', lockDate: 1, serverDate: 2 }, { recordType: 7, success: 1, keyboardPwd: 'CARD', lockDate: 5, serverDate: 6 }] },
    } as Record<string, unknown>)[p]) ?? {};
    return new Response(JSON.stringify(r));
  };
  return { f, seen };
}

Deno.test('only the one-time token may run it', async () => {
  assertEquals((await handle(req({ action: 'types' }, 'x'), env(ENV), cloud().f, () => 1)).status, 403);
  assertEquals((await handle(req({ action: 'types' }, 'short'), env({ ...ENV, TTLOCK_TEST_TOKEN: 'short' }), cloud().f, () => 1)).status, 403);
});

Deno.test('the file has no unlock call', async () => {
  const src = await Deno.readTextFile(new URL('./proof.ts', import.meta.url));
  assert(!/lock\/unlock|\/unlock/.test(src));
});

Deno.test('add: a non-weak 4-digit code through the gateway, named as a test, valid 2 hours', async () => {
  const c = cloud(); const r = await (await handle(req({ action: 'add' }), env(ENV), c.f, () => 10_000_000, () => 0.4821)).json();
  assertEquals(r.ok, true); assertEquals(r.test_code, '4821'); assertEquals(r.keyboardPwdId, 555);
  const add = c.seen.find((s) => s.p === '/v3/keyboardPwd/add')!.b;
  assertEquals(add.get('addType'), '2'); assertEquals(add.get('keyboardPwdName'), TEST_NAME); assertEquals(add.get('lockId'), '77');
  assertEquals(Number(add.get('endDate')) - 10_000_000, 2 * 3600_000);
  assert(!JSON.stringify(r).includes('TOKEN') && !JSON.stringify(r).includes('csec'));
});

Deno.test('weak codes are skipped', () => {
  const seq = [0.1111, 0.1234, 0.4821]; let i = 0;
  assertEquals(testCode(() => seq[i++]), '4821');
});

Deno.test('check: finds only the test code entries, with upload delay; never returns other codes or cards', async () => {
  const r = await (await handle(req({ action: 'check', test_code: '4821', since: 500 }), env(ENV), cloud().f, () => 10_000)).json();
  assertEquals(r.used, true); assertEquals(r.entries, [{ success: true, at: new Date(1000).toISOString(), upload_delay_s: 3 }]);
  assert(!JSON.stringify(r).includes('9999') && !JSON.stringify(r).includes('CARD'));
});

Deno.test('change and delete go through the gateway and need the id', async () => {
  assertEquals((await handle(req({ action: 'delete' }), env(ENV), cloud().f, () => 1)).status, 400);
  const c = cloud();
  assertEquals((await (await handle(req({ action: 'change', keyboardPwdId: 555 }), env(ENV), c.f, () => 1)).json()).ok, true);
  assertEquals((await (await handle(req({ action: 'delete', keyboardPwdId: 555 }), env(ENV), c.f, () => 1)).json()).ok, true);
  assertEquals(c.seen.find((s) => s.p === '/v3/keyboardPwd/change')!.b.get('changeType'), '2');
  assertEquals(c.seen.find((s) => s.p === '/v3/keyboardPwd/delete')!.b.get('deleteType'), '2');
});

Deno.test("TTLock's error is passed on word for word", async () => {
  const r = await (await handle(req({ action: 'add' }), env(ENV), cloud({ '/v3/keyboardPwd/add': { errcode: -3007, errmsg: 'The same passcode already exists' } }).f, () => 1, () => 0.4821)).json();
  assertEquals(r, { ok: false, step: 'add', http: 200, errcode: -3007, errmsg: 'The same passcode already exists' });
});

Deno.test('types: counts record types and upload delay, nothing else', async () => {
  const r = await (await handle(req({ action: 'types' }), env(ENV), cloud().f, () => 1)).json();
  assertEquals(r.record_types, { '4': 2, '7': 1 }); assertEquals(r.records, 3);
  assert(!JSON.stringify(r).includes('4821') && !JSON.stringify(r).includes('CARD'));
});
