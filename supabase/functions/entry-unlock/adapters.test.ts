// entry-unlock adapters: invented links and secrets only (example.test). Nothing here reaches a real lock.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { apiCheck, frameAllowed, pickAdapter, inspectLinkPage, pageFrameable, keyNamesFrom, keySecret, keyStatus, linkAdapter, maskText, md5Hex, secretPartsOf, secretsStatus, ttlockApiAdapter } from './adapters.ts';

const FAKE_LINK = 'https://e.example.test/ekey/web/Xy7Qw9Lm2Pa8Rt?lockKey=ab12cd&id=7788990011';
const env = (o: Record<string, string>) => (k: string) => o[k];

Deno.test('keyStatus: Set and host only, never the path or query', () => {
  assertEquals(keyStatus(FAKE_LINK), { set: true, host: 'e.example.test' });
  assertEquals(keyStatus(undefined), { set: false, host: null });
  assertEquals(keyStatus('   '), { set: false, host: null });
  assertEquals(keyStatus('not a link'), { set: true, host: null });
  const s = secretsStatus(env({ TTLOCK_UNLOCK_KEY_A: FAKE_LINK }), ['key_a', 'key_b']);
  assert(!JSON.stringify(s).includes('Xy7Q'));
  assertEquals(s.links, [{ key: 'key_a', set: true, host: 'e.example.test' }, { key: 'key_b', set: false, host: null }]);
});

Deno.test('key names come from the secret NAMES, never from code or values', () => {
  assertEquals(keyNamesFrom(['TTLOCK_UNLOCK_KEY_B', 'TTLOCK_UNLOCK_KEY_A', 'TTLOCK_CLIENT_ID', 'TTLOCK_UNLOCK_', 'TTLOCK_UNLOCK_bad', 'X_TTLOCK_UNLOCK_C', 'TTLOCK_UNLOCK_KEY_A']), ['key_a', 'key_b']);
  assertEquals(keySecret('key_a'), 'TTLOCK_UNLOCK_KEY_A');
});

Deno.test('link adapter: makes no network call and hands over the key page link (link_page)', async () => {
  const real = globalThis.fetch;
  let called = 0;
  globalThis.fetch = (() => { called++; return Promise.reject(new Error('no')); }) as typeof fetch;
  try {
    const a = linkAdapter(env({ TTLOCK_UNLOCK_KEY_B: FAKE_LINK }));
    assertEquals(a.ready('key_b'), true);
    assertEquals(a.ready('key_a'), false);
    assertEquals(a.ready('KEY_B'), false);
    assertEquals(await a.unlock('key_b'), { opened: false, code: 'link_page', url: FAKE_LINK });
    assertEquals(await a.unlock('key_a'), { opened: false, code: 'key_not_a_link' });
    assertEquals(await linkAdapter(env({ TTLOCK_UNLOCK_KEY_B: 'http://e.example.test/x' })).unlock('key_b'), { opened: false, code: 'key_not_a_link' });
    assertEquals(await linkAdapter(env({ TTLOCK_UNLOCK_KEY_B: 'not a link' })).unlock('key_b'), { opened: false, code: 'key_not_a_link' });
    assertEquals(await linkAdapter(env({ TTLOCK_UNLOCK_KEY_B: 'javascript:alert(1)' })).unlock('key_b'), { opened: false, code: 'key_not_a_link' });
    assertEquals(called, 0);
  } finally { globalThis.fetch = real; }
});

Deno.test('md5 for the TTLock password', async () => {
  assertEquals(await md5Hex('abc'), '900150983cd24fb0d6963f7d28e17f72');
});

