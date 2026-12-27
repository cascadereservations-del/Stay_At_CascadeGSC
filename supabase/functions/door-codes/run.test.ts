// door-codes pass with fakes: the switches, the order of lock work, what goes back to the database, tests and alerts. Invented values only.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { type Deps, type Job, nudgeKey, type Report, runDoorCodes, seenAt, type Tick } from './run.ts';
import type { Connected, LockAnswer, LockEntry, LockInfo, LockPasscode, TTLock } from './ttlock.ts';
import { idsKey, onLockMatch } from './run.ts';

const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', C = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const T0 = Date.UTC(2027, 0, 5, 6, 0, 0), DAY = T0; // 14:00 Manila
// Manila is UTC+8. A stay 5-8 Jan: its code works 4 Jan 00:00 to 8 Jan 12:00 noon (its own check-out, not a day after).
const MNL = (d: number, h: number) => Date.UTC(2027, 0, d, h - 8, 0, 0);
const add: Job = { id: A, op: 'add', code: '4821', name: 'Za 5-8 Jan 3F2A', start_ms: MNL(4, 0), end_ms: MNL(8, 12), pwd_id: null };
const change: Job = { id: B, op: 'change', code: null, name: 'Zb 9-11 Jan 77AB', start_ms: T0, end_ms: T0 + 1, pwd_id: 901 };
const del: Job = { id: C, op: 'delete', code: null, name: 'Zc', start_ms: T0, end_ms: T0 + 1, pwd_id: 902 };

type FakeOpts = {
  connect?: Connected; answers?: Partial<Record<'add' | 'change' | 'remove', LockAnswer>>; records?: unknown; reportNudges?: Tick['nudges']; notifyOk?: boolean;
  info?: LockInfo; gateway?: boolean | null; entry?: LockEntry | null; recordsFail?: boolean; passcodes?: LockPasscode[] | null; now?: number; arrival?: boolean | 'fails';
};
function fake(tick: Partial<Tick> | null, o: FakeOpts = {}) {
  const lockCalls: string[] = [], reads: string[] = [], reports: Report[] = [], pushes: { reason: string; n: number; key: string }[] = [], pushLocks: boolean[] = [], windows: string[] = [];
  let connects = 0; let lists = 0;
  const lock: TTLock = {
    passcodes: async () => { lists++; return o.passcodes === undefined ? [] : o.passcodes; },
    add: async (code, name, s, e) => { lockCalls.push(`add ${code} ${name}`); windows.push(`add ${s} ${e}`); return o.answers?.add ?? { ok: true, pwdId: 777 }; },
    change: async (id, _n, s, e) => { lockCalls.push(`change ${id}`); windows.push(`change ${id} ${s} ${e}`); return o.answers?.change ?? { ok: true, pwdId: null }; },
    remove: async (id) => { lockCalls.push(`delete ${id}`); return o.answers?.remove ?? { ok: true, pwdId: null }; },
    records: async (since) => { lockCalls.push(`records ${since}`); return o.recordsFail ? null : (o.records ?? []) as never; },
    info: o.info ?? { battery: 40, hasGateway: true },
    gatewayOnline: async () => { reads.push('gateway'); return o.gateway === undefined ? true : o.gateway; },
    lastEntry: async () => { reads.push('entry'); return o.entry === undefined ? { at: T0 - 3_600_000, type: 'passcode' } : o.entry; },
  };
  const deps: Deps = {
    tick: async () => tick === null ? null : { ok: true, enabled: true, lock_writes: true, jobs: [], tests: [], nudges: [], ...tick },
    report: async (r) => { reports.push(r); return { nudges: r.nudges_sent ? [] : (o.reportNudges ?? []) }; },
    connect: async () => { connects++; return o.connect ?? { ok: true, lock }; },
    notify: async (reason, n, key, lockWrites) => { pushes.push({ reason, n, key }); pushLocks.push(lockWrites); return o.notifyOk ?? true; },
    nowMs: () => o.now ?? DAY, arrivalToday: async () => { if (o.arrival === 'fails') throw new Error('x'); return o.arrival ?? false; },
    log: () => {},
  };
  return { deps, lockCalls, reads, reports, pushes, pushLocks, windows, connects: () => connects, lists: () => lists };
}
const GOOD = { ok: true, battery: 40, gateway_online: true, entry_read: true, last_entry_at_ms: T0 - 3_600_000, last_entry_type: 'passcode' };

