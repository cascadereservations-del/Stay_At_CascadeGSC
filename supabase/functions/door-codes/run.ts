// door-codes: one pass, every 5 minutes (pg_cron job door-codes-5m). The database decides; this file only talks to TTLock and passes the answers back.
//   1. door_codes_tick_v1: booking changes, direct stays' codes, the lock work list, the tests to look for, the admin alerts claimed.
//   2. Every run (also while lock_writes is false): sign in to TTLock and read the lock's state: battery, gateway online, last entry. Read-only.
//   3. Only when app_settings door_codes.lock_writes is true: delete / add / change the guest codes, read the lock records for tests.
//      When it is false no code is written to the lock, whatever the work list says.
//   4. door_codes_report_v1: what TTLock answered and the lock's state (it may claim more alerts: a failure, a refused duplicate, a test not seen,
//      battery_low at or under 30% once per drop, lock_unreachable after 30 minutes down once, lock_back once on recovery).
//   5. The alerts, one push per reason to owner/admin phones through notify-staff-inbox; then report which went.
// Never opens the door. No code, name or phone is logged or returned: counts only.
import type { Connected, LockRecord } from './ttlock.ts';

export type Job = { id: string; op: 'add' | 'change' | 'delete'; code: string | null; name: string | null; start_ms: number; end_ms: number; pwd_id: number | null };
export type TestCheck = { id: string; code: string; since_ms: number; expired: boolean };
export type Nudge = { reason: string; ref: string; stay_uid: string | null };
export type Tick = { ok: boolean; enabled: boolean; lock_writes: boolean; jobs: Job[]; tests: TestCheck[]; nudges: Nudge[] };
export type LockResult = { id: string; op: Job['op']; ok: boolean; pwd_id?: number | null; errcode?: number | null; errmsg?: string | null };
/** The lock's state from this run's read-only reads (door_lock_status_put_v1). ok = signed in and the lock read. */
export type LockStatus = {
  ok: boolean; step?: 'secrets' | 'sign_in' | 'lock'; errcode?: number | null;
  battery?: number | null; gateway_online?: boolean | null; last_entry_at_ms?: number | null; last_entry_type?: string | null;
};
export type Report = { lock?: LockResult[]; tests?: { id: string; seen: boolean; at_ms?: number }[]; nudges_sent?: { reason: string; ref: string }[]; status?: LockStatus };

export type Deps = {
  tick: () => Promise<Tick | null>;                                // null = the read failed
  report: (r: Report) => Promise<{ nudges: Nudge[] } | null>;      // null = the write failed
  connect: () => Promise<Connected>;
  notify: (reason: string, n: number, key: string) => Promise<boolean>;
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
    const gw = await c.lock.gatewayOnline();
    const entry = await c.lock.lastEntry();
    report.status = { ok: true, battery: c.lock.info.battery, gateway_online: gw, last_entry_at_ms: entry?.at ?? null, last_entry_type: entry?.type ?? null };
    out.connected = gw !== false;
    out.battery = c.lock.info.battery;
    if (gw === false) d.log('guest codes job: the lock gateway is offline');
  }
  if (jobs.length || tests.length) {
    if (!c.ok) {
      for (const j of jobs) report.lock!.push({ id: j.id, op: j.op, ok: false, errcode: c.errcode, errmsg: `${c.step === 'lock' ? 'Lock' : 'Sign-in'} failed${c.errmsg ? `: ${c.errmsg}` : ''}` });
      out.failed = jobs.length;
    } else {
      for (const j of jobs) {
        const name = (j.name ?? 'Guest').slice(0, 60);
        const a = j.op === 'add' ? await c.lock.add(j.code!, name, j.start_ms, j.end_ms)
          : j.op === 'change' ? await c.lock.change(j.pwd_id!, name, j.start_ms, j.end_ms)
          : await c.lock.remove(j.pwd_id!);
        if (a.ok) { out.done++; report.lock!.push({ id: j.id, op: j.op, ok: true, pwd_id: a.pwdId }); }
        else { out.failed++; report.lock!.push({ id: j.id, op: j.op, ok: false, errcode: a.errcode, errmsg: a.errmsg }); }
      }
      if (tests.length) {
        const recs = await c.lock.records(Math.min(...tests.map((x) => x.since_ms)));
        if (recs === null) d.log('guest codes job: lock records read failed');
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
    const pushed = await d.notify(reason, list.length, await nudgeKey(reason, list.map((n) => n.ref))).catch(() => false);
    if (pushed) for (const n of list) sent.push({ reason, ref: n.ref });
    else d.log(`guest codes job: alert ${reason} not sent; it is tried again in an hour`);
  }
  out.alerts_sent = sent.length;
  if (sent.length && !(await d.report({ nudges_sent: sent }))) return { ...out, ok: false, reason: 'report_failed' };
  return out;
}