const API = { TTLOCK_CLIENT_ID: 'cid', TTLOCK_CLIENT_SECRET: 'csec', TTLOCK_USERNAME: 'user', TTLOCK_PASSWORD: 'abc', TTLOCK_LOCK_ID: '42', TTLOCK_API_BASE: 'https://api.example.test' };
function apiFetch(unlockBody: unknown, tokenOk = true) {
  const seen: { url: string; body: string }[] = [];
  const f = async (url: string, init?: RequestInit) => {
    seen.push({ url, body: String(init?.body ?? '') });
    if (url.endsWith('/oauth2/token')) return new Response(JSON.stringify(tokenOk ? { access_token: 'tok' } : { errcode: 10003 }), { status: 200 });
    return new Response(JSON.stringify(unlockBody), { status: 200 });
  };
  return { f, seen };
}

Deno.test('TTLock API: token then unlock, the documented fields, errcode 0 opens', async () => {
  const { f, seen } = apiFetch({ errcode: 0 });
  const a = ttlockApiAdapter(env(API), f, () => 1700000000000);
  assert(a.ready('key_a'));
  assertEquals(await a.unlock('key_a'), { opened: true, code: 'opened' });
  assertEquals(seen.map((s) => s.url), ['https://api.example.test/oauth2/token', 'https://api.example.test/v3/lock/unlock']);
  assertEquals(Object.fromEntries(new URLSearchParams(seen[0].body)), { client_id: 'cid', client_secret: 'csec', username: 'user', password: '900150983cd24fb0d6963f7d28e17f72' });
  assertEquals(Object.fromEntries(new URLSearchParams(seen[1].body)), { clientId: 'cid', accessToken: 'tok', lockId: '42', date: '1700000000000' });
});

Deno.test('TTLock API: failures are short codes only', async () => {
  assertEquals(await ttlockApiAdapter(env(API), apiFetch({ errcode: -3003, errmsg: 'gateway is busy' }).f, () => 1).unlock('key_a'), { opened: false, code: 'api_err_m3003' });
  assertEquals(await ttlockApiAdapter(env(API), apiFetch({}, false).f, () => 1).unlock('key_a'), { opened: false, code: 'api_token_failed' });
  assertEquals(await ttlockApiAdapter(env(API), () => Promise.reject(new Error('down')), () => 1).unlock('key_a'), { opened: false, code: 'api_unreachable' });
  const missing = ttlockApiAdapter(env({ ...API, TTLOCK_PASSWORD: '' }), apiFetch({ errcode: 0 }).f, () => 1);
  assertEquals(missing.ready('key_a'), false);
  assertEquals(await missing.unlock('key_a'), { opened: false, code: 'api_not_set' });
});

// a fake TTLock cloud: token, lock list, unlock
function cloud(o: { locks?: unknown[]; unlock?: unknown; tokenOk?: boolean } = {}) {
  const seen: { path: string; body: Record<string, string> }[] = [];
  const f = async (url: string, init?: RequestInit) => {
    const path = new URL(url).pathname, body = Object.fromEntries(new URLSearchParams(String(init?.body ?? '')));
    seen.push({ path, body });
    if (path === '/oauth2/token') return new Response(JSON.stringify(o.tokenOk === false ? { errcode: 10003 } : { access_token: 'tok' }));
    if (path === '/v3/lock/list') return new Response(JSON.stringify({ list: o.locks ?? [{ lockId: 77, lockAlias: 'Front door', electricQuantity: 81, hasGateway: 1 }] }));
    return new Response(JSON.stringify(o.unlock ?? { errcode: 0 }));
  };
  return { f, seen };
}
const NOID = { ...API, TTLOCK_LOCK_ID: '' };

Deno.test('TTLock API: without TTLOCK_LOCK_ID the account\'s one lock is used; none or many is a clear code', async () => {
  let c = cloud();
  assertEquals(await ttlockApiAdapter(env(NOID), c.f, () => 5).unlock('key_a'), { opened: true, code: 'opened' });
  assertEquals(c.seen.map((x) => x.path), ['/oauth2/token', '/v3/lock/list', '/v3/lock/unlock']);
  assertEquals(c.seen[2].body.lockId, '77');
  c = cloud({ locks: [] });
  assertEquals(await ttlockApiAdapter(env(NOID), c.f, () => 5).unlock('key_a'), { opened: false, code: 'api_no_lock' });
  c = cloud({ locks: [{ lockId: 1 }, { lockId: 2 }] });
  assertEquals(await ttlockApiAdapter(env(NOID), c.f, () => 5).unlock('key_a'), { opened: false, code: 'api_many_locks' });
  assert(!c.seen.some((x) => x.path === '/v3/lock/unlock'), 'never guesses a lock');
});

