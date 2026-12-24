// ttlock-code-list: fakes only (fake codes, fake names). Nothing reaches TTLock.
import { assert, assertEquals, assertRejects } from 'jsr:@std/assert@1';
import { handle, manila, mask, MAX_PAGES, NotReadOnly, READ_PATHS, ttPost } from './list.ts';

const TOK = 'a'.repeat(48);
const ENV: Record<string, string> = { TTLOCK_TEST_TOKEN: TOK, TTLOCK_CLIENT_ID: 'cid', TTLOCK_CLIENT_SECRET: 'csec', TTLOCK_USERNAME: 'owner_user', TTLOCK_PASSWORD: 'pw-secret', TTLOCK_API_BASE: 'https://api.example.test' };
const env = (o: Record<string, string>) => (k: string) => o[k];
const req = (auth: string | null = TOK, method = 'POST') =>
  new Request('https://fn.test/ttlock-code-list', { method, headers: auth === null ? {} : { authorization: `Bearer ${auth}` } });

// 2026-12-23 14:00 Manila = 06:00 UTC; 2026-12-26 12:00 Manila = 04:00 UTC.
const START = Date.UTC(2026, 11, 23, 6, 0);
const END = Date.UTC(2026, 11, 26, 4, 0);
const code = (i: number, extra: Record<string, unknown> = {}) => ({
  keyboardPwdId: 9000 + i, lockId: 77, keyboardPwd: String(4800 + i), keyboardPwdName: `Guest ${String.fromCharCode(65 + (i % 26))}`,
  keyboardPwdType: 3, startDate: START + i * 60_000, endDate: END, isCustom: 1, status: 1, senderUsername: 'owner_user', ...extra,
});
const PAGES: unknown[][] = [
  Array.from({ length: 100 }, (_, i) => code(i)),
  Array.from({ length: 100 }, (_, i) => code(100 + i)),
  [code(200, { keyboardPwd: '4821', keyboardPwdName: 'Guest A', keyboardPwdType: 2, endDate: 0, isCustom: 0 }), code(201)],
];

function cloud(o: { token?: unknown; locks?: unknown; pages?: unknown[][]; pagesField?: boolean; ic?: unknown; pageErr?: number } = {}) {
  const seen: { path: string; body: URLSearchParams }[] = [];
  const pages = o.pages ?? PAGES;
  const total = pages.reduce((n, p) => n + p.length, 0);
  const f = async (url: string, init?: RequestInit) => {
    const path = new URL(url).pathname;
    const body = new URLSearchParams(String(init?.body ?? ''));
    seen.push({ path, body });
    if (path === '/oauth2/token') return new Response(JSON.stringify(o.token ?? { access_token: 'TOKEN-SECRET' }));
    if (path === '/v3/lock/list') return new Response(JSON.stringify(o.locks ?? { list: [{ lockId: 77, lockAlias: 'Front door', lockKey: 'KEYDATA' }] }));
    if (path === '/v3/lock/listKeyboardPwd') {
      const n = Number(body.get('pageNo'));
      if (o.pageErr === n) return new Response(JSON.stringify({ errcode: -3, errmsg: 'bad lock 123456789' }));
      const list = pages[n - 1] ?? [];
      return new Response(JSON.stringify({ list, pageNo: n, pageSize: 100, ...(o.pagesField === false ? {} : { pages: pages.length }), total }));
    }
    if (path === '/v3/identityCard/list') return new Response(JSON.stringify(o.ic ?? { list: [{ cardNumber: '99887766' }], total: 1, pages: 1 }));
    return new Response('{}');
  };
  return { f, seen, paths: () => seen.map((s) => s.path) };
}