Deno.test('lock_writes false: a Test of a code on the lock reads the records only (read-only), nothing is written', async () => {
  const f = fake({ lock_writes: false, jobs: [add, change, del], tests: [{ id: A, code: '4821', since_ms: T0, expired: false }] },
    { records: [{ type: 4, success: true, code: '4821', lockDate: T0 + 30_000 }] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, [`records ${T0}`]);
  assertEquals(f.reports[0].tests, [{ id: A, seen: true, at_ms: T0 + 30_000 }]);
  assertEquals([out.jobs, out.done, out.failed, out.tests, out.tested], [0, 0, 0, 1, 1]);
});

Deno.test('lock_writes false: no code reaches the lock, even with work in the list; only the read-only state reads run', async () => {
  const f = fake({ lock_writes: false, jobs: [add, change, del] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.connects(), 1);
  assertEquals(f.lockCalls, []);
  assertEquals(f.reads, ['gateway', 'entry']);
  assertEquals(f.reports, [{ status: GOOD }]);
  assertEquals(out, { ok: true, lock_writes: false, jobs: 0, done: 0, failed: 0, tests: 0, tested: 0, alerts: 0, alerts_sent: 0, connected: true, battery: 40 });
});

Deno.test('the feature switched off: the pass stops after the database says so', async () => {
  const f = fake({ enabled: false, jobs: [add] });
  assertEquals((await runDoorCodes(f.deps)).skipped, 'off');
  assertEquals(f.connects(), 0);
});

Deno.test('no work: one sign-in for the lock state, nothing written', async () => {
  const f = fake({});
  assertEquals((await runDoorCodes(f.deps)).ok, true);
  assertEquals(f.connects(), 1);
  assertEquals(f.lockCalls, []);
  assertEquals(f.reports, [{ status: GOOD }]);
});

Deno.test('safeguards: adds and changes go on the lock before any delete (a guest is never left without a code); every answer goes back', async () => {
  const f = fake({ jobs: [del, add, change] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['add 4821 Za 5-8 Jan 3F2A', 'change 901', 'delete 902']);
  assertEquals(f.reports[0].lock, [
    { id: A, op: 'add', ok: true, pwd_id: 777 },
    { id: B, op: 'change', ok: true, pwd_id: null },
    { id: C, op: 'delete', ok: true, pwd_id: null },
  ]);
  assertEquals([out.jobs, out.done, out.failed], [3, 3, 0]);
  assert(!JSON.stringify(out).includes('4821'), 'the answer carries no code');
});

Deno.test('the window goes to TTLock exactly as the database gives it: the code ends at check-out; an agreed late check-out moves only the end', async () => {
  const late: Job = { ...change, start_ms: MNL(8, 12), end_ms: MNL(11, 14) }; // the next stay: from the earlier guest's check-out to its own 2 PM late check-out
  const f = fake({ jobs: [add, late] });
  await runDoorCodes(f.deps);
  assertEquals(f.windows, [`add ${MNL(4, 0)} ${MNL(8, 12)}`, `change 901 ${MNL(8, 12)} ${MNL(11, 14)}`]);
  assertEquals(add.end_ms, late.start_ms, 'back to back: one code ends where the next starts, never overlapping');
});

Deno.test('a malformed job is never sent: an add without digits, a change or delete without a TTLock id', async () => {
  const f = fake({ jobs: [{ ...add, code: null }, { ...change, pwd_id: null }, { ...del, pwd_id: null }, { ...add, op: 'unlock' as never }] });
  await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, []);
  assertEquals(f.reports, [{ status: GOOD }]);
});

Deno.test('TTLock refuses: the error goes back and the admins are alerted once per reason', async () => {
  const f = fake({ jobs: [add] }, { answers: { add: { ok: false, errcode: -3007, errmsg: 'Passcode # already exists' } }, reportNudges: [{ reason: 'code_clash', ref: B, stay_uid: 'zz-x' }] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.reports[0].lock, [{ id: A, op: 'add', ok: false, errcode: -3007, errmsg: 'Passcode # already exists' }]);
  assertEquals(f.pushes, [{ reason: 'code_clash', n: 1, key: await nudgeKey('code_clash', [B]) }]);
  assertEquals(f.reports[1], { nudges_sent: [{ reason: 'code_clash', ref: B }] });
  assertEquals([out.failed, out.alerts, out.alerts_sent], [1, 1, 1]);
});

Deno.test('sign-in fails: every job goes back as failed, no lock call', async () => {
  const f = fake({ jobs: [add, del] }, { connect: { ok: false, step: 'sign_in', errcode: 10003, errmsg: 'invalid account' } });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, []);
  assertEquals(f.reports[0].lock?.map((r) => [r.op, r.ok, r.errcode, r.errmsg]), [['add', false, 10003, 'Sign-in failed: invalid account'], ['delete', false, 10003, 'Sign-in failed: invalid account']]);
  assertEquals([out.failed, out.sign_in, out.connected], [2, 'sign_in', false]);
  assertEquals(f.reports[0].status, { ok: false, step: 'sign_in', errcode: 10003 });
});

Deno.test('tests: a passcode record of this code after the tap is seen; none after 5 minutes is reported as not seen', async () => {
  const f = fake({ tests: [{ id: A, code: '4821', since_ms: T0, expired: false }, { id: B, code: '7392', since_ms: T0 - 400_000, expired: true }, { id: C, code: '5937', since_ms: T0, expired: false }] }, {
    records: [
      { type: 4, success: true, code: '4821', lockDate: T0 + 30_000 },
      { type: 4, success: false, code: '5937', lockDate: T0 + 30_000 }, // a wrong try is not a test
      { type: 7, success: true, code: '7392', lockDate: T0 },           // a key card is not this code
    ],
  });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, [`records ${T0 - 400_000}`]);
  assertEquals(f.reports[0].tests, [{ id: A, seen: true, at_ms: T0 + 30_000 }, { id: B, seen: false }]);
  assertEquals(out.tested, 1);
});

Deno.test('sign-in fails past the 5 minutes: an expired test goes back as not seen (test_failed and its alert still happen); a fresh one waits', async () => {
  const f = fake({ tests: [{ id: A, code: '4821', since_ms: T0, expired: false }, { id: B, code: '7392', since_ms: T0 - 400_000, expired: true }] },
    { connect: { ok: false, step: 'sign_in', errcode: null, errmsg: null } });
  await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, []);
  assertEquals(f.reports[0].tests, [{ id: B, seen: false }]);
});