Deno.test('the door press stays on the link page with the API secrets set; only adapter ttlock_api uses TTLock, link page as backup', async () => {
  const LINKS = { TTLOCK_UNLOCK_KEY_A: FAKE_LINK };
  let called = 0;
  const count = (() => { called++; return Promise.reject(new Error('no')); }) as never;
  let a = pickAdapter('link', env({ ...API, ...LINKS }), count, () => 5);
  assertEquals(await a.unlock('key_a'), { opened: false, code: 'link_page', url: FAKE_LINK });
  assertEquals(called, 0, 'secrets alone never send a press to TTLock');
  a = pickAdapter('ttlock_api', env({ ...API, ...LINKS }), cloud().f, () => 5);
  assertEquals(await a.unlock('key_a'), { opened: true, code: 'opened' });
  a = pickAdapter('ttlock_api', env({ ...API, ...LINKS }), cloud({ unlock: { errcode: -3003 } }).f, () => 5);
  assertEquals(await a.unlock('key_a'), { opened: false, code: 'link_page', url: FAKE_LINK, backup: true, why: 'api_err_m3003' }, 'TTLock did not confirm: the link page');
  a = pickAdapter('ttlock_api', env(LINKS), count, () => 5);
  assertEquals(await a.unlock('key_a'), { opened: false, code: 'link_page', url: FAKE_LINK });
  assertEquals(called, 0, 'no API secrets: no call to TTLock');
});

Deno.test('API check: read-only, never unlocks; lock name, battery, gateway; no secret in the answer', async () => {
  const c = cloud();
  const r = await apiCheck(env(NOID), c.f, () => 5);
  assertEquals(r, { locks: 1, lock: { alias: 'Front door', battery: 81, gateway: true }, chosen: 'only' });
  assert(!c.seen.some((x) => x.path === '/v3/lock/unlock'));
  assert(!JSON.stringify(r).includes('tok') && !JSON.stringify(r).includes('csec'));
  assertEquals(await apiCheck(env({ ...API, TTLOCK_LOCK_ID: '9' }), cloud().f, () => 5), { locks: 1, lock: null, chosen: 'none' });
  assertEquals(await apiCheck(env(NOID), cloud({ tokenOk: false }).f, () => 5), { error: 'api_token_failed' });
  assertEquals(await apiCheck(env({}), cloud().f, () => 5), { error: 'api_not_set' });
  assertEquals((await apiCheck(env(NOID), cloud({ locks: [{ lockId: 3, lockAlias: '<b>Door</b>', electricQuantity: 'x' }] }).f, () => 5) as { lock: unknown }).lock, { alias: 'bDoorb', battery: null, gateway: null });
});