Deno.test('caller check: POST only, missing token 401, wrong/short/unset token 403', async () => {
  const c = cloud();
  assertEquals((await handle(req(TOK, 'GET'), env(ENV), c.f, () => 1)).status, 405);
  assertEquals((await handle(req(null), env(ENV), c.f, () => 1)).status, 401);
  assertEquals((await handle(req('b'.repeat(48)), env(ENV), c.f, () => 1)).status, 403);
  assertEquals((await handle(req(TOK + 'x'), env(ENV), c.f, () => 1)).status, 403);
  assertEquals((await handle(req('short'), env({ ...ENV, TTLOCK_TEST_TOKEN: 'short' }), c.f, () => 1)).status, 403);
  assertEquals((await handle(req(TOK), env({ ...ENV, TTLOCK_TEST_TOKEN: '' }), c.f, () => 1)).status, 403);
  assertEquals(c.seen.length, 0, 'TTLock is never contacted before the caller check passes');
  assertEquals((await handle(req(TOK), env(ENV), c.f, () => 1)).status, 200);
});

Deno.test('reads all 3 pages of passcodes, counts IC cards, shapes each code', async () => {
  const c = cloud();
  const r = await (await handle(req(), env(ENV), c.f, () => START)).json();
  assertEquals(r.ok, true);
  assertEquals(r.read_only, true);
  assertEquals(r.unlock_called, false);
  assertEquals(r.locks.length, 1);
  const L = r.locks[0];
  assertEquals(L.lockAlias, 'Front door');
  assertEquals(L.total, 202);
  assertEquals(L.passcodes.length, 202);
  assertEquals(L.pages_read, 3);
  assertEquals(L.all_pages_read, true);
  assertEquals(L.ic_card_count, 1);
  const kp = c.seen.filter((s) => s.path === '/v3/lock/listKeyboardPwd');
  assertEquals(kp.map((s) => s.body.get('pageNo')), ['1', '2', '3']);
  assert(kp.every((s) => s.body.get('pageSize') === '100' && s.body.get('lockId') === '77' && s.body.get('date')));
  const a = L.passcodes.find((p: { keyboardPwdName: string; keyboardPwd: string }) => p.keyboardPwdName === 'Guest A' && p.keyboardPwd === '4821');
  assertEquals(a, {
    keyboardPwdName: 'Guest A', keyboardPwd: '4821', keyboardPwdType: 2, typeName: 'permanent', startDate: START + 200 * 60_000,
    startManila: '2026-12-23 17:20', endDate: 0, endManila: 'no end', noEnd: true, isCustom: false, status: 1, senderUsername: 'owner_user',
  });
  const first = L.passcodes[0];
  assertEquals([first.keyboardPwd, first.startManila, first.endManila, first.noEnd, first.typeName], ['4800', '2026-12-23 14:00', '2026-12-26 12:00', false, 'period']);
  const s = JSON.stringify(r);
  for (const bad of ['TOKEN-SECRET', 'csec', 'pw-secret', 'KEYDATA', '99887766']) assert(!s.includes(bad), bad);
});

Deno.test('paging without a pages field stops on total, then on an empty page; never past the 50-page cap', async () => {
  const c = cloud({ pagesField: false });
  const r = await (await handle(req(), env(ENV), c.f, () => 1)).json();
  assertEquals(r.locks[0].pages_read, 3);
  assertEquals(r.locks[0].passcodes.length, 202);

  const e = cloud({ pages: [[code(1)], [], [code(2)]], pagesField: false });
  // total says 2 but page 2 is empty: stop there.
  const r2 = await (await handle(req(), env(ENV), e.f, () => 1)).json();
  assertEquals(r2.locks[0].pages_read, 2);

  const many = Array.from({ length: 60 }, (_, i) => [code(i)]);
  const m = cloud({ pages: many });
  const r3 = await (await handle(req(), env(ENV), m.f, () => 1)).json();
  assertEquals(r3.locks[0].pages_read, MAX_PAGES);
  assertEquals(r3.locks[0].all_pages_read, false);
});