Deno.test('the records read fails past the 5 minutes: the expired test goes back as not seen', async () => {
  const f = fake({ tests: [{ id: A, code: '4821', since_ms: T0, expired: false }, { id: B, code: '7392', since_ms: T0 - 400_000, expired: true }] }, { recordsFail: true });
  await runDoorCodes(f.deps);
  assertEquals(f.reports[0].tests, [{ id: B, seen: false }]);
});

Deno.test('TTLock call budget: the gateway list and the records for the last entry only when the database says they are due', async () => {
  const f = fake({ reads: { gateway: false, entry: false } });
  await runDoorCodes(f.deps);
  assertEquals(f.connects(), 1);
  assertEquals(f.reads, []);
  assertEquals(f.reports, [{ status: { ok: true, battery: 40 } }]); // no gateway_online key: the database keeps the last answer
  const g = fake({ reads: { gateway: true, entry: false } }, { gateway: false });
  const out = await runDoorCodes(g.deps);
  assertEquals(g.reads, ['gateway']);
  assertEquals(g.reports[0].status, { ok: true, battery: 40, gateway_online: false });
  assertEquals(out.connected, false);
  const h = fake({ reads: { gateway: false, entry: true } }, { entry: null });
  await runDoorCodes(h.deps);
  assertEquals(h.reads, ['entry']);
  assertEquals(h.reports[0].status, { ok: true, battery: 40, entry_read: true, last_entry_at_ms: null, last_entry_type: null });
});

Deno.test('TTLock calls a month stay well under 30,000: sign-in + lock list every 5 minutes, gateway and records hourly', () => {
  const runs = 288 * 31, base = runs * 2 + 24 * 31 * 2, gatewayDownAllMonth = runs * 2 + 4 * 24 * 31 + 24 * 31;
  assertEquals(base, 19_344);
  assert(gatewayDownAllMonth < 22_000 && gatewayDownAllMonth + 200 < 30_000);
});

Deno.test('seenAt: an entry well before the tap does not count', () => {
  assertEquals(seenAt({ id: A, code: '4821', since_ms: T0, expired: false }, [{ type: 4, success: true, code: '4821', lockDate: T0 - 120_000 }]), null);
  assertEquals(seenAt({ id: A, code: '4821', since_ms: T0, expired: false }, [{ type: 4, success: true, code: '4821', lockDate: T0 - 30_000 }]), T0 - 30_000);
});

Deno.test('alerts: one push per reason with the count; a push that fails is not marked sent', async () => {
  const nudges = [{ reason: 'airbnb_no_code', ref: 'zz-b', stay_uid: 'zz-b' }, { reason: 'airbnb_no_code', ref: 'zz-c', stay_uid: 'zz-c' }, { reason: 'not_sent_today', ref: 'zz-a', stay_uid: 'zz-a' }];
  const f = fake({ nudges });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.pushes.map((p) => [p.reason, p.n]), [['airbnb_no_code', 2], ['not_sent_today', 1]]);
  assertEquals(f.reports, [{ status: GOOD }, { nudges_sent: [{ reason: 'airbnb_no_code', ref: 'zz-b' }, { reason: 'airbnb_no_code', ref: 'zz-c' }, { reason: 'not_sent_today', ref: 'zz-a' }] }]);
  assertEquals(out.alerts_sent, 3);
  const g = fake({ nudges }, { notifyOk: false });
  assertEquals((await runDoorCodes(g.deps)).alerts_sent, 0);
  assertEquals(g.reports, [{ status: GOOD }]);
});

Deno.test('nudgeKey: the same alerts give the same key in any order', async () => {
  assertEquals(await nudgeKey('x', ['b', 'a']), await nudgeKey('x', ['a', 'b']));
  assert((await nudgeKey('x', ['a'])).startsWith('x:'));
  assert(await nudgeKey('x', ['a']) !== await nudgeKey('x', ['b']));
});

Deno.test('the database read fails: nothing else happens', async () => {
  const f = fake(null);
  assertEquals((await runDoorCodes(f.deps)).reason, 'tick_failed');
  assertEquals(f.connects(), 0);
});

