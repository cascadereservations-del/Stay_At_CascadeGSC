// door_app_r2: the role path (API or eKey link), the backup link and the lock action. Stubs only; no network.
import { assertEquals } from 'jsr:@std/assert@1';
import { pickAdapter } from './adapters.ts';
import { type Deps, handle } from './logic.ts';

const LINK = 'https://key.example.test/FAKE-NOT-A-KEY';
const ENV: Record<string, string> = { TTLOCK_UNLOCK_MAIN: LINK, TTLOCK_CLIENT_ID: 'fake', TTLOCK_CLIENT_SECRET: 'fake', TTLOCK_USERNAME: 'fake', TTLOCK_PASSWORD: 'fake', TTLOCK_LOCK_ID: '1' };

function make(o: { api: boolean; errcode?: number; timeout?: boolean }) {
  const rpcs: [string, Record<string, unknown>][] = [], paths: string[] = [];
  const fetchFn = (u: string) => {
    const path = new URL(u).pathname; paths.push(path);
    if (o.timeout && path.startsWith('/v3/lock/')) return Promise.reject(new DOMException('timed out', 'TimeoutError'));
    return Promise.resolve(new Response(JSON.stringify(path === '/oauth2/token' ? { access_token: 'fake' } : { errcode: o.errcode ?? 0 })));
  };
  const deps: Deps = {
    authorize: () => Promise.resolve({ userId: '11111111-1111-4111-8111-111111111111' }),
    rpc: (fn, args) => { rpcs.push([fn, args]); return Promise.resolve({ data: fn === 'entry_unlock_gate_v1' ? { ok: true, key_name: 'main', adapter: 'link', api: o.api, name: 'Pat' } : { ok: true }, error: null }); },
    adapter: (kind) => pickAdapter(kind, (k) => ENV[k], fetchFn, () => 0),
    keyNames: () => ['main'], secrets: () => ({}), inspect: () => Promise.resolve({ error: 'x' }), apiCheck: () => Promise.resolve({ error: 'x' }),
    frameable: () => Promise.resolve(false), alert: () => Promise.resolve(), now: () => new Date(0), log: () => {},
  };
  const press = async (action: string) => (await handle(new Request('https://x.test', { method: 'POST', body: JSON.stringify({ action, entry_key: 'front_door', request_id: '22222222-2222-4222-8222-222222222222' }) }), deps)).json();
  const finished = () => rpcs.filter(([f]) => f === 'entry_unlock_finish_v1').map(([, a]) => [a.p_result, a.p_reason]);
  return { press, paths, rpcs, finished };
}

Deno.test('a role in api_roles unlocks and locks by the API', async () => {
  const u = make({ api: true });
  assertEquals(await u.press('unlock'), { ok: true, opened: true, code: 'opened' });
  assertEquals(u.paths.at(-1), '/v3/lock/unlock');
  assertEquals('p_action' in u.rpcs[0][1], false);
  const l = make({ api: true });
  assertEquals(await l.press('lock'), { ok: true, opened: false, locked: true, code: 'locked' });
  assertEquals(l.paths.at(-1), '/v3/lock/lock');
  assertEquals(l.rpcs[0][1].p_action, 'lock');
  assertEquals(l.finished(), [['locked', 'locked']]);
});

Deno.test('a role not in api_roles keeps the eKey link and cannot lock', async () => {
  const u = make({ api: false });
  assertEquals(await u.press('unlock'), { ok: true, opened: false, code: 'link_page', open_url: LINK, in_app: false });
  assertEquals(u.paths, []);
  const l = make({ api: false });
  assertEquals(await l.press('lock'), { ok: false, error: 'no_api' });
  assertEquals(l.paths, []);
});

Deno.test('API failure or timeout: the link is the backup, the log says not done', async () => {
  const u = make({ api: true, errcode: -3 });
  assertEquals(await u.press('unlock'), { ok: true, opened: false, code: 'link_page', open_url: LINK, in_app: false, backup: true });
  assertEquals(u.finished(), [['not_opened', 'api_err_m3']]);
  const l = make({ api: true, timeout: true });
  assertEquals((await l.press('lock')).backup, true);
  assertEquals(l.finished(), [['not_locked', 'api_unreachable']]);
});

Deno.test('R2: a lock press without the API secrets is api_not_set, never the unlock page', async () => {
  for (const kind of ['link', 'ttlock_api'] as const) {
    const a = pickAdapter(kind, (k) => k === 'TTLOCK_UNLOCK_MAIN' ? LINK : undefined, () => Promise.reject(new Error('no network')), () => 0);
    assertEquals(await a.lock('main'), { opened: false, code: 'api_not_set' });
  }
});

Deno.test('R2: the owner alert for a lock that did not answer never says it did not lock', async () => {
  const sent: string[] = [];
  const deps: Deps = {
    authorize: () => Promise.resolve({ userId: '11111111-1111-4111-8111-111111111111' }),
    rpc: (fn) => Promise.resolve({ data: fn === 'entry_unlock_gate_v1' ? { ok: true, key_name: 'main', api: true, name: 'Pat' } : { ok: true }, error: null }),
    adapter: () => ({ ready: () => true, unlock: () => Promise.resolve({ opened: false, code: 'api_unreachable' }), lock: () => Promise.resolve({ opened: false, code: 'api_unreachable' }) }),
    keyNames: () => ['main'], secrets: () => ({}), inspect: () => Promise.resolve({ error: 'x' }), apiCheck: () => Promise.resolve({ error: 'x' }),
    frameable: () => Promise.resolve(false), alert: (_o, x) => { sent.push(`${x.title} | ${x.body}`); return Promise.resolve(); }, now: () => new Date(0), log: () => {},
  };
  await handle(new Request('https://x.test', { method: 'POST', body: JSON.stringify({ action: 'lock', entry_key: 'front_door', request_id: '22222222-2222-4222-8222-222222222222' }) }), deps);
  assertEquals(sent, ['No answer from the lock. Check the door. | Pat pressed Lock, 8:00 AM.']);
});
