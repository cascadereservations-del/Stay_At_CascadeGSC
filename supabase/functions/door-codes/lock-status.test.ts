// door-codes lock state (owner, 24 Dec 2026 16:32): battery alert and to-do at 30%, lost-connection alert, back again. Fakes only, invented values.
// The database side is a small stand-in that keeps the same claim rules as door_lock_status_put_v1 (pgTAP checks the real one): what this file checks is
// that every run, also with lock_writes false, sends the lock's state, writes nothing to the lock, pushes each claimed alert once and marks it sent.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { type Deps, type LockStatus, type Nudge, type Report, runDoorCodes } from './run.ts';
import type { Connected, LockEntry, TTLock } from './ttlock.ts';

const T0 = Date.UTC(2027, 0, 5, 1, 0, 0);
const MIN = 60_000;

type World = { now: number; signIn: boolean; battery: number | null; gateway: boolean | null; entry: LockEntry | null };

/** A stand-in for door_codes_report_v1's status part: the same once-only claims, keyed by reason and ref. */
function fakeDb() {
  const claims = new Map<string, { sent: boolean; dropped: boolean }>();
  let lowSince: number | null = null, downSince: number | null = null, todoOpen = false;
  const statuses: LockStatus[] = [];
  const claim = (reason: string, ref: string, out: Nudge[]) => {
    if (claims.has(`${reason}|${ref}`)) return;
    claims.set(`${reason}|${ref}`, { sent: false, dropped: false });
    out.push({ reason, ref, stay_uid: null });
  };
  const put = (s: LockStatus, now: number): Nudge[] => {
    statuses.push(s);
    const out: Nudge[] = [];
    const ok = s.ok && s.gateway_online !== false;
    if (ok) {
      if (downSince !== null) {
        const ref = `down:${downSince}`, c = claims.get(`lock_unreachable|${ref}`);
        if (c?.sent) claim('lock_back', ref, out); else if (c) c.dropped = true;
      }
      downSince = null;
    } else {
      downSince ??= now;
      if (now - downSince >= 30 * MIN) claim('lock_unreachable', `down:${downSince}`, out);
    }
    if (s.ok && typeof s.battery === 'number') {
      if (s.battery <= 30 && lowSince === null) { lowSince = now; todoOpen = true; claim('battery_low', `battery:${now}`, out); }
      else if (s.battery > 30 && lowSince !== null) { lowSince = null; todoOpen = false; }
    }
    return out;
  };
  return { claims, statuses, put, todoOpen: () => todoOpen };
}

function harness(w: World, o: { notifyOk?: () => boolean } = {}) {
  const db = fakeDb();
  const writes: string[] = [], pushes: { reason: string; n: number; at: number }[] = [];
  const lock = (): TTLock => ({
    add: async () => { writes.push('add'); return { ok: true, pwdId: 1 }; },
    passcodes: async () => { writes.push('passcodes'); return []; },
    change: async () => { writes.push('change'); return { ok: true, pwdId: null }; },
    remove: async () => { writes.push('delete'); return { ok: true, pwdId: null }; },
    records: async () => [],
    info: { battery: w.battery, hasGateway: true },
    gatewayOnline: async () => w.gateway,
    lastEntry: async () => w.entry,
  });
  const deps: Deps = {
    tick: async () => ({ ok: true, enabled: true, lock_writes: false, jobs: [], tests: [], nudges: [] }),
    report: async (r: Report) => {
      for (const s of r.nudges_sent ?? []) { const c = db.claims.get(`${s.reason}|${s.ref}`); if (c) c.sent = true; }
      return { nudges: r.status ? db.put(r.status, w.now) : [] };
    },
    connect: async (): Promise<Connected> => w.signIn ? { ok: true, lock: lock() } : { ok: false, step: 'sign_in', errcode: 10003, errmsg: 'invalid account' },
    notify: async (reason, n) => { const ok = o.notifyOk ? o.notifyOk() : true; if (ok) pushes.push({ reason, n, at: w.now }); return ok; },
    nowMs: () => w.now, arrivalToday: async () => true,
    log: () => {},
  };
  /** One run every 5 minutes from now. */
  const run = async () => { const out = await runDoorCodes(deps); w.now += 5 * MIN; return out; };
  const pushed = () => pushes.map((p) => p.reason);
  return { db, writes, pushes, run, pushed };
}