// The check-in start (owner, 24 Dec): the code is added ahead starting at the check-in time; unit ready, Allow check-in now and a test before check-in day
// each come as ONE change job with the new start from the database, and this pass sends exactly that, once.
Deno.test('unit ready moves the start earlier: one keyboardPwd/change with the start the database gave, nothing else', async () => {
  const ready: Job = { id: A, op: 'change', code: null, name: 'Za 5-8 Jan 3F2A', start_ms: MNL(5, 11), end_ms: MNL(8, 12), pwd_id: 901 };
  const f = fake({ jobs: [ready] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['change 901']);
  assertEquals(f.windows, [`change 901 ${MNL(5, 11)} ${MNL(8, 12)}`]);
  assertEquals(f.reports[0].lock, [{ id: A, op: 'change', ok: true, pwd_id: null }]);
  assertEquals([out.jobs, out.done, out.failed], [1, 1, 0]);
});

Deno.test('a test before check-in day: the start moves to now (one change), then back to check-in day 00:00 (a second change); two calls in all', async () => {
  const open: Job = { id: A, op: 'change', code: null, name: 'Za 5-8 Jan 3F2A', start_ms: MNL(4, 15), end_ms: MNL(8, 12), pwd_id: 901 };
  const back: Job = { ...open, start_ms: MNL(5, 0) };
  const f1 = fake({ jobs: [open] }), f2 = fake({ jobs: [back], tests: [] });
  await runDoorCodes(f1.deps); await runDoorCodes(f2.deps);
  assertEquals([...f1.windows, ...f2.windows], [`change 901 ${MNL(4, 15)} ${MNL(8, 12)}`, `change 901 ${MNL(5, 0)} ${MNL(8, 12)}`]);
  assertEquals([...f1.lockCalls, ...f2.lockCalls].filter((x) => x.startsWith('change')).length, 2);
});

Deno.test('the lock offline at the ready press: the change fails and goes back as failed; the code already on the lock still opens at check-in time', async () => {
  const ready: Job = { id: A, op: 'change', code: null, name: 'Za 5-8 Jan 3F2A', start_ms: MNL(5, 11), end_ms: MNL(8, 12), pwd_id: 901 };
  const f = fake({ jobs: [ready] }, { answers: { change: { ok: false, errcode: -2012, errmsg: 'Gateway offline' } } });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['change 901']);
  assertEquals(f.reports[0].lock, [{ id: A, op: 'change', ok: false, errcode: -2012, errmsg: 'Gateway offline' }]);
  assertEquals(out.failed, 1);
});

// ---- a code already set on the lock by hand (before lock_writes): adopt it, never add a second copy; under another name: clash, no redraw
const byHand = (o: Partial<LockPasscode> = {}): LockPasscode => ({ id: 9001, code: '4821', name: 'Za (by hand)', type: 3, startMs: MNL(4, 0), endMs: MNL(8, 12), ...o });

Deno.test('adopt: the same digits for this guest with the same window: nothing is written, the passcode id goes back as adopted', async () => {
  const f = fake({ jobs: [add] }, { passcodes: [byHand(), byHand({ id: 12, code: '6034', name: 'Zz family', type: 2, startMs: 0, endMs: 0 })] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lists(), 1);
  assertEquals(f.lockCalls, [], 'no add, no change');
  assertEquals(f.reports[0].lock, [{ id: A, op: 'add', ok: true, pwd_id: 9001, adopted: true }]);
  assertEquals([out.jobs, out.done, out.failed], [1, 1, 0]);
});

Deno.test('adopt: a different window: one change of that passcode to the stay\'s window, its own name kept', async () => {
  const f = fake({ jobs: [add] }, { passcodes: [byHand({ startMs: MNL(5, 14), endMs: MNL(9, 12), name: 'ZA Dec' })] });
  await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['change 9001']);
  assertEquals(f.windows, [`change 9001 ${MNL(4, 0)} ${MNL(8, 12)}`]);
  assertEquals(f.reports[0].lock, [{ id: A, op: 'add', ok: true, pwd_id: 9001, adopted: true }]);
});

Deno.test('adopt: the change refused: reported as a failed add (tried again on the next pass), not adopted', async () => {
  const f = fake({ jobs: [add] }, { passcodes: [byHand({ endMs: MNL(9, 12) })], answers: { change: { ok: false, errcode: -2012, errmsg: 'gateway busy' } } });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.reports[0].lock, [{ id: A, op: 'add', ok: false, errcode: -2012, errmsg: 'gateway busy' }]);
  assertEquals(out.failed, 1);
});

Deno.test('clash: the same digits under another name, or on a permanent code: nothing written, no new code drawn here, clash goes back', async () => {
  for (const p of [byHand({ name: 'Raymond 19-21 Dec' }), byHand({ type: 2, name: 'Za family' }), byHand({ name: '' })]) {
    const f = fake({ jobs: [add] }, { passcodes: [p] });
    const out = await runDoorCodes(f.deps);
    assertEquals(f.lockCalls, [], p.name);
    assertEquals(f.reports[0].lock, [{ id: A, op: 'add', ok: false, clash: true, errcode: null, errmsg: 'The same digits are on the lock under another name' }]);
    assertEquals(out.failed, 1);
  }
  const two = fake({ jobs: [add] }, { passcodes: [byHand(), byHand({ id: 9002 })] });
  await runDoorCodes(two.deps);
  assertEquals(two.reports[0].lock?.[0].clash, true, 'the digits twice on the lock: admin decides');
});

Deno.test('the passcode list cannot be read: no add this run (it stays pending), the other work still goes', async () => {
  const f = fake({ jobs: [add, del] }, { passcodes: null });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['delete 902']);
  assertEquals(f.reports[0].lock, [{ id: C, op: 'delete', ok: true, pwd_id: null }]);
  assertEquals([out.jobs, out.done, out.failed], [1, 1, 0]);
});

// ---- ADOPT ONLY (lock_writes false): codes recorded in the app that were already put on the lock by hand; the lock is read, never written
const waitA = { id: A, code: '4821', name: 'Za 5-8 Jan 3F2A' }, waitB = { id: B, code: '5930', name: 'Zb 9-11 Jan 77AB' };
const WRITES = (f: ReturnType<typeof fake>) => f.lockCalls.filter((c) => /^(add|change|delete)/.test(c));

