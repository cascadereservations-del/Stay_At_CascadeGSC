// entry-unlock logic: every path with fakes. No real link, key, PIN or network; the fake key values below are invented test strings.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { StaffAuthError } from '../_shared/staff-auth.ts';
import { type Deps, handle, manilaTime, secretFor } from './logic.ts';
import type { Adapter } from './adapters.ts';

const U = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', OWNER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', RID = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
type Opts = { auth?: 'ok' | 'none' | 'denied'; email?: string | null; secret?: 'ok' | 'wrong' | 'error'; gate?: Record<string, unknown>; wrong?: number;
  ready?: boolean; opened?: boolean; adapterThrows?: boolean; linkPage?: string; frameable?: boolean; overview?: Record<string, unknown>; paused?: Record<string, unknown>; setGrant?: Record<string, unknown>; setStaff?: Record<string, unknown> };

function fake(o: Opts = {}) {
  const calls: { rpc: [string, Record<string, unknown>][]; alerts: { owner: string | null; title: string; body: string }[]; secrets: string[]; unlocks: string[]; adapterKinds: string[]; inspected: string[]; logs: string[]; framed: string[] } =
    { rpc: [], alerts: [], secrets: [], unlocks: [], adapterKinds: [], inspected: [], logs: [], framed: [] };
  const adapter: Adapter = {
    ready: () => o.ready ?? true,
    unlock: (k) => { calls.unlocks.push(k); if (o.adapterThrows) throw new Error('x'); if (o.linkPage !== undefined) return Promise.resolve({ opened: false, code: 'link_page', url: o.linkPage }); return Promise.resolve({ opened: o.opened ?? true, code: (o.opened ?? true) ? 'opened' : 'not_opened' }); },
  };
  const deps: Deps = {
    authorize: () => o.auth === 'none' ? Promise.reject(new StaffAuthError(401, 'invalid_or_expired_session')) : o.auth === 'denied' ? Promise.reject(new StaffAuthError(403, 'staff_access_denied')) : Promise.resolve({ userId: U }),
    emailOf: () => Promise.resolve(o.email === undefined ? 'staff1@staff.cascade.invalid' : o.email),
    checkSecret: (_e, s) => { calls.secrets.push(s); return Promise.resolve(o.secret ?? 'ok'); },
    rpc: (fn, args) => {
      calls.rpc.push([fn, args]);
      if (fn === 'entry_my_buttons_v1') return Promise.resolve({ data: { buttons: [{ entry_key: 'front_door', label: 'Cascade front door' }], owner: false, paused: false, owner_name: 'Zz Owner' }, error: null });
      if (fn === 'entry_unlock_gate_v1') return Promise.resolve({ data: o.gate ?? { ok: true, key_name: 'key_b', adapter: 'link', owner_user_id: OWNER, name: 'Staff One' }, error: null });
      if (fn === 'entry_unlock_finish_v1') return Promise.resolve({ data: { ok: true, wrong_15m: o.wrong ?? 0 }, error: null });
      if (fn === 'entry_owner_overview_v1') return Promise.resolve({ data: o.overview ?? { ok: true, paused: false, adapter: 'link', grants: [], log: [], door: { entry_key: 'front_door', label: 'Cascade front door' } }, error: null });
      if (fn === 'entry_set_paused_v1') return Promise.resolve({ data: o.paused ?? { ok: true }, error: null });
      if (fn === 'entry_set_staff_v1') return Promise.resolve({ data: o.setStaff ?? { ok: true, staff_on: args.p_on }, error: null });
      if (fn === 'entry_set_grant_v1') return Promise.resolve({ data: o.setGrant ?? { ok: true, key_name: args.p_key_name ?? null }, error: null });
      return Promise.resolve({ data: null, error: 'x' });
    },
    adapter: (k) => { calls.adapterKinds.push(k); return adapter; },
    keyNames: () => ['key_a', 'key_b'],
    secrets: () => ({ links: [{ key: 'key_a', set: true, host: 'e.example.test' }, { key: 'key_b', set: false, host: null }], api: { set: false } }),
    inspect: (k) => { calls.inspected.push(k); return Promise.resolve({ host: 'e.example.test', status: 200, title: 'eKey', scripts: [], hints: [] }); },
    frameable: (l) => { calls.framed.push(l); return Promise.resolve(o.frameable ?? false); },
    alert: (owner, a) => { calls.alerts.push({ owner, ...a }); return Promise.resolve(); },
    now: () => new Date('2026-12-18T07:42:00Z'),
    log: (l) => { calls.logs.push(l); },
  };
  return { deps, calls };
}
const post = (b: unknown) => new Request('https://fn.test/entry-unlock', { method: 'POST', headers: { authorization: 'Bearer t' }, body: JSON.stringify(b) });
const press = (extra: Record<string, unknown> = {}) => post({ action: 'unlock', entry_key: 'front_door', request_id: RID, pin: '1234', ...extra });
const finishes = (c: ReturnType<typeof fake>['calls']) => c.rpc.filter(([f]) => f === 'entry_unlock_finish_v1').map(([, a]) => a);

