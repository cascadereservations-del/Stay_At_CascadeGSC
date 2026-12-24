// door-codes TTLock calls with a fake TTLock: the sign-in form, the exact add / change / delete / records fields, and that no other path can be called.
// Invented values only (client ids, passwords and codes are made up).
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { cleanMsg, connectTTLock, md5Hex, PATHS } from './ttlock.ts';

const ENV: Record<string, string> = { TTLOCK_CLIENT_ID: 'cid-fake', TTLOCK_CLIENT_SECRET: 'csec-fake', TTLOCK_USERNAME: 'user-fake', TTLOCK_PASSWORD: 'pw-fake' };
const NOW = Date.UTC(2027, 0, 5, 2, 0, 0);
type Call = { path: string; form: Record<string, string> };

function fakeTT(over: Record<string, unknown> = {}, locks: unknown[] = [{ lockId: 77, lockAlias: 'Front' }]) {
  const calls: Call[] = [];
  const fetchFn = async (url: string, init?: RequestInit) => {
    const u = new URL(url);
    const form = Object.fromEntries(new URLSearchParams(String(init?.body ?? '')));
    calls.push({ path: u.pathname, form });
    const body = u.pathname in over ? over[u.pathname]
      : u.pathname === '/oauth2/token' ? { access_token: 'tok-fake' }
      : u.pathname === '/v3/lock/list' ? { list: locks }
      : u.pathname === '/v3/keyboardPwd/add' ? { keyboardPwdId: 555 }
      : u.pathname === '/v3/lockRecord/list' ? { list: [{ recordType: 4, success: 1, keyboardPwd: '4821', lockDate: NOW - 1000 }] }
      : { errcode: 0, errmsg: 'none error message' };
    return new Response(JSON.stringify(body), { status: 200 });
  };
  return { calls, fetchFn };
}

Deno.test('sign-in: the md5 of the password, then the one lock', async () => {
  const f = fakeTT();
  const c = await connectTTLock((k) => ENV[k], f.fetchFn, () => NOW);
  assert(c.ok);
  assertEquals(f.calls[0], { path: '/oauth2/token', form: { client_id: 'cid-fake', client_secret: 'csec-fake', username: 'user-fake', password: await md5Hex('pw-fake') } });
  assertEquals(f.calls[1].path, '/v3/lock/list');
  assertEquals(f.calls.length, 2);
});

Deno.test('add, change, delete and records send TTLock exactly these fields', async () => {
  const f = fakeTT();
  const c = await connectTTLock((k) => ENV[k], f.fetchFn, () => NOW);
  assert(c.ok);
  assertEquals(await c.lock.add('4821', 'Za 5-8 Jan 3F2A', NOW, NOW + 3_600_000), { ok: true, pwdId: 555 });
  assertEquals(await c.lock.change(555, 'Za 5-9 Jan 3F2A', NOW, NOW + 7_200_000), { ok: true, pwdId: null });
  assertEquals(await c.lock.remove(555), { ok: true, pwdId: null });
  assertEquals((await c.lock.records(NOW - 60_000))?.[0], { type: 4, success: true, code: '4821', lockDate: NOW - 1000 });
  const base = { clientId: 'cid-fake', accessToken: 'tok-fake', lockId: '77', date: String(NOW) };
  assertEquals(f.calls[2], { path: '/v3/keyboardPwd/add', form: { ...base, keyboardPwd: '4821', keyboardPwdName: 'Za 5-8 Jan 3F2A', startDate: String(NOW), endDate: String(NOW + 3_600_000), addType: '2' } });
  assertEquals(f.calls[3], { path: '/v3/keyboardPwd/change', form: { ...base, keyboardPwdId: '555', keyboardPwdName: 'Za 5-9 Jan 3F2A', startDate: String(NOW), endDate: String(NOW + 7_200_000), changeType: '2' } });
  assertEquals(f.calls[4], { path: '/v3/keyboardPwd/delete', form: { ...base, keyboardPwdId: '555', deleteType: '2' } });
  assertEquals(f.calls[5], { path: '/v3/lockRecord/list', form: { ...base, startDate: String(NOW - 120_000), endDate: String(NOW + 60_000), pageNo: '1', pageSize: '100' } });
  assert(f.calls.every((x) => (PATHS as readonly string[]).includes(x.path)), 'only the allowed paths');
});

Deno.test('TTLock errors come back as its number and words, without long digit runs', async () => {
  const f = fakeTT({ '/v3/keyboardPwd/add': { errcode: -3007, errmsg: 'Passcode 4821 already exists!' } });
  const c = await connectTTLock((k) => ENV[k], f.fetchFn, () => NOW);
  assert(c.ok);
  assertEquals(await c.lock.add('4821', 'Za', NOW, NOW + 1), { ok: false, errcode: -3007, errmsg: 'Passcode # already exists' });
  assertEquals(cleanMsg('Gateway 12345 busy'), 'Gateway # busy');
});

Deno.test('sign-in failures and missing secrets stop before any lock call', async () => {
  const f = fakeTT({ '/oauth2/token': { errcode: 10003, errmsg: 'invalid account' } });
  assertEquals(await connectTTLock((k) => ENV[k], f.fetchFn, () => NOW), { ok: false, step: 'sign_in', errcode: 10003, errmsg: 'invalid account' });
  assertEquals(f.calls.length, 1);
  const g = fakeTT();
  const r = await connectTTLock((k) => (k === 'TTLOCK_PASSWORD' ? undefined : ENV[k]), g.fetchFn, () => NOW);
  assertEquals(r.ok, false);
  assertEquals(g.calls.length, 0);
  const h = fakeTT({}, [{ lockId: 1 }, { lockId: 2 }]);
  assertEquals((await connectTTLock((k) => ENV[k], h.fetchFn, () => NOW) as { step: string }).step, 'lock');
  const i = fakeTT({}, [{ lockId: 1 }, { lockId: 2 }]);
  assert((await connectTTLock((k) => (k === 'TTLOCK_LOCK_ID' ? '2' : ENV[k]), i.fetchFn, () => NOW)).ok, 'TTLOCK_LOCK_ID picks one of several');
});

Deno.test('a thrown network error is an answer, not a crash', async () => {
  let n = 0;
  const fetchFn = async (url: string) => {
    n++;
    const p = new URL(url).pathname;
    if (p === '/v3/keyboardPwd/add') throw new DOMException('timed out', 'TimeoutError');
    return new Response(JSON.stringify(p === '/oauth2/token' ? { access_token: 't' } : { list: [{ lockId: 1 }] }));
  };
  const c = await connectTTLock((k) => ENV[k], fetchFn, () => NOW);
  assert(c.ok);
  assertEquals(await c.lock.add('4821', 'Za', NOW, NOW + 1), { ok: false, errcode: null, errmsg: 'TimeoutError' });
  assertEquals(n, 3);
});
