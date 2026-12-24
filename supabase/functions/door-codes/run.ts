// door-codes: one pass, every 5 minutes (pg_cron job door-codes-5m). The database decides; this file only talks to TTLock and passes the answers back.
//   1. door_codes_tick_v1: booking changes, direct stays' codes, the lock work list, the tests to look for, the admin alerts claimed.
//   2. Every run (also while lock_writes is false): sign in to TTLock and read the lock list (battery). Read-only. The gateway list and the records for
//      the last entry only when the database says they are due (tick.reads: hourly; the gateway every 15 minutes while it is not online), so the job
//      stays well under TTLock's free 30,000 calls a month: about 2 x 288 x 31 = 17,856 + 744 + 744 = 19,344, plus lock writes and waiting tests.
//   3. Only when app_settings door_codes.lock_writes is true: delete / add / change the guest codes, read the lock records for tests.
//      When it is false no code is written to the lock, whatever the work list says.
//      Before an add the lock's passcode list is read (once a run, only when there is an add). The same digits already on the lock (set there by hand):
//        a timed code whose name carries this guest's first name is ADOPTED: kept, no second copy; its start/end move to the stay's window only if
//        they differ; its id goes back (adopted). Under any other name (another stay, a family or permanent code): CLASH, nothing is added or
//        changed, no new code is drawn, and the database raises code_clash for admin. When the list cannot be read no add is tried this run.
//   4. door_codes_report_v1: what TTLock answered and the lock's state (it may claim more alerts: a failure, a refused duplicate, a test not seen,
//      battery_low at or under 30% once per drop, lock_unreachable after 30 minutes down once, lock_back once on recovery).
//   5. The alerts, one push per reason to owner/admin phones through notify-staff-inbox; then report which went. door_code_notices_20270206: the
//      no-code reminder (airbnb_no_code, now any stay in the next 7 days) and code_update (a code set, changed or removed) also pass each stay's first
//      name and dates (never a code), so the push can say "Door code set for Reven, 26 to 27 Dec". A first run with many stays is still one push.
// Never opens the door. No code, name or phone is logged or returned: counts only.
import type { Connected, LockPasscode, LockRecord } from './ttlock.ts';

/** start_ms / end_ms: the window the database worked out (door_code_window_v1, owner 24 Dec: from the earlier of unit ready and the check-in time, never
 *  before the earlier guest's check-out, ready on an earlier day waiting for check-in day 00:00, or at once after Allow check-in now or a cleaner's test;
 *  to the stay's own check-out, its agreed late check-out included). The code is added ahead with the check-in start; unit ready, its undo, Allow and a
 *  test move the start with one change (op 'change', changeType 2). Sent to TTLock as given; this file never moves them. */
export type Job = { id: string; op: 'add' | 'change' | 'delete'; code: string | null; name: string | null; start_ms: number; end_ms: number; pwd_id: number | null };
export type TestCheck = { id: string; code: string; since_ms: number; expired: boolean };
/** first / from / to / what: only on airbnb_no_code and code_update (door_code_notices_20270206); left out by an older database. */
export type Nudge = { reason: string; ref: string; stay_uid: string | null; first?: string | null; from?: string | null; to?: string | null; what?: string | null };
/** What a stay notice says about each stay: first name (letters only), check-in and check-out dates (YYYY-MM-DD), what happened (code_update). */
export type StayLine = { first?: string; from?: string; to?: string; what?: string };
export const STAY_REASONS = ['airbnb_no_code', 'code_update'];
/** Which read-only reads this run makes (door_lock_reads_v1). Left out = both (an older database). */
export type Reads = { gateway?: boolean; entry?: boolean };
export type Tick = { ok: boolean; enabled: boolean; lock_writes: boolean; jobs: Job[]; tests: TestCheck[]; nudges: Nudge[]; reads?: Reads };
export type LockResult = { id: string; op: Job['op']; ok: boolean; pwd_id?: number | null; errcode?: number | null; errmsg?: string | null; adopted?: true; clash?: true };
/** The lock's state from this run's read-only reads (door_lock_status_put_v1). ok = signed in and the lock read. */
export type LockStatus = {
  ok: boolean; step?: 'secrets' | 'sign_in' | 'lock'; errcode?: number | null;
  battery?: number | null; gateway_online?: boolean | null; entry_read?: boolean; last_entry_at_ms?: number | null; last_entry_type?: string | null;
};
export type Report = { lock?: LockResult[]; tests?: { id: string; seen: boolean; at_ms?: number }[]; nudges_sent?: { reason: string; ref: string }[]; status?: LockStatus };

export type Deps = {
  tick: () => Promise<Tick | null>;                                // null = the read failed
  report: (r: Report) => Promise<{ nudges: Nudge[] } | null>;      // null = the write failed
  connect: () => Promise<Connected>;
  notify: (reason: string, n: number, key: string, stays?: StayLine[]) => Promise<boolean>;
  log: (m: string) => void;
};
export type Summary = {
  ok: boolean; reason?: string; skipped?: string; lock_writes?: boolean;
  jobs: number; done: number; failed: number; tests: number; tested: number; alerts: number; alerts_sent: number; sign_in?: string;
  connected?: boolean; battery?: number | null;
};