Deno.test('a good press: gate, PIN, the key named by the gate, log finished, the owner alerted', async () => {
  const { deps, calls } = fake();
  const r = await handle(press(), deps);
  assertEquals(await r.json(), { ok: true, opened: true, code: 'opened' });
  assertEquals(calls.rpc.map(([f]) => f), ['entry_unlock_gate_v1', 'entry_unlock_finish_v1']);
  assertEquals(calls.rpc[0][1], { p_user_id: U, p_entry_key: 'front_door', p_request_id: RID });
  assertEquals(calls.secrets, ['88881234']);
  assertEquals(calls.unlocks, ['key_b']);
  assertEquals(finishes(calls), [{ p_request_id: RID, p_result: 'opened', p_reason: 'opened' }]);
  assertEquals(calls.alerts, [{ owner: OWNER, title: 'Front door opened', body: 'Opened by Staff One from the Staff app, 3:42 PM.' }]);
});

Deno.test('a shared key: the gate picks the key and the alert names who pressed', async () => {
  const { deps, calls } = fake({ gate: { ok: true, key_name: 'key_a', adapter: 'link', owner_user_id: OWNER, name: 'Staff Two' } });
  await handle(press(), deps);
  assertEquals(calls.unlocks, ['key_a']);
  assert(calls.alerts[0].body.startsWith('Opened by Staff Two'));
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
  assertEquals(secretFor('owner@example.test', 'long password'), 'long password');
  assertEquals(secretFor('h@staff.cascade.invalid', '12345'), null);
  assertEquals(secretFor('h@staff.cascade.invalid', 1234), null);
});

Deno.test('PIN check unavailable: logged not opened, nothing unlocked', async () => {
  const { deps, calls } = fake({ secret: 'error' });
  assertEquals((await (await handle(press(), deps)).json()).error, 'pin_check_failed');
  assertEquals(finishes(calls), [{ p_request_id: RID, p_result: 'not_opened', p_reason: 'pin_check_failed' }]);
  assertEquals(calls.unlocks.length, 0);
});

Deno.test('key not set: no unlock call, logged no_key, the owner alerted', async () => {
  const { deps, calls } = fake({ ready: false });
  assertEquals((await (await handle(press(), deps)).json()).error, 'no_key');
  assertEquals(calls.unlocks.length, 0);
  assertEquals(finishes(calls)[0].p_result, 'no_key');
  assertEquals(calls.alerts.length, 1);
});

Deno.test('not opened (the adapter says no, or throws): logged, alerted, reported', async () => {
  let f = fake({ opened: false });
  assertEquals(await (await handle(press(), f.deps)).json(), { ok: true, opened: false, code: 'not_opened' });
  assertEquals(finishes(f.calls)[0], { p_request_id: RID, p_result: 'not_opened', p_reason: 'not_opened' });
  assertEquals(f.calls.alerts[0].title, 'Front door not opened');
  f = fake({ adapterThrows: true });
  assertEquals((await (await handle(press(), f.deps)).json()).code, 'adapter_failed');
});