Deno.test('adopt only: same digits under this guest\'s first name, a timed code: on the lock with the lock\'s own window; no add, change or delete', async () => {
  const hand = byHand({ name: 'Za', startMs: MNL(4, 12), endMs: MNL(9, 12) }); // set by hand: another window than the stay's, kept as set
  const f = fake({ lock_writes: false, adopt: [waitA] }, { passcodes: [hand, byHand({ id: 12, code: '6034', name: 'Zz family', type: 2, startMs: 0, endMs: 0 })] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lists(), 1);
  assertEquals(f.lockCalls, [], 'no add, change, delete or records');
  assertEquals(f.reports[0].lock, [{ id: A, op: 'add', ok: true, pwd_id: 9001, adopted: true, hand: true, start_ms: MNL(4, 12), end_ms: MNL(9, 12) }]);
  assertEquals([out.jobs, out.done, out.failed, out.adopt_checked, out.adopted], [0, 0, 0, 1, 1]);
  assertEquals([out.lock_codes, out.lock_codes_ids], [2, await idsKey([hand, byHand({ id: 12 })])], 'the passcode count and an id hash, never digits');
  assert(!JSON.stringify(out).includes('4821') && !JSON.stringify(out).includes('6034'), 'no digits in the answer');
  assertEquals(f.pushes, [], 'no push');
});

Deno.test('adopt only: anything else stays pending (absent, other digits, other name, permanent, one-time, twice, no window, Guest); nothing written', async () => {
  for (const list of [[], [byHand({ code: '4822' })], [byHand({ name: 'Zq other' })], [byHand({ type: 2, startMs: 0, endMs: 0 })], [byHand({ type: 1 })],
                      [byHand(), byHand({ id: 9002 })], [byHand({ type: 9, startMs: 0, endMs: 0 })], [byHand({ name: 'Guest' })]]) {
    const f = fake({ lock_writes: false, adopt: [waitA] }, { passcodes: list });
    const out = await runDoorCodes(f.deps);
    assertEquals(WRITES(f), [], JSON.stringify(list));
    assertEquals(f.reports[0].lock, undefined, 'nothing goes back: the code stays pending');
    assertEquals([out.adopted, out.failed], [0, 0]);
  }
  const g = fake({ lock_writes: false, adopt: [{ ...waitA, name: 'Guest 5-8 Jan 3F2A' }] }, { passcodes: [byHand({ name: 'Guest' })] });
  await runDoorCodes(g.deps);
  assertEquals(g.reports[0].lock, undefined, 'a stay with no first name never adopts');
});

Deno.test('adopt only: a custom code with a window under another type number is timed; two waiting codes, one found', async () => {
  const f = fake({ lock_writes: false, adopt: [waitA, waitB] }, { passcodes: [byHand({ type: 14, name: 'ZA' }), byHand({ id: 9003, code: '5931', name: 'Zb' })] });
  const out = await runDoorCodes(f.deps);
  assertEquals(WRITES(f), []);
  assertEquals(f.reports[0].lock?.map((x) => [x.id, x.pwd_id, x.hand]), [[A, 9001, true]]);
  assertEquals([out.adopt_checked, out.adopted], [2, 1]);
});

Deno.test('adopt only: the list cannot be read, or sign-in fails: nothing goes back, the codes stay pending', async () => {
  const f = fake({ lock_writes: false, adopt: [waitA] }, { passcodes: null });
  assertEquals((await runDoorCodes(f.deps)).adopted, 0);
  assertEquals(f.reports[0].lock, undefined);
  const g = fake({ lock_writes: false, adopt: [waitA] }, { connect: { ok: false, step: 'sign_in', errcode: 10003, errmsg: 'x' } });
  assertEquals((await runDoorCodes(g.deps)).adopted, 0);
  assertEquals(g.lists(), 0);
  assertEquals(g.reports[0].lock, undefined);
});

Deno.test('adopt only: no waiting code, no list read; with lock_writes on the adopt list is ignored (an add adopts by itself)', async () => {
  const f = fake({ lock_writes: false, adopt: [] }, { passcodes: [byHand()] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lists(), 0);
  assertEquals(out.adopted, undefined);
  const g = fake({ lock_writes: true, adopt: [waitA] }, { passcodes: [byHand()] });
  await runDoorCodes(g.deps);
  assertEquals([g.lists(), g.lockCalls.length], [0, 0]);
  assertEquals(g.reports[0].lock, undefined);
});

Deno.test('adopt only, then lock_writes on: the adopted code has its TTLock id (no add in the list), so no second copy; a stay change is one change', async () => {
  const f = fake({ lock_writes: true, jobs: [{ ...change, id: A, pwd_id: 9001, start_ms: MNL(5, 14), end_ms: MNL(8, 12) }] }, { passcodes: [byHand()] });
  await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['change 9001']);
  assertEquals(f.lists(), 0, 'no add, so the list is not read');
});

Deno.test('the passcode list is read only when there is an add, and only with lock_writes on', async () => {
  const f = fake({ jobs: [change, del] });
  await runDoorCodes(f.deps);
  assertEquals(f.lists(), 0);
  const g = fake({ lock_writes: false, jobs: [add] }, { passcodes: [byHand()] });
  await runDoorCodes(g.deps);
  assertEquals([g.lists(), g.lockCalls.length], [0, 0]);
});

Deno.test('onLockMatch: first-name words, case and accents ignored; "Guest" never adopts', () => {
  assertEquals(onLockMatch({ ...add, name: 'José 5-8 Jan 3F2A' }, [byHand({ name: 'jose (cleaner set)' })]).kind, 'adopt');
  assertEquals(onLockMatch({ ...add, name: 'Guest 5-8 Jan 3F2A' }, [byHand({ name: 'Guest' })]).kind, 'clash');
  assertEquals(onLockMatch({ ...add, name: null }, [byHand()]).kind, 'clash');
  assertEquals(onLockMatch(add, [byHand({ code: '4822' })]).kind, 'add');
  assertEquals(onLockMatch(add, []).kind, 'add');
});

Deno.test('idsKey: the same ids in any order give the same key; another id another key', async () => {
  assertEquals(await idsKey([byHand({ id: 3 }), byHand({ id: 1 })]), await idsKey([byHand({ id: 1 }), byHand({ id: 3 })]));
  assert((await idsKey([byHand({ id: 1 })])) !== (await idsKey([byHand({ id: 2 })])));
  assertEquals((await idsKey([])).length, 12);
});

// ---- door_code_safeguards_20270206 ----
Deno.test('safeguards: the uses of the named codes come from the same records read as the last entry (no extra call); ids and times only', async () => {
  const uses = [{ code: '4821', at: T0 - 600_000 }, { code: '5937', at: T0 - 900_000 }, { code: '4821', at: T0 - 7_200_000 }];
  const f = fake({ lock_writes: false, uses: [{ id: A, code: '4821' }, { id: B, code: '7350' }] }, { entry: { at: T0 - 600_000, type: 'passcode', uses } });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.reads, ['gateway', 'entry']);
  assertEquals(f.lockCalls, []);
  assertEquals(f.reports[0].entries, [{ id: A, at_ms: T0 - 600_000 }, { id: A, at_ms: T0 - 7_200_000 }]);
  assertEquals(out.entries, 2);
  assert(!JSON.stringify(f.reports[0]).includes('4821') && !JSON.stringify(out).includes('4821'), 'no digits go back');
});

