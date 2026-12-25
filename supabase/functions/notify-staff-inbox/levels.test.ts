// staff_alerts_20270207: what steps aside while the staff-alerts job runs, and that nothing does when it does not.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { type InboxDeps, type InboxEvent, runInbox, type Sub } from './inbox.ts';
import { takenOver } from './levels.ts';
import { DOOR_CODE_REASONS } from './door-code.ts';
import { type DbLike, makeDeps } from './deps.ts';

const subs: Sub[] = [{ id: 's1', endpoint: 'https://fcm.googleapis.com/fcm/send/a', p256dh: 'p', auth: 'a' }];
const H = '3f2a9c1e-7b6d-4e0a-8c55-0d1e2f3a4b5c';
const NOW = Date.UTC(2026, 11, 26, 3, 0, 0);
function fake(live: boolean | undefined) {
  const calls: string[] = [];
  const d: InboxDeps = {
    nowMs: () => NOW, recipients: async () => subs, noticeRecipients: async () => { calls.push('all'); return subs; }, notice: async () => undefined,
    claim: async (k) => { calls.push(k); return true; }, deleteSub: async () => {}, touchSub: async () => {}, log: () => {},
    push: async () => { calls.push('push'); return { ok: true, status: 201, gone: false, transient: false }; },
    roleRecipients: async (_p, r) => { calls.push(r.join(',')); return subs; },
    ...(live === undefined ? {} : { alertsLive: async () => live }),
  };
  return { d, calls };
}
const door = (reason: string) => ({ kind: 'door_code', reason, n: 1, key: `${reason}:0123456789abcdef` }) as InboxEvent;
const handover: InboxEvent = { kind: 'handover', psid: '1', handoffId: H };

Deno.test('a handover is not pushed here while the job runs; it is when the job is off, stopped or not installed', async () => {
  const on = fake(true);
  assertEquals((await runInbox(handover, on.d)).skipped, 'do_now');
  assertEquals(on.calls, []);
  for (const live of [false, undefined]) { const f = fake(live); assertEquals((await runInbox(handover, f.d)).push.sent, 1); }
});

Deno.test('door codes: twelve reasons step aside, the ones only a person can answer stay', () => {
  assertEquals(DOOR_CODE_REASONS.filter((r) => takenOver(door(r))).length, 12);
  for (const r of ['booking_missing', 'window_hold', 'late_not_on_lock', 'checkout_recent_use', 'checkout_tight', 'lock_code_still_open', 'lock_code_unclear', 'lock_code_no_end', 'code_clash', 'test_failed', 'tick_error']) assert(!takenOver(door(r)), r);
});

Deno.test('danger and small wind signals step aside; floods, volcano, brownouts, a guest who wrote and a name to check do not', () => {
  const hz = (urgent: boolean, template: string) => ({ kind: 'hazard', noticeId: H, urgent, template, signal: null }) as InboxEvent;
  assert(takenOver(hz(true, 'tsunami_warning')) && takenOver(hz(false, 'storm_warning')));
  for (const e of [hz(false, 'flood_red'), hz(false, 'volcano_raised'), { kind: 'notice', noticeId: H }, { kind: 'guest_wrote', psid: '1', handoffId: null }, { kind: 'guide_name' }] as InboxEvent[]) assert(!takenOver(e), e.kind);
});

Deno.test('a guest wrote, a name to check: the admins while the job runs; everyone who took them when it is off, or when no admin phone takes them', async () => {
  const two: Sub[] = [{ ...subs[0], id: 'owner' }, { ...subs[0], id: 'admin' }], wrote: InboxEvent = { kind: 'guest_wrote', psid: '1', handoffId: null };
  const run = async (e: InboxEvent, live: boolean, admins: Sub[]) => { const f = fake(live), to: string[] = []; await runInbox(e, { ...f.d, recipients: async () => two, roleRecipients: async () => admins, push: async (s) => { to.push(s.id); return { ok: true, status: 201, gone: false, transient: false }; } }); return to.join(','); };
  assertEquals([await run(wrote, true, [two[1]]), await run({ kind: 'guide_name' } as InboxEvent, true, [two[1]]), await run(wrote, true, []), await run(wrote, false, [two[1]])], ['admin', 'admin', 'owner,admin', 'owner,admin']);
});

Deno.test('rain: one a day to cleaner, inspector and supplies while the job runs; as before when it does not', async () => {
  const rain: InboxEvent = { kind: 'rain', from: '2026-12-26T15:00', peakPct: 70, brownoutNoticeId: null };
  const on = fake(true); await runInbox(rain, on.d);
  assertEquals(on.calls, ['cleaner,inspector,supplies', 'rain-day:2026-12-26', 'push']);
  const off = fake(false); await runInbox(rain, off.d);
  assertEquals(off.calls, ['all', 'rain:2026-12-26:15', 'push']);
});

Deno.test('the database is asked with staff_alerts_live_v1; an error means not running', async () => {
  const names: string[] = [];
  const db = (r: unknown): DbLike => ({ rpc: (fn) => { names.push(fn); return Promise.resolve(r as { data: unknown; error: null }); }, from: () => ({}) });
  assertEquals(await makeDeps(db({ data: true, error: null }), null, () => NOW).alertsLive!(), true);
  assertEquals(await makeDeps(db({ data: null, error: { code: 'PGRST202' } }), null, () => NOW).alertsLive!(), false);
  assertEquals(names, ['staff_alerts_live_v1', 'staff_alerts_live_v1']);
});
