// entry-unlock logic: every path with fakes. No real link, key, PIN or network; the fake key values below are invented test strings.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { StaffAuthError } from '../_shared/staff-auth.ts';
import { type Deps, handle, manilaTime, secretFor } from './logic.ts';
import type { Adapter } from './adapters.ts';

const U = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', OWNER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', RID = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
type Opts = { auth?: 'ok' | 'none' | 'denied'; email?: string | null; secret?: 'ok' | 'wrong' | 'error'; gate?: Record<string, unknown>; wrong?: number;
  ready?: boolean; opened?: boolean; adapterThrows?: boolean; overview?: Record<string, unknown>; paused?: Record<string, unknown> };

function fake(o: Opts = {}) {
  const calls: { rpc: [string, Record<string, unknown>][]; alerts: { owner: string | null; title: string; body: string }[]; secrets: string[]; unlocks: string[]; adapterKinds: string[]; inspected: string[] } =
    { rpc: [], alerts: [], secrets: [], unlocks: [], adapterKinds: [], inspected: [] };
  const adapter: Adapter = {
    ready: () => o.ready ?? true,
    unlock: (k) => { calls.unlocks.push(k); if (o.adapterThrows) throw new Error('x'); return Promise.resolve({ opened: o.opened ?? true, code: (o.opened ?? true) ? 'opened' : 'link_recipe_pending' }); },
  };
  const deps: Deps = {
    authorize: () => o.auth === 'none' ? Promise.reject(new StaffAuthError(401, 'invalid_or_expired_session')) : o.auth === 'denied' ? Promise.reject(new StaffAuthError(403, 'staff_access_denied')) : Promise.resolve({ userId: U }),
    emailOf: () => Promise.resolve(o.email === undefined ? 'honey@staff.cascade.invalid' : o.email),
    checkSecret: (_e, s) => { calls.secrets.push(s); return Promise.resolve(o.secret ?? 'ok'); },
    rpc: (fn, args) => {
      calls.rpc.push([fn, args]);
      if (fn === 'entry_my_buttons_v1') return Promise.resolve({ data: { buttons: [{ entry_key: 'front_door', label: 'Cascade front door' }], owner: false, paused: false }, error: null });
      if (fn === 'entry_unlock_gate_v1') return Promise.resolve({ data: o.gate ?? { ok: true, key_name: 'honey', adapter: 'link', owner_user_id: OWNER, name: 'Honey' }, error: null });
      if (fn === 'entry_unlock_finish_v1') return Promise.resolve({ data: { ok: true, wrong_15m: o.wrong ?? 0 }, error: null });
      if (fn === 'entry_owner_overview_v1') return Promise.resolve({ data: o.overview ?? { ok: true, paused: false, adapter: 'link', grants: [], log: [] }, error: null });
      if (fn === 'entry_set_paused_v1') return Promise.resolve({ data: o.paused ?? { ok: true }, error: null });
      return Promise.resolve({ data: null, error: 'x' });
    },
    adapter: (k) => { calls.adapterKinds.push(k); return adapter; },
    secrets: () => ({ lloyd: { set: true, host: 'e.example.test' }, honey: { set: false, host: null }, api: { set: false } }),
    inspect: (k) => { calls.inspected.push(k); return Promise.resolve({ host: 'e.example.test', status: 200, title: 'eKey', scripts: [], hints: [] }); },
    alert: (owner, a) => { calls.alerts.push({ owner, ...a }); return Promise.resolve(); },
    now: () => new Date('2026-12-18T07:42:00Z'),
    log: () => {},
  };
  return { deps, calls };
}
const post = (b: unknown) => new Request('https://fn.test/entry-unlock', { method: 'POST', headers: { authorization: 'Bearer t' }, body: JSON.stringify(b) });
const press = (extra: Record<string, unknown> = {}) => post({ action: 'unlock', entry_key: 'front_door', request_id: RID, pin: '1234', ...extra });
const finishes = (c: ReturnType<typeof fake>['calls']) => c.rpc.filter(([f]) => f === 'entry_unlock_finish_v1').map(([, a]) => a);