Deno.test('safeguards: no entry read this run (not due), or no named code: no entries', async () => {
  const f = fake({ lock_writes: false, reads: { gateway: false, entry: false }, uses: [{ id: A, code: '4821' }] }, { entry: { at: T0, type: 'passcode', uses: [{ code: '4821', at: T0 }] } });
  await runDoorCodes(f.deps);
  assertEquals(f.reports[0].entries, undefined);
  const g = fake({ lock_writes: false }, { entry: { at: T0, type: 'passcode', uses: [{ code: '4821', at: T0 }] } });
  await runDoorCodes(g.deps);
  assertEquals(g.reports[0].entries, undefined);
});

Deno.test('safeguards verify (lock_writes off): the passcode id with the window the app now has goes back as a change done; nothing is written', async () => {
  const end = MNL(8, 13), start = MNL(4, 0);
  const list: LockPasscode[] = [
    { id: 901, code: '4821', name: 'Za 5-8 Jan', type: 3, startMs: start, endMs: end + 30_000 },     // extended by hand in the TTLock app (within a minute)
    { id: 902, code: '5937', name: 'Zb', type: 3, startMs: start, endMs: MNL(8, 12) },               // still the old end
  ];
  const f = fake({ lock_writes: false, jobs: [change], verify: [{ id: A, pwd_id: 901, start_ms: start, end_ms: end }, { id: B, pwd_id: 902, start_ms: start, end_ms: end },
    { id: C, pwd_id: 903, start_ms: start, end_ms: end }] }, { passcodes: list });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, []);
  assertEquals(f.lists(), 1);
  assertEquals(f.reports[0].lock, [{ id: A, op: 'change', ok: true, pwd_id: 901, verified: true }]);
  assertEquals(out.verified, 1);
});

Deno.test('safeguards verify: one passcode list read for adopt and verify; ignored with lock_writes on; nothing when the list cannot be read', async () => {
  const v = [{ id: B, pwd_id: 901, start_ms: T0, end_ms: T0 + 3_600_000 }];
  const f = fake({ lock_writes: false, adopt: [{ id: A, code: '4821', name: 'Za 5-8 Jan 3F2A' }], verify: v }, { passcodes: [] });
  await runDoorCodes(f.deps);
  assertEquals(f.lists(), 1);
  const g = fake({ lock_writes: true, verify: v }, { passcodes: [{ id: 901, code: '4821', name: 'Za', type: 3, startMs: T0, endMs: T0 + 3_600_000 }] });
  const out = await runDoorCodes(g.deps);
  assertEquals([g.lists(), out.verified, g.reports[0].lock], [0, undefined, undefined]);
  const h = fake({ lock_writes: false, verify: v }, { passcodes: null });
  await runDoorCodes(h.deps);
  assertEquals(h.reports[0].lock, undefined);
});