Deno.test('page check: masks every part of the link, long tokens and digit codes; returns no URL', async () => {
  const html = `<html><head><title>eKey Xy7Qw9Lm2Pa8Rt</title><script src="/static/app.js"></script><script src="https://cdn.other.test/x.js"></script></head>
    <body><button onclick="doUnlock()">Click to unlock</button><script>var k="ab12cd"; var code=123456; function doUnlock(){ fetch("/api/lock/unlock?id=7788990011&sign=ZZZZZZZZZZZZZZZZZZ") }</script></body></html>`;
  const js = `function unlockLock(t){ return post("/v3/ekey/unlock", { lockKey: t, token: "QQQQQQQQQQQQQQQQQQQQ" }) }`;
  const seen: string[] = [];
  const f = async (url: string) => { seen.push(url); return new Response(url.endsWith('app.js') ? js : html, { status: 200 }); };
  const page = await inspectLinkPage(FAKE_LINK, f);
  assert(!('error' in page));
  const text = JSON.stringify(page);
  for (const secret of ['Xy7Qw9Lm2Pa8Rt', 'ab12cd', '7788990011', '123456', 'ZZZZZZZZZZZZ', 'QQQQQQQQQQQQ', 'ekey/web']) assert(!text.includes(secret), `leaked ${secret}`);
  assert(text.includes('/api/lock/unlock'));
  assert(text.includes('/v3/•••/unlock')); // "ekey" is part of the link's own path, so it is masked too
  assert(!/(^|[^A-Za-z0-9])cd"/.test(text)); // no half of a masked secret at a snippet's edge
  assertEquals(page.host, 'e.example.test');
  assertEquals(page.scripts, ['/static/app.js', 'cdn.other.test/x.js']);
  assertEquals(seen.length, 2); // the page and its one same-host script; the other host is named, never fetched
});

Deno.test('page check: refuses a missing, non-https or broken key', async () => {
  const f = () => Promise.reject(new Error('no'));
  assertEquals(await inspectLinkPage(undefined, f), { error: 'key_not_set' });
  assertEquals(await inspectLinkPage('http://e.example.test/x', f), { error: 'key_not_https' });
  assertEquals(await inspectLinkPage('nope', f), { error: 'key_not_a_link' });
  assertEquals(await inspectLinkPage(FAKE_LINK, f), { error: 'page_unreachable' });
});

Deno.test('maskText and secretPartsOf', () => {
  const parts = secretPartsOf(new URL(FAKE_LINK));
  assert(parts.includes('Xy7Qw9Lm2Pa8Rt') && parts.includes('ab12cd'));
  assertEquals(maskText('see https://e.example.test/ekey/web/Xy7Qw9Lm2Pa8Rt now', parts), 'see e.example.test/••• now');
});

Deno.test('frame check: X-Frame-Options or a frame-ancestors without the Staff app means no; none means yes', () => {
  const H = (o: Record<string, string>) => new Headers(o);
  assertEquals(frameAllowed(H({})), true);
  assertEquals(frameAllowed(H({ 'X-Frame-Options': 'SAMEORIGIN' })), false);
  assertEquals(frameAllowed(H({ 'x-frame-options': 'DENY' })), false);
  assertEquals(frameAllowed(H({ 'Content-Security-Policy': "default-src 'self'; frame-ancestors 'self'" })), false);
  assertEquals(frameAllowed(H({ 'Content-Security-Policy': "frame-ancestors 'none'" })), false);
  assertEquals(frameAllowed(H({ 'Content-Security-Policy': 'frame-ancestors *' })), true);
  assertEquals(frameAllowed(H({ 'Content-Security-Policy': "frame-ancestors 'self' https://cascadereservations-del.github.io" })), true);
  assertEquals(frameAllowed(H({ 'Content-Security-Policy': "script-src 'self'" })), true);
});

Deno.test('frame check asks only the host root page with HEAD, never the key link; errors mean no', async () => {
  const seen: { url: string; method?: string }[] = [];
  const f = (url: string, init?: RequestInit) => { seen.push({ url, method: init?.method }); return Promise.resolve(new Response(null, { status: 200 })); };
  assertEquals(await pageFrameable(FAKE_LINK, f), true);
  assertEquals(seen, [{ url: 'https://e.example.test/', method: 'HEAD' }]);
  assertEquals(await pageFrameable(FAKE_LINK, () => Promise.resolve(new Response(null, { status: 200, headers: { 'x-frame-options': 'DENY' } }))), false);
  assertEquals(await pageFrameable(FAKE_LINK, () => Promise.reject(new Error('down'))), false);
  assertEquals(await pageFrameable('http://e.example.test/x', f), false);
});