Deno.test('a good press: gate, PIN, the key named by the gate, log finished, Lloyd alerted', async () => {
  const { deps, calls } = fake();
  const r = await handle(press(), deps);
  assertEquals(await r.json(), { ok: true, opened: true, code: 'opened' });
  assertEquals(calls.rpc.map(([f]) => f), ['entry_unlock_gate_v1', 'entry_unlock_finish_v1']);
  assertEquals(calls.rpc[0][1], { p_user_id: U, p_entry_key: 'front_door', p_request_id: RID });
  assertEquals(calls.secrets, ['88881234']);
  assertEquals(calls.unlocks, ['honey']);
  assertEquals(finishes(calls), [{ p_request_id: RID, p_result: 'opened', p_reason: 'opened' }]);
  assertEquals(calls.alerts, [{ owner: OWNER, title: 'Front door opened', body: 'Opened by Honey from the Staff app, 3:42 PM.' }]);
});

Deno.test('Marifel presses: the gate picks Lloyd\'s key and the alert names Marifel', async () => {
  const { deps, calls } = fake({ gate: { ok: true, key_name: 'lloyd', adapter: 'link', owner_user_id: OWNER, name: 'Marifel' } });
  await handle(press(), deps);
  assertEquals(calls.unlocks, ['lloyd']);
  assert(calls.alerts[0].body.startsWith('Opened by Marifel'));
});

Deno.test('signed out or not staff: refused before any database call (the button works only while signed in, at any hour)', async () => {
  for (const auth of ['none', 'denied'] as const) {
    const { deps, calls } = fake({ auth });
    const r = await handle(press(), deps);
    assertEquals(r.status, auth === 'none' ? 401 : 403);
    assertEquals(calls.rpc.length + calls.secrets.length + calls.unlocks.length, 0);
  }
});

Deno.test('the gate refuses: no PIN check, no unlock, no alert, the reason is passed on', async () => {
  for (const reason of ['paused', 'no_grant', 'not_allowed', 'locked', 'too_soon', 'too_many', 'duplicate']) {
    const { deps, calls } = fake({ gate: { ok: false, reason } });
    const r = await handle(press(), deps);
    assertEquals(r.status, 200);
    assertEquals(await r.json(), { ok: false, error: reason });
    assertEquals(calls.secrets.length + calls.unlocks.length + calls.alerts.length, 0);
  }
});

Deno.test('wrong PIN: logged, tries left, and the third locks and alerts', async () => {
  let f = fake({ secret: 'wrong', wrong: 1 });
  assertEquals(await (await handle(press(), f.deps)).json(), { ok: false, error: 'wrong_pin', tries_left: 2 });
  assertEquals(finishes(f.calls)[0].p_result, 'wrong_pin');
  assertEquals(f.calls.unlocks.length + f.calls.alerts.length, 0);
  f = fake({ secret: 'wrong', wrong: 3 });
  assertEquals(await (await handle(press(), f.deps)).json(), { ok: false, error: 'locked', tries_left: 0 });
  assertEquals(f.calls.alerts[0].title, 'Front door locked for 15 min');
  assertEquals(f.calls.unlocks.length, 0);
});

Deno.test('a PIN account must send 4 digits; anything else is a wrong PIN without a sign-in attempt', async () => {
  const { deps, calls } = fake({ wrong: 1 });
  assertEquals((await (await handle(press({ pin: '12a4' }), deps)).json()).error, 'wrong_pin');
  assertEquals(calls.secrets.length, 0);
  assertEquals(secretFor('lloyd@example.test', 'long password'), 'long password');
  assertEquals(secretFor('h@staff.cascade.invalid', '12345'), null);
  assertEquals(secretFor('h@staff.cascade.invalid', 1234), null);
});

Deno.test('PIN check unavailable: logged not opened, nothing unlocked', async () => {
  const { deps, calls } = fake({ secret: 'error' });
  assertEquals((await (await handle(press(), deps)).json()).error, 'pin_check_failed');
  assertEquals(finishes(calls), [{ p_request_id: RID, p_result: 'not_opened', p_reason: 'pin_check_failed' }]);
  assertEquals(calls.unlocks.length, 0);
});

Deno.test('key not set: no unlock call, logged no_key, Lloyd alerted', async () => {
  const { deps, calls } = fake({ ready: false });
  assertEquals((await (await handle(press(), deps)).json()).error, 'no_key');
  assertEquals(calls.unlocks.length, 0);
  assertEquals(finishes(calls)[0].p_result, 'no_key');
  assertEquals(calls.alerts.length, 1);
});