Deno.test('lockout guard: an add that adopts the passcode a removed row of the same stay is about to delete takes it over; that delete never reaches TTLock', async () => {
  // the stay's old row was removed (its delete waits) and a new row for the same stay has the same digits: the lock keeps passcode 902 for the new row
  const old: Job = { id: C, op: 'delete', code: null, name: 'Za 5-8 Jan 3F2A', start_ms: add.start_ms, end_ms: add.end_ms, pwd_id: 902 };
  const lp: LockPasscode = { id: 902, code: '4821', name: 'Za 5-8 Jan 3F2A', type: 3, startMs: add.start_ms, endMs: add.end_ms };
  const f = fake({ jobs: [old, add] }, { passcodes: [lp] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, []); // no add (adopted, same window), and no delete of the adopted passcode
  assertEquals(f.reports[0].lock, [
    { id: A, op: 'add', ok: true, pwd_id: 902, adopted: true },
    { id: C, op: 'delete', ok: true, pwd_id: null },
  ]);
  assertEquals([out.jobs, out.done, out.failed], [2, 2, 0]);
});

Deno.test('lockout guard: the adopt needs a window change and it fails: the delete waits too (the old code stays on the lock), both tried next pass', async () => {
  const old: Job = { id: C, op: 'delete', code: null, name: 'Za 5-8 Jan 3F2A', start_ms: T0, end_ms: T0 + 1, pwd_id: 902 };
  const lp: LockPasscode = { id: 902, code: '4821', name: 'Za 5-8 Jan 3F2A', type: 3, startMs: T0, endMs: T0 + 3_600_000 };
  const f = fake({ jobs: [old, add] }, { passcodes: [lp], answers: { change: { ok: false, errcode: -2012, errmsg: 'Gateway busy' } } });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['change 902']);
  assertEquals(f.reports[0].lock, [{ id: A, op: 'add', ok: false, errcode: -2012, errmsg: 'Gateway busy' }]);
  assertEquals([out.jobs, out.done, out.failed], [1, 0, 1]);
});

Deno.test('lockout guard: a delete for another passcode still runs after the adopt', async () => {
  const lp: LockPasscode = { id: 950, code: '4821', name: 'Za 5-8 Jan 3F2A', type: 3, startMs: add.start_ms, endMs: add.end_ms };
  const f = fake({ jobs: [del, add] }, { passcodes: [lp] });
  await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['delete 902']);
  assertEquals(f.reports[0].lock, [{ id: A, op: 'add', ok: true, pwd_id: 950, adopted: true }, { id: C, op: 'delete', ok: true, pwd_id: null }]);
});