Deno.test('the adapter kind comes from the gate (settings), never from the phone', async () => {
  const { deps, calls } = fake({ gate: { ok: true, key_name: 'key_b', adapter: 'ttlock_api', owner_user_id: OWNER, name: 'Staff One' } });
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

Deno.test('mine: buttons and who gets the heads-up, no key names', async () => {
  const { deps } = fake();
  const j = await (await handle(post({ action: 'mine' }), deps)).json();
  assertEquals(j, { ok: true, buttons: [{ entry_key: 'front_door', label: 'Cascade front door' }], owner: false, paused: false, owner_name: 'Zz Owner', staff_on: true, can_switch: false });
  assert(!JSON.stringify(j).includes('key_'));
});

Deno.test('overview: owner only, with key status (Set / host) but never a link', async () => {
  let f = fake({ overview: { ok: false, reason: 'not_owner' } });
  assertEquals(await (await handle(post({ action: 'overview' }), f.deps)).json(), { ok: false, error: 'not_owner' });
  f = fake();
  const j = await (await handle(post({ action: 'overview' }), f.deps)).json();
  assertEquals(j.keys.links[0], { key: 'key_a', set: true, host: 'e.example.test' });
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
  assertEquals((await (await handle(post({ action: 'inspect', key: 'key_a', pin: '1' }), f.deps)).json()).error, 'not_owner');
  assertEquals(f.calls.secrets.length + f.calls.inspected.length, 0);
  f = fake({ secret: 'wrong' });
  assertEquals((await (await handle(post({ action: 'inspect', key: 'key_a', pin: '1' }), f.deps)).json()).error, 'wrong_pin');
  assertEquals(f.calls.inspected.length, 0);
  f = fake();
  assertEquals((await (await handle(post({ action: 'inspect', key: 'key_a', pin: '1234' }), f.deps)).json()).page.host, 'e.example.test');
  assertEquals((await handle(post({ action: 'inspect', key: 'key_z', pin: '1234' }), f.deps)).status, 400);
});

Deno.test('Manila time on the alert', () => {
  assertEquals(manilaTime(new Date('2026-12-18T16:05:00Z')), '12:05 AM');
});

const T = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
Deno.test('grant: owner, then the PIN, then the key goes to that registered account on the active door', async () => {
  let f = fake({ overview: { ok: false, reason: 'not_owner' } });
  assertEquals((await (await handle(post({ action: 'grant', user_id: T, key: 'key_a', pin: '1234' }), f.deps)).json()).error, 'not_owner');
  assertEquals(f.calls.secrets.length, 0);
  f = fake({ secret: 'wrong' });
  assertEquals((await (await handle(post({ action: 'grant', user_id: T, key: 'key_a', pin: '0000' }), f.deps)).json()).error, 'wrong_pin');
  assert(!f.calls.rpc.some(([fn]) => fn === 'entry_set_grant_v1'));
  f = fake();
  assertEquals(await (await handle(post({ action: 'grant', user_id: T.toUpperCase(), key: 'key_a', pin: '1234' }), f.deps)).json(), { ok: true, user_id: T, key: 'key_a' });
  assertEquals(f.calls.rpc.find(([fn]) => fn === 'entry_set_grant_v1')![1], { p_actor: U, p_user_id: T, p_entry_key: 'front_door', p_key_name: 'key_a' });
  f = fake();
  assertEquals(await (await handle(post({ action: 'grant', user_id: T, key: null, pin: '1234' }), f.deps)).json(), { ok: true, user_id: T, key: null });
});

Deno.test('grant: refused for an unknown key, a bad account id, no door, or a refusal from the database', async () => {
  for (const b of [{ user_id: T, key: 'key_z' }, { user_id: 'nope', key: 'key_a' }, { user_id: T, key: 'Key A' }, { user_id: T }]) {
    const f = fake();
    assertEquals((await handle(post({ action: 'grant', pin: '1234', ...b }), f.deps)).status, 400);
    assertEquals(f.calls.rpc.length, 0);
  }
  let f = fake({ overview: { ok: true, door: null } });
  assertEquals((await (await handle(post({ action: 'grant', user_id: T, key: 'key_a', pin: '1234' }), f.deps)).json()).error, 'no_door');
  f = fake({ setGrant: { ok: false, reason: 'not_allowed' } });
  assertEquals((await (await handle(post({ action: 'grant', user_id: T, key: 'key_a', pin: '1234' }), f.deps)).json()).error, 'not_allowed');
});

Deno.test('staff switch: off with no PIN, on only with the PIN, refused for non-managers', async () => {
  let f = fake();
  assertEquals(await (await handle(post({ action: 'staff', on: false }), f.deps)).json(), { ok: true, staff_on: false });
  assertEquals(f.calls.secrets.length, 0);
  assertEquals(f.calls.rpc.find(([fn]) => fn === 'entry_set_staff_v1')![1], { p_actor: U, p_on: false });
  f = fake({ secret: 'wrong' });
  assertEquals((await (await handle(post({ action: 'staff', on: true, pin: '0000' }), f.deps)).json()).error, 'wrong_pin');
  assert(!f.calls.rpc.some(([fn]) => fn === 'entry_set_staff_v1'));
  f = fake();
  assertEquals(await (await handle(post({ action: 'staff', on: true, pin: '1234' }), f.deps)).json(), { ok: true, staff_on: true });
  f = fake({ setStaff: { ok: false, reason: 'not_manager' } });
  assertEquals((await (await handle(post({ action: 'staff', on: false }), f.deps)).json()).error, 'not_manager');
  assertEquals((await handle(post({ action: 'staff', on: 'yes' }), f.deps)).status, 400);
});

const FAKE_PAGE = 'https://e.example.test/ekey/web/FAKEPAGE9876?k=zz';
Deno.test('link page: after gate and PIN the key page goes to this phone only; log and alert carry no link', async () => {
  const { deps, calls } = fake({ linkPage: FAKE_PAGE });
  const r = await handle(press(), deps);
  assertEquals(await r.json(), { ok: true, opened: false, code: 'link_page', open_url: FAKE_PAGE, in_app: false });
  assertEquals(calls.secrets, ['88881234']);
  assertEquals(finishes(calls), [{ p_request_id: RID, p_result: 'opened', p_reason: 'link_page' }]);
  assertEquals(calls.alerts, [{ owner: OWNER, title: 'Front door page opened', body: 'Staff One opened the door page from the Staff app, 3:42 PM.' }]);
  const everything = JSON.stringify([calls.rpc, calls.alerts, calls.logs]);
  assert(!everything.includes('FAKEPAGE') && !everything.includes('example.test/ekey'), 'the link is never logged, stored or alerted');
});

Deno.test('link page: no link without the PIN, the gate (staff switch off, no key) or a sound https link', async () => {
  let f = fake({ linkPage: FAKE_PAGE, secret: 'wrong' });
  let j = await (await handle(press(), f.deps)).json();
  assertEquals(j.open_url, undefined); assertEquals(j.error, 'wrong_pin'); assertEquals(f.calls.unlocks, []);
  f = fake({ linkPage: FAKE_PAGE, gate: { ok: false, reason: 'staff_off' } });
  j = await (await handle(press(), f.deps)).json();
  assertEquals(j, { ok: false, error: 'staff_off' }); assertEquals(f.calls.unlocks, []); assertEquals(f.calls.secrets, []);
  f = fake({ linkPage: FAKE_PAGE, ready: false });
  j = await (await handle(press(), f.deps)).json();
  assertEquals(j, { ok: false, error: 'no_key' }); assertEquals(f.calls.unlocks, []);
  f = fake({ linkPage: 'http://e.example.test/plain' });
  j = await (await handle(press(), f.deps)).json();
  assertEquals(j, { ok: true, opened: false, code: 'key_not_a_link' });
  assertEquals(finishes(f.calls)[0], { p_request_id: RID, p_result: 'not_opened', p_reason: 'key_not_a_link' });
});

Deno.test('link page: in_app comes from the host check; a failing check means the browser', async () => {
  let f = fake({ linkPage: FAKE_PAGE, frameable: true });
  assertEquals((await (await handle(press(), f.deps)).json()).in_app, true);
  assertEquals(f.calls.framed, [FAKE_PAGE]);
  f = fake({ linkPage: FAKE_PAGE });
  f.deps.frameable = () => Promise.reject(new Error('x'));
  assertEquals((await (await handle(press(), f.deps)).json()).in_app, false);
});