const world = (p: Partial<World> = {}): World => ({ now: T0, signIn: true, battery: 80, gateway: true, entry: { at: T0 - 7_200_000, type: 'passcode' }, ...p });

Deno.test('every run sends the lock state (battery, gateway, last entry), with lock_writes false, and writes nothing to the lock', async () => {
  const w = world({ battery: 40 }), h = harness(w);
  const out = await h.run();
  assertEquals(h.db.statuses, [{ ok: true, battery: 40, gateway_online: true, entry_read: true, last_entry_at_ms: T0 - 7_200_000, last_entry_type: 'passcode' }]);
  assertEquals([out.lock_writes, out.connected, out.battery], [false, true, 40]);
  assertEquals(h.writes, []);
  assertEquals(h.pushes, []);
});

Deno.test('battery_low: one push and one to-do at 30%, none while it stays low, closed by new batteries, again on the next drop', async () => {
  const w = world({ battery: 40 }), h = harness(w);
  await h.run();
  w.battery = 30; await h.run();
  assertEquals(h.pushed(), ['battery_low']);
  assert(h.db.todoOpen(), 'the team to-do is open');
  w.battery = 25; await h.run(); await h.run();
  assertEquals(h.pushed(), ['battery_low'], 'once per drop');
  assert([...h.db.claims.values()].every((c) => c.sent), 'the push is marked sent');
  w.battery = 100; await h.run();
  assert(!h.db.todoOpen(), 'new batteries close the to-do');
  assertEquals(h.pushed(), ['battery_low']);
  w.battery = 29; await h.run();
  assertEquals(h.pushed(), ['battery_low', 'battery_low'], 'a new drop is told again');
  assertEquals(h.writes, []);
});

Deno.test('lock_unreachable: sign-in failing 30 minutes in a row gives one push; none while it stays down; lock_back once on recovery', async () => {
  const w = world({ signIn: false }), h = harness(w);
  for (let i = 0; i < 6; i++) await h.run();                 // 0 to 25 minutes down
  assertEquals(h.pushed(), [], 'no alert before 30 minutes');
  assertEquals(h.db.statuses.at(-1), { ok: false, step: 'sign_in', errcode: 10003 });
  await h.run();                                              // 30 minutes
  assertEquals(h.pushed(), ['lock_unreachable']);
  for (let i = 0; i < 12; i++) await h.run();                 // another hour down
  assertEquals(h.pushed(), ['lock_unreachable'], 'no repeat pings');
  w.signIn = true; await h.run();
  assertEquals(h.pushed(), ['lock_unreachable', 'lock_back']);
  await h.run(); await h.run();
  assertEquals(h.pushed(), ['lock_unreachable', 'lock_back'], 'back is said once');
  assertEquals(h.pushes.map((p) => p.n), [1, 1]);
});

Deno.test('gateway offline counts as down, even though TTLock answers', async () => {
  const w = world({ gateway: false }), h = harness(w);
  for (let i = 0; i < 7; i++) { const out = await h.run(); assertEquals(out.connected, false); }
  assertEquals(h.pushed(), ['lock_unreachable']);
  w.gateway = true; await h.run();
  assertEquals(h.pushed(), ['lock_unreachable', 'lock_back']);
  assertEquals(h.db.statuses[0].gateway_online, false);
});

Deno.test('a short outage (under 30 minutes) says nothing, before or after', async () => {
  const w = world({ signIn: false }), h = harness(w);
  for (let i = 0; i < 5; i++) await h.run();
  w.signIn = true; await h.run(); await h.run();
  assertEquals(h.pushed(), []);
});

Deno.test('the lost-connection push fails: it is not marked sent, and a recovery then sends no "connected again"', async () => {
  const w = world({ signIn: false }), h = harness(w, { notifyOk: () => false });
  for (let i = 0; i < 8; i++) await h.run();
  assertEquals(h.pushes, []);
  assert([...h.db.claims.values()].every((c) => !c.sent));
  w.signIn = true; await h.run();
  assertEquals(h.pushes, []);
  assert([...h.db.claims.values()].every((c) => c.dropped), 'the alert that never went is dropped');
});