Deno.test('read-only allowlist: no add/change/delete/unlock/lock path can be called', async () => {
  assertEquals([...READ_PATHS].sort(), ['/oauth2/token', '/v3/identityCard/list', '/v3/lock/list', '/v3/lock/listKeyboardPwd']);
  let calls = 0;
  const post = ttPost(async () => { calls++; return new Response('{}'); }, 'https://api.example.test');
  for (const p of ['/v3/lock/unlock', '/v3/lock/lock', '/v3/keyboardPwd/add', '/v3/keyboardPwd/change', '/v3/keyboardPwd/delete', '/v3/keyboardPwd/get',
    '/v3/identityCard/add', '/v3/identityCard/delete', '/v3/identityCard/clear', '/v3/lock/delete', '/v3/lock/rename', '/v3/key/send', '/v3/gateway/unlock',
    '/v3/lock/listKeyboardPwd/../../lock/unlock', '/v3/lock/listKeyboardPwd?x=1', '/oauth2/token/../../v3/lock/unlock', '']) {
    await assertRejects(() => post(p, {}), NotReadOnly);
  }
  assertEquals(calls, 0);
  // The source holds no write path at all.
  const src = await Deno.readTextFile(new URL('./list.ts', import.meta.url));
  for (const w of ['unlock\'', '/lock/lock', '/add', '/change', '/delete', '/clear', '/rename', '/get\'', '/send']) assert(!src.includes(w), w);
  // A full run only touches allowlisted paths.
  const c = cloud();
  await handle(req(), env(ENV), c.f, () => 1);
  assert(c.paths().every((p) => READ_PATHS.has(p)));
});

Deno.test('TTLock error text is masked (4+ digit runs) and the run stops; page error is reported per lock', async () => {
  assertEquals(mask('code 4821 for room 12 id 1234567'), 'code **** for room 12 id ****');
  const c = cloud({ token: { errcode: 10003, errmsg: 'invalid account 09171234567' } });
  const r = await (await handle(req(), env(ENV), c.f, () => 1)).json();
  assertEquals([r.ok, r.step, r.errcode, r.errmsg], [false, 'sign_in', 10003, 'invalid account ****']);
  assertEquals(c.paths(), ['/oauth2/token']);
  const p = cloud({ pageErr: 2 });
  const r2 = await (await handle(req(), env(ENV), p.f, () => 1)).json();
  assertEquals(r2.ok, false);
  assertEquals(r2.locks[0].pages_read, 1);
  assertEquals(r2.locks[0].all_pages_read, false);
  assertEquals(r2.locks[0].error, { page: 2, http: 200, errcode: -3, errmsg: 'bad lock ****' });
  const m = await (await handle(req(), env({ ...ENV, TTLOCK_PASSWORD: '' }), cloud().f, () => 1)).json();
  assertEquals(m, { ok: false, step: 'secrets', missing: ['TTLOCK_PASSWORD'] });
});

Deno.test('Manila time: UTC+8, YYYY-MM-DD HH:mm, crosses the date line; 0/missing is null', () => {
  assertEquals(manila(Date.UTC(2026, 11, 28, 16, 30)), '2026-12-29 00:30');
  assertEquals(manila(Date.UTC(2026, 11, 31, 23, 59)), '2027-01-01 07:59');
  assertEquals(manila(0), null);
  assertEquals(manila(undefined), null);
});

Deno.test('logs carry counts only: no digits, names, usernames or body', async () => {
  const logged: string[] = [];
  const keep = { log: console.log, info: console.info, warn: console.warn, error: console.error, debug: console.debug };
  const spy = (...a: unknown[]) => { logged.push(a.map((x) => typeof x === 'string' ? x : JSON.stringify(x)).join(' ')); };
  Object.assign(console, { log: spy, info: spy, warn: spy, error: spy, debug: spy });
  try {
    await handle(req(), env(ENV), cloud().f, () => 1);
    await handle(req(), env(ENV), cloud({ pageErr: 1 }).f, () => 1);
    await handle(req(), env(ENV), cloud({ token: { errcode: 1, errmsg: 'x 4821' } }).f, () => 1);
    await handle(req(), env(ENV), (async () => { throw new TypeError('boom 4821'); }) as never, () => 1);
  } finally {
    Object.assign(console, keep);
  }
  assert(logged.length >= 4);
  const all = logged.join('\n');
  for (const bad of ['4821', '4800', '4999', 'Guest', 'owner_user', 'Front door', 'TOKEN-SECRET', 'keyboardPwd', 'boom']) assert(!all.includes(bad), bad);
  // Only small counts/error codes: no run of 4+ digits anywhere in the logs.
  assert(!/\d{4,}/.test(all), all);
});