const CODE = /^[0-9]{4,9}$/;
const empty = (): Summary => ({ ok: true, jobs: 0, done: 0, failed: 0, tests: 0, tested: 0, alerts: 0, alerts_sent: 0 });

/** The push claim key: the reason and a short hash of the alerts it carries, so the same batch is never pushed twice. */
export async function nudgeKey(reason: string, refs: string[]): Promise<string> {
  const h = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode([...refs].sort().join('\n'))));
  return `${reason}:${[...h.slice(0, 8)].map((b) => b.toString(16).padStart(2, '0')).join('')}`;
}

/** The stay lines a stay notice carries: only well-formed values pass (a name with no digit, ISO dates, a known word), in check-in order, 20 at most. */
const NAME = /^[\p{L}][\p{L}'.-]{0,19}$/u, DAY = /^\d{4}-\d{2}-\d{2}$/, WHAT = ['set', 'changed', 'removed', 'cancelled'];
export function stayLines(list: Nudge[]): StayLine[] {
  return list.map((n) => {
    const l: StayLine = {};
    if (typeof n.first === 'string' && NAME.test(n.first)) l.first = n.first;
    if (typeof n.from === 'string' && DAY.test(n.from)) l.from = n.from;
    if (typeof n.to === 'string' && DAY.test(n.to)) l.to = n.to;
    if (typeof n.what === 'string' && WHAT.includes(n.what)) l.what = n.what;
    return l;
  }).sort((a, b) => (a.from ?? '9').localeCompare(b.from ?? '9')).slice(0, 20);
}

/** Words of a name, lower case, letters only (so "Samuel 18-19 Dec" and "samuel" share "samuel"). */
const words = (s: string) => s.toLowerCase().normalize('NFKD').replace(/\p{M}/gu, '').replace(/[^\p{L}\s]/gu, ' ').split(/\s+/).filter(Boolean);
/** What to do with an add whose digits may already be on the lock: add (not there), adopt (a timed code for this guest), or clash. */
export function onLockMatch(j: Job, list: LockPasscode[]): { kind: 'add' } | { kind: 'adopt'; p: LockPasscode } | { kind: 'clash' } {
  const same = list.filter((p) => p.code === j.code);
  if (!same.length) return { kind: 'add' };
  const first = words(j.name ?? '')[0];
  const mine = same.length === 1 && same[0].type === 3 && !!first && first !== 'guest' && words(same[0].name).includes(first);
  return mine ? { kind: 'adopt', p: same[0] } : { kind: 'clash' };
}

/** A test is seen when the lock reports a successful passcode entry (type 4) with this code at or after the Test tap (a minute of slack). */
export function seenAt(t: TestCheck, records: LockRecord[]): number | null {
  const hit = records.filter((r) => r.type === 4 && r.success && r.code === t.code && r.lockDate >= t.since_ms - 60_000).sort((a, b) => a.lockDate - b.lockDate)[0];
  return hit ? hit.lockDate : null;
}

export async function runDoorCodes(d: Deps): Promise<Summary> {
  const out = empty();
  const t = await d.tick();
  if (!t || !t.ok) return { ...out, ok: false, reason: 'tick_failed' };
  if (!t.enabled) return { ...out, skipped: 'off' };
  out.lock_writes = t.lock_writes === true;
  // lock_writes false: no job and no test reaches TTLock, even if the list is not empty
  const jobs = out.lock_writes ? (t.jobs ?? []).filter((j) => j.op === 'delete' ? j.pwd_id != null : j.op === 'change' ? j.pwd_id != null : j.op === 'add' && CODE.test(j.code ?? '')) : [];
  const tests = out.lock_writes ? (t.tests ?? []).filter((x) => CODE.test(x.code ?? '')) : [];
  jobs.sort((a, b) => (a.op === 'delete' ? 0 : 1) - (b.op === 'delete' ? 0 : 1)); // a code leaves the lock before one is added
  out.jobs = jobs.length; out.tests = tests.length;

  const report: Report = { lock: [], tests: [] };
  // every run: the lock's state, read-only (battery, gateway, last entry); these reads never change the lock
  const c = await d.connect();
  if (!c.ok) {
    out.sign_in = c.step;
    out.connected = false;
    d.log(`guest codes job: TTLock ${c.step} failed (${c.errcode ?? 'no code'})`);
    report.status = { ok: false, step: c.step, errcode: c.errcode };
  } else {
    // the gateway list and the records only when due: a run that did not ask leaves gateway_online out and the database keeps the last answer
    const st: LockStatus = { ok: true, battery: c.lock.info.battery };
    if (t.reads?.gateway !== false) st.gateway_online = await c.lock.gatewayOnline();
    if (t.reads?.entry !== false) {
      const entry = await c.lock.lastEntry();
      Object.assign(st, { entry_read: true, last_entry_at_ms: entry?.at ?? null, last_entry_type: entry?.type ?? null });
    }
    report.status = st;
    out.connected = st.gateway_online !== false;
    out.battery = c.lock.info.battery;
    if (st.gateway_online === false) d.log('guest codes job: the lock gateway is offline');
  }
  // a test whose 5 minutes are over and that could not be looked for (sign-in or the records read failed) still ends: not seen, so test_failed and
  // its alert happen instead of a test that waits for ever
  const notSeen = (why: string) => {
    const gone = tests.filter((x) => x.expired);
    if (gone.length) d.log(`guest codes job: ${gone.length} expired test(s) reported not seen (${why})`);
    for (const x of gone) report.tests!.push({ id: x.id, seen: false });
  };
  if (jobs.length || tests.length) {
    if (!c.ok) {
      for (const j of jobs) report.lock!.push({ id: j.id, op: j.op, ok: false, errcode: c.errcode, errmsg: `${c.step === 'lock' ? 'Lock' : 'Sign-in'} failed${c.errmsg ? `: ${c.errmsg}` : ''}` });
      out.failed = jobs.length;
      notSeen(c.step);
    } else {
      // the lock's own passcodes, read once, only when a code is to be added
      const list = jobs.some((j) => j.op === 'add') ? await c.lock.passcodes() : [];
      if (list === null) d.log('guest codes job: the lock passcode list could not be read; no code is added this run');
      for (const j of jobs) {
        const name = (j.name ?? 'Guest').slice(0, 60);
        if (j.op === 'add') {
          if (list === null) { out.jobs--; continue; } // stays pending: tried again on the next pass
          const m = onLockMatch(j, list);
          if (m.kind === 'clash') {
            out.failed++; report.lock!.push({ id: j.id, op: 'add', ok: false, clash: true, errcode: null, errmsg: 'The same digits are on the lock under another name' });
            continue;
          }
          if (m.kind === 'adopt') {
            const a = m.p.startMs === j.start_ms && m.p.endMs === j.end_ms ? { ok: true as const, pwdId: m.p.id } : await c.lock.change(m.p.id, m.p.name.slice(0, 60) || name, j.start_ms, j.end_ms);
            if (a.ok) { out.done++; report.lock!.push({ id: j.id, op: 'add', ok: true, pwd_id: m.p.id, adopted: true }); }
            else { out.failed++; report.lock!.push({ id: j.id, op: 'add', ok: false, errcode: a.errcode, errmsg: a.errmsg }); }
            continue;
          }
        }
        const a = j.op === 'add' ? await c.lock.add(j.code!, name, j.start_ms, j.end_ms)
          : j.op === 'change' ? await c.lock.change(j.pwd_id!, name, j.start_ms, j.end_ms)
          : await c.lock.remove(j.pwd_id!);
        if (a.ok) { out.done++; report.lock!.push({ id: j.id, op: j.op, ok: true, pwd_id: a.pwdId }); }
        else { out.failed++; report.lock!.push({ id: j.id, op: j.op, ok: false, errcode: a.errcode, errmsg: a.errmsg }); }
      }
      if (tests.length) {
        const recs = await c.lock.records(Math.min(...tests.map((x) => x.since_ms)));
        if (recs === null) { d.log('guest codes job: lock records read failed'); notSeen('records'); }
        else for (const x of tests) {
          const at = seenAt(x, recs);
          if (at !== null) { out.tested++; report.tests!.push({ id: x.id, seen: true, at_ms: at }); }
          else if (x.expired) report.tests!.push({ id: x.id, seen: false });
        }
      }
    }
  }

  let nudges = [...(t.nudges ?? [])];
  if (!report.lock!.length) delete report.lock;
  if (!report.tests!.length) delete report.tests;
  const r = await d.report(report); // always: it carries the lock's state
  if (!r) return { ...out, ok: false, reason: 'report_failed' };
  nudges = nudges.concat(r.nudges ?? []);
  out.alerts = nudges.length;
  if (!nudges.length) return out;

  const byReason = new Map<string, Nudge[]>();
  for (const n of nudges) byReason.set(n.reason, [...(byReason.get(n.reason) ?? []), n]);
  const sent: { reason: string; ref: string }[] = [];
  for (const [reason, list] of byReason) {
    const stays = STAY_REASONS.includes(reason) ? stayLines(list) : undefined;
    const pushed = await d.notify(reason, list.length, await nudgeKey(reason, list.map((n) => n.ref)), stays).catch(() => false);
    if (pushed) for (const n of list) sent.push({ reason, ref: n.ref });
    else d.log(`guest codes job: alert ${reason} not sent; it is tried again in an hour`);
  }
  out.alerts_sent = sent.length;
  if (sent.length && !(await d.report({ nudges_sent: sent }))) return { ...out, ok: false, reason: 'report_failed' };
  return out;
}