Deno.test('not opened (link recipe pending, or the adapter throws): logged, alerted, reported', async () => {
  let f = fake({ opened: false });
  assertEquals(await (await handle(press(), f.deps)).json(), { ok: true, opened: false, code: 'link_recipe_pending' });
  assertEquals(finishes(f.calls)[0], { p_request_id: RID, p_result: 'not_opened', p_reason: 'link_recipe_pending' });
  assertEquals(f.calls.alerts[0].title, 'Front door not opened');
  f = fake({ adapterThrows: true });
  assertEquals((await (await handle(press(), f.deps)).json()).code, 'adapter_failed');
});

Deno.test('the adapter kind comes from the gate (settings), never from the phone', async () => {
  const { deps, calls } = fake({ gate: { ok: true, key_name: 'honey', adapter: 'ttlock_api', owner_user_id: OWNER, name: 'Honey' } });
  await handle(press({ adapter: 'link' }), deps);
  assertEquals(calls.adapterKinds, ['ttlock_api']);
});

Deno.test('bad requests are refused before the gate', async () => {
  for (const b of [{ action: 'unlock', entry_key: 'front_door', request_id: 'nope', pin: '1' }, { action: 'unlock', entry_key: 'Front Door', request_id: RID }, { action: 'open' }]) {
    const { deps, calls } = fake();
    assertEquals((await handle(post(b), deps)).status, 400);
    assertEquals(calls.rpc.length, 0);
  }
});

Deno.test('mine: buttons only, no key names', async () => {
  const { deps } = fake();
  const j = await (await handle(post({ action: 'mine' }), deps)).json();
  assertEquals(j, { ok: true, buttons: [{ entry_key: 'front_door', label: 'Cascade front door' }], owner: false, paused: false });
});

Deno.test('overview: owner only, with key status (Set / host) but never a link', async () => {
  let f = fake({ overview: { ok: false, reason: 'not_owner' } });
  assertEquals(await (await handle(post({ action: 'overview' }), f.deps)).json(), { ok: false, error: 'not_owner' });
  f = fake();
  const j = await (await handle(post({ action: 'overview' }), f.deps)).json();
  assertEquals(j.keys.lloyd, { set: true, host: 'e.example.test' });
});

Deno.test('pause needs no PIN; resume needs the PIN', async () => {
  let f = fake();
  assertEquals(await (await handle(post({ action: 'pause' }), f.deps)).json(), { ok: true, paused: true });
  assertEquals(f.calls.secrets.length, 0);
  f = fake({ secret: 'wrong' });
  assertEquals((await (await handle(post({ action: 'resume', pin: '0000' }), f.deps)).json()).error, 'wrong_pin');
  assert(!f.calls.rpc.some(([fn]) => fn === 'entry_set_paused_v1'));
  f = fake({ paused: { ok: false, reason: 'not_owner' } });
  assertEquals(await (await handle(post({ action: 'pause' }), f.deps)).json(), { ok: false, error: 'not_owner' });
});

Deno.test('inspect: owner first, then the PIN, then the page shape', async () => {
  let f = fake({ overview: { ok: false, reason: 'not_owner' } });
  assertEquals((await (await handle(post({ action: 'inspect', key: 'lloyd', pin: '1' }), f.deps)).json()).error, 'not_owner');
  assertEquals(f.calls.secrets.length + f.calls.inspected.length, 0);
  f = fake({ secret: 'wrong' });
  assertEquals((await (await handle(post({ action: 'inspect', key: 'lloyd', pin: '1' }), f.deps)).json()).error, 'wrong_pin');
  assertEquals(f.calls.inspected.length, 0);
  f = fake();
  assertEquals((await (await handle(post({ action: 'inspect', key: 'lloyd', pin: '1234' }), f.deps)).json()).page.host, 'e.example.test');
  assertEquals((await handle(post({ action: 'inspect', key: 'marifel', pin: '1234' }), f.deps)).status, 400);
});

Deno.test('Manila time on the alert', () => {
  assertEquals(manilaTime(new Date('2026-12-18T16:05:00Z')), '12:05 AM');
});