Deno.test('a tight turnover\'s checkout_recent_use (ref :tight) pushes as checkout_tight; it goes back as sent under its own reason', async () => {
  const tight = { reason: 'checkout_recent_use', ref: `${A}:1801807200000:tight`, stay_uid: 'zz-a' };
  const held = { reason: 'checkout_recent_use', ref: `${B}:1801807200000`, stay_uid: 'zz-b' };
  const f = fake({ nudges: [tight, held] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.pushes.map((x) => [x.reason, x.n]), [['checkout_tight', 1], ['checkout_recent_use', 1]]);
  assert(f.pushes[0].key.startsWith('checkout_tight:'));
  assertEquals(f.reports[1].nudges_sent, [{ reason: 'checkout_recent_use', ref: tight.ref }, { reason: 'checkout_recent_use', ref: held.ref }]);
  assertEquals(out.alerts_sent, 2);
});

Deno.test('review fix: the push for a held check-out carries whether lock writes are on (its words promise the lock keeps it only then)', async () => {
  const held = { reason: 'checkout_recent_use', ref: `${B}:1801807200000`, stay_uid: 'zz-b' };
  const off = fake({ nudges: [held], lock_writes: false });
  await runDoorCodes(off.deps);
  assertEquals([off.pushes.map((x) => x.reason), off.pushLocks], [['checkout_recent_use'], [false]]);
  const on = fake({ nudges: [held], lock_writes: true });
  await runDoorCodes(on.deps);
  assertEquals([on.pushes.map((x) => x.reason), on.pushLocks], [['checkout_recent_use'], [true]]);
});

// door_lock_codes_20270206 (reads only): the lock's passcode list for the database, the history read on link, the guard
const P1: LockPasscode = { id: 70001, code: '4821', name: 'Ana', type: 2, startMs: 0, endMs: 0 };
const P2: LockPasscode = { id: 70002, code: '6390', name: 'Ben 3-5', type: 3, startMs: MNL(3, 14), endMs: MNL(5, 12) };

Deno.test('door lock codes: the database asks (reads.list): the list is read once, whole, and goes back with its digits; nothing is written', async () => {
  const f = fake({ lock_writes: false, reads: { gateway: false, entry: false, list: true }, adopt: [{ id: A, code: '4821', name: 'Za' }] }, { passcodes: [P1, P2] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lists(), 1);
  assertEquals(f.lockCalls, []);
  assertEquals(f.reports[0].list, { ok: true, entries: [
    { id: 70001, name: 'Ana', type: 2, start_ms: 0, end_ms: 0, code: '4821' }, { id: 70002, name: 'Ben 3-5', type: 3, start_ms: MNL(3, 14), end_ms: MNL(5, 12), code: '6390' }] });
  assertEquals(f.reports[0].lock, undefined, 'no adopt step (the first-name rule is gone): the database links by digits');
  assertEquals([out.list_read, out.lock_codes, out.adopt_checked], [true, 2, undefined]);
});

Deno.test('door lock codes: the list not read whole, or no sign-in: {ok: false} goes back (the database changes nothing)', async () => {
  const f = fake({ lock_writes: false, reads: { gateway: false, entry: false, list: true } }, { passcodes: null });
  assertEquals((await runDoorCodes(f.deps)).list_read, false);
  assertEquals(f.reports[0].list, { ok: false });
  const g = fake({ lock_writes: false, reads: { list: true } }, { connect: { ok: false, step: 'sign_in', errcode: 10003, errmsg: 'x' } });
  await runDoorCodes(g.deps);
  assertEquals(g.reports[0].list, { ok: false });
});

Deno.test('door lock codes: not asked: no list read (budget)', async () => {
  const f = fake({ lock_writes: false, reads: { gateway: false, entry: false, list: false } }, { passcodes: [P1] });
  await runDoorCodes(f.deps);
  assertEquals(f.lists(), 0);
  assertEquals(f.reports[0].list, undefined);
});

Deno.test('door lock codes: the history of codes just linked: one records read from the earliest, passcode opens of each code only, each time once', async () => {
  const recs = [{ type: 4, success: true, code: '4821', lockDate: MNL(4, 15) }, { type: 4, success: true, code: '4821', lockDate: MNL(4, 15) },
    { type: 4, success: false, code: '4821', lockDate: MNL(4, 16) }, { type: 7, success: true, code: '', lockDate: MNL(4, 17) },
    { type: 4, success: true, code: '6390', lockDate: MNL(5, 9) }, { type: 4, success: true, code: '4821', lockDate: MNL(2, 9) }];
  const f = fake({ lock_writes: false, reads: { gateway: false, entry: false }, backfill: [{ id: A, code: '4821', since_ms: MNL(3, 14) }, { id: B, code: '6390', since_ms: MNL(4, 14) }] },
    { records: recs });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, [`records ${MNL(3, 14)}`]);
  assertEquals(f.reports[0].backfill, [{ id: A, at_ms: [MNL(4, 15)] }, { id: B, at_ms: [MNL(5, 9)] }]);
  assertEquals(out.backfilled, 2);
  const g = fake({ lock_writes: false, backfill: [{ id: A, code: '4821', since_ms: MNL(3, 14) }] }, { recordsFail: true });
  await runDoorCodes(g.deps);
  assertEquals(g.reports[0].backfill, undefined, 'the read failed: asked again on a later pass');
});

Deno.test('door lock codes GUARD: with lock writes on, a change or delete of a protected entry (house, unsorted, no end) is never sent', async () => {
  const f = fake({ lock_writes: true, jobs: [add, change, del], protect: [901, 902] });
  const out = await runDoorCodes(f.deps);
  assertEquals(f.lockCalls, ['add 4821 Za 5-8 Jan 3F2A']);
  assertEquals([out.jobs, out.protected_skipped], [1, 2]);
});

Deno.test('door lock codes: TTLock calls a month (estimate): the saved sign-in saves one call a run; the list hourly plus on demand', () => {
  const runs = 288 * 31, hours = 24 * 31;
  const lockList = runs, gateway = hours, records = hours, list = hours, wakes = 40 * 31 * 2, signIns = 2;
  const typical = lockList + gateway + records + list + signIns;       // no wakes, gateway online
  const worst = typical + wakes + 3 * hours + 3 * hours;              // 40 wakes a day (each a lock list and a passcode list), the 15-minute list and gateway reads all month
  assertEquals(typical, 11_162);
  assert(worst < 20_000, `worst case ${worst}`);
});

Deno.test('night: an alert waits unsent until 06:00 Manila; a lockout, an arrival that day or a failed read sends it', async () => {
  const at = (h: number, m = 0) => Date.UTC(2026, 11, 27, h - 8, m), n = (reason: string) => ({ reason, ref: reason, stay_uid: null });
  const nudges = [n('no_code_48h'), n('lock_code_missing')];
  const run = async (o: Record<string, unknown>) => { const f = fake({ nudges }, o); const out = await runDoorCodes(f.deps); return { r: f.pushes.map((p) => p.reason), said: f.reports.at(-1)?.nudges_sent?.map((x) => x.reason), ok: out.ok }; };
  const both = ['no_code_48h', 'lock_code_missing'], one = ['lock_code_missing'];
  for (const [now, arrival, want] of [[at(0, 5), false, one], [at(5, 59), false, one], [at(20), false, one], [at(6), false, both], [at(19, 59), false, both],
    [at(0, 5), true, both], [at(0, 5), 'fails', both]] as const) {
    assertEquals(await run({ now, arrival }), { r: want, said: want, ok: true }, `${new Date(now).toISOString()} ${arrival}`);
  }
});

Deno.test('night: every reason that can leave a guest at a closed door is sent at once', async () => {
  for (const reason of ['lock_code_missing', 'lock_code_ends_early', 'lock_code_unclear', 'late_not_on_lock', 'lock_failed', 'checkout_recent_use']) {
    const f = fake({ nudges: [{ reason, ref: 'x', stay_uid: null }] }, { now: Date.UTC(2026, 11, 27, 14, 0), arrival: false }); // 22:00 Manila
    await runDoorCodes(f.deps);
    assertEquals(f.pushes.map((p) => p.reason), [reason]);
  }
});

Deno.test('R2: the door activity is stored after the alerts', async () => {
  const order: string[] = [];
  const f = fake({ lock_writes: false, nudges: [{ reason: 'code_missing', ref: 'r1' }] as never });
  const { notify, connect } = f.deps;
  f.deps.connect = async (...a) => {
    const c = await connect(...a);
    if (c.ok) c.lock.lastEntry = (seen) => { seen?.push({ id: '1-4-1', at_ms: 1, action: 'open', method: 'passcode' } as never); return Promise.resolve({ at: T0, type: 'passcode' }); };
    return c;
  };
  f.deps.notify = async (...a) => { order.push('alert'); return await notify(...a); };
  f.deps.records = () => { order.push('records'); return Promise.resolve(); };
  await runDoorCodes(f.deps);
  assertEquals(order, ['alert', 'records']);
});
