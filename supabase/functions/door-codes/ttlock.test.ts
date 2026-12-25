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

Deno.test('lock state, read-only: battery from the lock list, gateway online from the gateway list, the newest entry without its digits', async () => {
  const f = fakeTT({
    '/v3/gateway/list': { list: [{ gatewayId: 5, isOnline: 0 }, { gatewayId: 6, isOnline: 1 }] },
    '/v3/lockRecord/list': { list: [
      { recordType: 4, success: 1, keyboardPwd: '4821', lockDate: NOW - 600_000 },
      { recordType: 45, success: 1, lockDate: NOW - 60_000 },               // auto lock: not an entry
      { recordType: 7, success: 0, lockDate: NOW - 30_000 },                // a refused card: not an entry
      { recordType: 7, success: 1, lockDate: NOW - 300_000 },
    ] },
  }, [{ lockId: 77, electricQuantity: 28, hasGateway: 1 }]);
  const c = await connectTTLock((k) => ENV[k], f.fetchFn, () => NOW);
  assert(c.ok);
  assertEquals(c.lock.info, { battery: 28, hasGateway: true });
  assertEquals(await c.lock.gatewayOnline(), true);
  // door_code_safeguards: the successful passcode entries of the same read come along (for the codes' last use), newest first
  assertEquals(await c.lock.lastEntry(), { at: NOW - 300_000, type: 'ic card', uses: [{ code: '4821', at: NOW - 600_000 }] });
  assertEquals(f.calls[2], { path: '/v3/gateway/list', form: { clientId: 'cid-fake', accessToken: 'tok-fake', pageNo: '1', pageSize: '20', date: String(NOW) } });
  assertEquals(f.calls[3], { path: '/v3/lockRecord/list', form: { clientId: 'cid-fake', accessToken: 'tok-fake', lockId: '77', startDate: String(NOW - 86_400_000),
    endDate: String(NOW + 60_000), pageNo: '1', pageSize: '100', date: String(NOW) } });
  assertEquals(f.calls.length, 4, 'reads only: no add, change or delete');
});

Deno.test('lock state: no gateway bound means offline without asking; an unreadable gateway list or record list is "not known"', async () => {
  const f = fakeTT({}, [{ lockId: 77, electricQuantity: 101, hasGateway: 0 }]);
  const c = await connectTTLock((k) => ENV[k], f.fetchFn, () => NOW);
  assert(c.ok);
  assertEquals(c.lock.info, { battery: null, hasGateway: false });
  assertEquals(await c.lock.gatewayOnline(), false);
  assertEquals(f.calls.length, 2);
  const g = fakeTT({ '/v3/gateway/list': { errcode: -1, errmsg: 'busy' }, '/v3/lockRecord/list': { errcode: -1 } }, [{ lockId: 77, electricQuantity: 64 }]);
  const d = await connectTTLock((k) => ENV[k], g.fetchFn, () => NOW);
  assert(d.ok);
  assertEquals(d.lock.info, { battery: 64, hasGateway: null });
  assertEquals(await d.lock.gatewayOnline(), null);
  assertEquals(await d.lock.lastEntry(), null);
});

Deno.test('the passcode list (read-only, before an add): the exact fields, every page, and null when it cannot be read whole', async () => {
  const one = { keyboardPwdId: 9001, keyboardPwd: '4821', keyboardPwdName: 'Za by hand', keyboardPwdType: 3, startDate: NOW, endDate: NOW + 3_600_000 };
  const f = fakeTT({ '/v3/lock/listKeyboardPwd': { list: [one], pageNo: 1, pageSize: 100, pages: 1, total: 1 } });
  const c = await connectTTLock((k) => ENV[k], f.fetchFn, () => NOW);
  assert(c.ok);
  assertEquals(await c.lock.passcodes(), [{ id: 9001, code: '4821', name: 'Za by hand', type: 3, startMs: NOW, endMs: NOW + 3_600_000 }]);
  assertEquals(f.calls[2], { path: '/v3/lock/listKeyboardPwd', form: { clientId: 'cid-fake', accessToken: 'tok-fake', lockId: '77', pageNo: '1', pageSize: '100', orderBy: '1', date: String(NOW) } });
  let page = 0;
  const full = Array.from({ length: 100 }, (_, i) => ({ ...one, keyboardPwdId: i + 1, keyboardPwd: String(5000 + i) }));
  const g = fakeTT({ '/v3/lock/listKeyboardPwd': { get list() { page++; return page === 1 ? full : [one]; }, pages: 2, total: 101 } });
  const c2 = await connectTTLock((k) => ENV[k], g.fetchFn, () => NOW);
  assert(c2.ok);
  assertEquals((await c2.lock.passcodes())?.length, 101, 'two pages');
  const h = fakeTT({ '/v3/lock/listKeyboardPwd': { errcode: -1, errmsg: 'busy' } });
  const c3 = await connectTTLock((k) => ENV[k], h.fetchFn, () => NOW);
  assert(c3.ok);
  assertEquals(await c3.lock.passcodes(), null);
});

Deno.test('review fix: the passcode list is whole or a failed read (pages and total decide)', async () => {
  const one = { keyboardPwdId: 9001, keyboardPwd: '4821', keyboardPwdName: 'Za', keyboardPwdType: 3, startDate: NOW, endDate: NOW + 3_600_000 };
  const read = async (answer: unknown) => {
    const f = fakeTT({ '/v3/lock/listKeyboardPwd': answer });
    const c = await connectTTLock((k) => ENV[k], f.fetchFn, () => NOW);
    assert(c.ok);
    return { got: await c.lock.passcodes(), lists: f.calls.filter((x) => x.path === '/v3/lock/listKeyboardPwd').length };
  };
  assertEquals((await read({ list: [one, { keyboardPwd: '1111' }], pages: 1, total: 2 })).got, null, 'an entry without a numeric id: failed, not left out');
  assertEquals((await read({ list: [one, { ...one, keyboardPwdId: '9002' }], pages: 1, total: 2 })).got, null, 'an id given as text: failed');
  assertEquals((await read({ list: [one] })).got, null, 'no pages or total in the answer: failed');
  assertEquals((await read({ list: [one], pages: 1, total: 3 })).got, null, 'fewer entries than total: failed');
  assertEquals((await read({ list: [one, { ...one, keyboardPwdId: 9002 }], pages: 1, total: 1 })).got, null, 'more entries than total: failed');
  assertEquals((await read({ list: [], pages: 1, total: 4 })).got, null, 'an empty list while total says 4: failed');
  assertEquals((await read({ list: [one], pages: 6, total: 501 })).got, null, 'over 500 or 5 pages: failed, without reading on');
  assertEquals((await read({ list: [one], pages: 6, total: 501 })).lists, 1);
  let n = 0;
  const pg = await read({ get list() { n++; return n === 1 ? Array.from({ length: 100 }, (_, i) => ({ ...one, keyboardPwdId: i + 1 })) : []; }, pages: 2, total: 150 });
  assertEquals(pg.got, null, 'an empty second page while 50 are owed: failed');
  assertEquals((await read({ list: [], pages: 0, total: 0 })).got, [], 'a lock that really has none: an empty list (the database believes it only twice in a row)');
});
