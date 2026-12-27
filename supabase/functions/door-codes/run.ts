// door-codes: one pass, every 5 minutes (pg_cron job door-codes-5m). The database decides; this file only talks to TTLock and passes the answers back.
//   1. door_codes_tick_v1: booking changes, direct stays' codes, the lock work list, the tests to look for, the admin alerts claimed.
//   2. Every run (also while lock_writes is false): sign in to TTLock and read the lock list (battery). Read-only. The gateway list and the records for
//      the last entry only when the database says they are due (tick.reads: hourly; the gateway every 15 minutes while it is not online), so the job
//      stays well under TTLock's free 30,000 calls a month: about 2 x 288 x 31 = 17,856 + 744 + 744 = 19,344, plus lock writes and waiting tests,
//      plus (adopt only, below) the passcode list hourly while a code waits for the lock (the database lists it hourly, or at once when just set): + 744.
//   3. Only when app_settings door_codes.lock_writes is true: delete / add / change the guest codes.
//      When it is false no code is written to the lock, whatever the work list says.
//      ADOPT ONLY (lock_writes false; owner 24 Dec "Yes, live with codes"): the database lists the codes recorded in the app that wait for the lock
//      (tick.adopt). The lock's passcode list is read (only when that list is not empty). A code whose digits are already on the lock as a timed code
//      whose name carries this guest's first name goes back as adopted with that passcode's id and the lock's own start/end (hand: true); the
//      database marks it on the lock and keeps that window (set by hand) until the stay's dates change. Nothing is added, changed or deleted.
//      Anything else (not there, another name, a permanent code, twice, the list not read) goes back as nothing: the code stays pending.
//      Tests: the lock records are read for a Test of a code on the lock (read-only, also while lock_writes is false).
//      Before an add the lock's passcode list is read (once a run, only when there is an add). The same digits already on the lock (set there by hand):
//        a timed code whose name carries this guest's first name is ADOPTED: kept, no second copy; its start/end move to the stay's window only if
//        they differ; its id goes back (adopted). Under any other name (another stay, a family or permanent code): CLASH, nothing is added or
//        changed, no new code is drawn, and the database raises code_clash for admin. When the list cannot be read no add is tried this run.
//   4. door_codes_report_v1: what TTLock answered and the lock's state (it may claim more alerts: a failure, a refused duplicate, a test not seen,
//      battery_low at or under 30% once per drop, lock_unreachable after 30 minutes down once, lock_back once on recovery).
//   5. The alerts, one push per reason to owner/admin phones through notify-staff-inbox; then report which went.
//   SAFEGUARDS (door_code_safeguards_20270206, owner 25 Dec: nothing leaves without an admin): adds and changes go before deletes (a code replaced by
//   Change the code comes off only once the new one is on: the database holds that delete back); the records read for the last entry also give the
//   uses of the codes the database names (tick.uses: entries back as {id, at_ms}, door_codes_report_v3; no extra call); while lock_writes is off a
//   code whose window changed in the app (a later check-out set by hand in the TTLock app) is looked for in the passcode list (tick.verify) and goes
//   back as a change done when the lock has that window. The report goes to v3, then v2, then v1 (whichever is applied).
//   An add that adopts a passcode whose delete (a removed row of the same stay, same digits) waits in the same run takes it over: that delete goes back as
//   done with no TTLock call, so the adopted code is never deleted straight after (no lockout).
//   DOOR LOCK CODES (door_lock_codes_20270206, owner 25 Dec: "What's in the lock is superior than any list"): when the database asks (tick.reads.list:
//   hourly, every 15 minutes while a code for a check-in within 48 h is not in the list, at once after a typed code or "Check the lock"), the lock's
//   passcode list is read whole (every page; null when not read whole) and sent to door_codes_report_v4 as {list: {ok, entries}} ({ok: false} when it could
//   not be read: the database then changes nothing). The database compares the digits, keeps them only for an entry tied to a stay, links typed codes by
//   digits (permanent entries included) and raises the alerts. A code just tied to its entry gets one records read for its use history (tick.backfill,
//   {backfill: [{id, at_ms}]}). The adopt-only step is not used by that database (its adopt list is empty). GUARD: a change or delete for an entry the
//   database protects (tick.protect: house, unsorted, no end date) is never sent to TTLock, whatever the job list says.
// Never opens the door. No code, name or phone is logged or returned: counts only.
import { cleanMsg, type Connected, type DoorRec, type LockPasscode, type LockRecord } from './ttlock.ts';

/** start_ms / end_ms: the window the database worked out (door_code_window_v1, owner 24 Dec: from the earlier of unit ready and the check-in time, never
 *  before the earlier guest's check-out, ready on an earlier day waiting for check-in day 00:00, or at once after Allow check-in now or a cleaner's test;
 *  to the stay's own check-out, its agreed late check-out included). The code is added ahead with the check-in start; unit ready, its undo, Allow and a
 *  test move the start with one change (op 'change', changeType 2). Sent to TTLock as given; this file never moves them. */
export type Job = { id: string; op: 'add' | 'change' | 'delete'; code: string | null; name: string | null; start_ms: number; end_ms: number; pwd_id: number | null };
export type TestCheck = { id: string; code: string; since_ms: number; expired: boolean };
export type Nudge = { reason: string; ref: string; stay_uid: string | null };
/** Which read-only reads this run makes (door_lock_reads_v1). Left out = both (an older database). */
export type Reads = { gateway?: boolean; entry?: boolean; list?: boolean };
/** A code recorded in the app that waits for the lock, looked for on the lock while lock_writes is false (adopt only). name = its lock name (first name first). */
export type AdoptCheck = { id: string; code: string; name: string | null };
/** door_code_safeguards: a code on the lock whose window changed in the app while lock_writes is off (a later check-out, set by hand in the TTLock app):
 *  look for that passcode id with this window on the lock (read-only). */
export type VerifyCheck = { id: string; pwd_id: number; start_ms: number; end_ms: number };
/** door_code_safeguards: the codes whose uses are looked for in the records read for the last entry (hourly). */
export type UseCheck = { id: string; code: string };
/** door_lock_codes: a code just tied to its lock entry: its use history from since_ms (one records read for all of them). */
export type BackfillCheck = { id: string; code: string; since_ms: number };
export type Tick = { ok: boolean; enabled: boolean; lock_writes: boolean; jobs: Job[]; tests: TestCheck[]; nudges: Nudge[]; reads?: Reads; adopt?: AdoptCheck[];
  verify?: VerifyCheck[]; uses?: UseCheck[]; backfill?: BackfillCheck[]; protect?: number[] };
/** door_lock_codes: one entry of the lock's passcode list as the database takes it (door_codes_report_v4). */
export type ListEntry = { id: number; name: string; type: number; start_ms: number; end_ms: number; code: string };
/** hand + start_ms/end_ms: an adopt-only answer (lock_writes false): the lock's own window, kept as set by hand. */
export type LockResult = { id: string; op: Job['op']; ok: boolean; pwd_id?: number | null; errcode?: number | null; errmsg?: string | null; adopted?: true; clash?: true;
  hand?: true; start_ms?: number; end_ms?: number; verified?: true };
/** The lock's state from this run's read-only reads (door_lock_status_put_v1). ok = signed in and the lock read. */
export type LockStatus = {
  ok: boolean; step?: 'secrets' | 'sign_in' | 'lock'; errcode?: number | null;
  battery?: number | null; gateway_online?: boolean | null; entry_read?: boolean; last_entry_at_ms?: number | null; last_entry_type?: string | null;
};
export type Report = { lock?: LockResult[]; tests?: { id: string; seen: boolean; at_ms?: number }[]; nudges_sent?: { reason: string; ref: string }[]; status?: LockStatus;
  /** door_code_safeguards (door_codes_report_v3): successful entries with a code, for its 'entry' history and last use. Never digits. */
  entries?: { id: string; at_ms: number }[];
  /** door_lock_codes (door_codes_report_v4): the lock's passcode list read whole, or {ok: false}; the use history of codes just tied to their entry. */
  list?: { ok: true; entries: ListEntry[] } | { ok: false }; backfill?: { id: string; at_ms: number[] }[] };

export type Deps = {
  tick: () => Promise<Tick | null>;                                // null = the read failed
  report: (r: Report) => Promise<{ nudges: Nudge[] } | null>;      // null = the write failed
  /** door_app_r2: the Door activity lines of this run's record read. Its failure never changes the job's answer. */
  records?: (r: DoorRec[]) => Promise<void>;
  connect: () => Promise<Connected>;
  /** lockWrites: whether this run's lock writes are on (the push words for a held check-out say whether the lock keeps it) */
  notify: (reason: string, n: number, key: string, lockWrites: boolean) => Promise<boolean>;
  nowMs: () => number;
  /** A confirmed stay checks in today (Manila); a failed read is true, so no alert is lost. */
  arrivalToday: () => Promise<boolean>;
  log: (m: string) => void;
};
export type Summary = {
  ok: boolean; reason?: string; skipped?: string; lock_writes?: boolean;
  jobs: number; done: number; failed: number; tests: number; tested: number; alerts: number; alerts_sent: number; sign_in?: string;
  connected?: boolean; battery?: number | null;
  /** adopt only (lock_writes false): codes looked for on the lock, and found there (set by hand) */
  adopt_checked?: number; adopted?: number;
  /** when the lock's passcode list was read: how many passcodes, and a short hash of their ids (never digits or names), so runs can be compared */
  lock_codes?: number; lock_codes_ids?: string;
  /** door_code_safeguards: code uses found in the records; codes whose new window was found on the lock (lock_writes off) */
  entries?: number; verified?: number;
  /** door_lock_codes: the passcode list read for the database (true / false = could not be read whole); codes whose history was read; jobs the guard held */
  list_read?: boolean; backfilled?: number; protected_skipped?: number;
};
/** A short hash of the passcode ids on the lock (sorted), to tell whether the list changed between runs. No digits, no names. */
export async function idsKey(list: LockPasscode[]): Promise<string> {
  const h = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(list.map((p) => p.id).sort((a, b) => a - b).join(','))));
  return [...h.slice(0, 6)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

const CODE = /^[0-9]{4,9}$/;
const empty = (): Summary => ({ ok: true, jobs: 0, done: 0, failed: 0, tests: 0, tested: 0, alerts: 0, alerts_sent: 0 });

/** 20:00 to 06:00 in Manila (UTC+8, no daylight saving). */
export const isNight = (ms: number): boolean => { const h = new Date(ms + 8 * 3_600_000).getUTCHours(); return h >= 20 || h < 6; };
/** A guest in the house, or arriving within a day, can stand at a closed door: these never wait. */
export const LOCKOUT: readonly string[] = ['lock_code_missing', 'lock_code_ends_early', 'lock_code_unclear', 'late_not_on_lock', 'lock_failed', 'checkout_recent_use'];

/** The push claim key: the reason and a short hash of the alerts it carries, so the same batch is never pushed twice. */
export async function nudgeKey(reason: string, refs: string[]): Promise<string> {
  const h = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode([...refs].sort().join('\n'))));
  return `${reason}:${[...h.slice(0, 8)].map((b) => b.toString(16).padStart(2, '0')).join('')}`;
}

/** Words of a name, lower case, letters only (so "Samuel 18-19 Dec" and "samuel" share "samuel"). */
const words = (s: string) => s.toLowerCase().normalize('NFKD').replace(/\p{M}/gu, '').replace(/[^\p{L}\s]/gu, ' ').split(/\s+/).filter(Boolean);
/** A timed code: TTLock's period type (3), or a type that is not one-time (1), permanent (2) or delete (4) with a start and an end (a custom code set
 *  by hand with a window may list under another type number). */
const timed = (p: LockPasscode) => p.type === 3 || (![1, 2, 4].includes(p.type) && p.startMs > 0 && p.endMs > p.startMs);
/** What to do with an add whose digits may already be on the lock: add (not there), adopt (a timed code for this guest), or clash. */
export function onLockMatch(j: Job, list: LockPasscode[]): { kind: 'add' } | { kind: 'adopt'; p: LockPasscode } | { kind: 'clash' } {
  const same = list.filter((p) => p.code === j.code);
  if (!same.length) return { kind: 'add' };
  const first = words(j.name ?? '')[0];
  const mine = same.length === 1 && timed(same[0]) && !!first && first !== 'guest' && words(same[0].name).includes(first);
  return mine ? { kind: 'adopt', p: same[0] } : { kind: 'clash' };
}

/** The push reason of an alert: a tight turnover's checkout_recent_use (ref ending :tight) pushes as checkout_tight (its own words); the rest as they are. */
export const pushReason = (n: Nudge): string => (n.reason === 'checkout_recent_use' && n.ref.endsWith(':tight') ? 'checkout_tight' : n.reason);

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
  // lock_writes false: no job reaches TTLock, even if the list is not empty
  const allJobs = out.lock_writes ? (t.jobs ?? []).filter((j) => j.op === 'delete' ? j.pwd_id != null : j.op === 'change' ? j.pwd_id != null : j.op === 'add' && CODE.test(j.code ?? '')) : [];
  // DOOR LOCK CODES GUARD: never a change or delete of an entry the database protects (house, unsorted, no end date)
  const protect = new Set((t.protect ?? []).filter((x) => Number.isFinite(x)));
  const jobs = allJobs.filter((j) => j.op === 'add' || !protect.has(j.pwd_id!));
  if (jobs.length < allJobs.length) { out.protected_skipped = allJobs.length - jobs.length; d.log(`guest codes job: ${out.protected_skipped} job(s) for protected lock entries not sent`); }
  // a Test only reads the lock records (read-only), so it is looked for also while lock_writes is false (a code adopted from the lock can be tested)
  const tests = (t.tests ?? []).filter((x) => CODE.test(x.code ?? ''));
  // adopt only: never with lock_writes on (then an add adopts on its own, above the add)
  const adopt = out.lock_writes || t.reads?.list !== undefined ? [] : (t.adopt ?? []).filter((a) => CODE.test(a.code ?? ''));
  const verify = out.lock_writes ? [] : (t.verify ?? []).filter((v) => Number.isFinite(v.pwd_id) && v.end_ms > v.start_ms);
  const uses = (t.uses ?? []).filter((u) => CODE.test(u.code ?? ''));
  // door_code_safeguards: adds and changes first, deletes last (the database orders them so; a replaced code comes off only once its new one is on)
  jobs.sort((a, b) => (a.op === 'delete' ? 1 : 0) - (b.op === 'delete' ? 1 : 0));
  out.jobs = jobs.length; out.tests = tests.length;

  const report: Report = { lock: [], tests: [] };
  const seen: DoorRec[] = []; // Door activity: the lines of the last-entry read, no extra lock call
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
      const entry = await c.lock.lastEntry(seen);
      Object.assign(st, { entry_read: true, last_entry_at_ms: entry?.at ?? null, last_entry_type: entry?.type ?? null });
      // door_code_safeguards: the uses of the codes the database named, from this same read (no extra call); ids and times only
      if (entry?.uses?.length && uses.length) {
        const byCode = new Map(uses.map((u) => [u.code, u.id]));
        const found = entry.uses.filter((x) => byCode.has(x.code)).slice(0, 50).map((x) => ({ id: byCode.get(x.code)!, at_ms: x.at }));
        if (found.length) { report.entries = found; out.entries = found.length; }
      }
    }
    report.status = st;
    out.connected = st.gateway_online !== false;
    out.battery = c.lock.info.battery;
    if (st.gateway_online === false) d.log('guest codes job: the lock gateway is offline');
  }
  // adopt only (lock_writes false): the lock's passcode list, read once, only when a code waits; nothing is written to the lock here
  let shared: LockPasscode[] | null | undefined; // the passcode list, read at most once a run while lock_writes is off
  const readList = async () => (shared === undefined ? (shared = c.ok ? await c.lock.passcodes() : null) : shared);
  if (adopt.length) {
    out.adopt_checked = adopt.length; out.adopted = 0;
    const list = await readList();
    if (c.ok && list === null) d.log('guest codes job: the lock passcode list could not be read; the waiting codes stay pending');
    if (list) { out.lock_codes = list.length; out.lock_codes_ids = await idsKey(list); }
    if (list) for (const a of adopt) {
      const m = onLockMatch({ id: a.id, op: 'add', code: a.code, name: a.name, start_ms: 0, end_ms: 0, pwd_id: null }, list);
      if (m.kind !== 'adopt' || !(m.p.startMs > 0 && m.p.endMs > m.p.startMs)) continue; // stays pending
      out.adopted++;
      report.lock!.push({ id: a.id, op: 'add', ok: true, pwd_id: m.p.id, adopted: true, hand: true, start_ms: m.p.startMs, end_ms: m.p.endMs });
    }
  }
  // door_code_safeguards verify (lock_writes off): the same passcode id with the window the app now has (within a minute), set by hand in the TTLock app,
  // goes back as a change done (the database marks it on the lock). Read-only; anything else goes back as nothing (late_not_on_lock keeps asking).
  if (verify.length) {
    const list = await readList();
    out.verified = 0;
    if (list) for (const v of verify) {
      const p = list.find((x) => x.id === v.pwd_id);
      if (!p || Math.abs(p.startMs - v.start_ms) > 60_000 || Math.abs(p.endMs - v.end_ms) > 60_000) continue;
      out.verified++;
      report.lock!.push({ id: v.id, op: 'change', ok: true, pwd_id: v.pwd_id, verified: true });
    }
  }
  // DOOR LOCK CODES: the lock's passcode list for the database (read whole or not at all); the history read for codes just tied to their entry
  if (t.reads?.list === true) {
    const list = await readList();
    out.list_read = list !== null;
    if (list) {
      out.lock_codes = list.length; out.lock_codes_ids = await idsKey(list);
      report.list = { ok: true, entries: list.map((p) => ({ id: p.id, name: p.name.slice(0, 100), type: p.type, start_ms: p.startMs, end_ms: p.endMs, code: p.code })) };
    } else {
      report.list = { ok: false };
      if (c.ok) d.log('guest codes job: the lock passcode list could not be read whole; nothing is decided from it');
    }
  }
  const backfill = (t.backfill ?? []).filter((b) => CODE.test(b.code ?? '') && Number.isFinite(b.since_ms)).slice(0, 5);
  if (backfill.length && c.ok) {
    const recs = await c.lock.records(Math.min(...backfill.map((b) => b.since_ms)));
    if (recs === null) d.log('guest codes job: the history read failed; tried again on a later pass');
    else {
      report.backfill = backfill.map((b) => ({ id: b.id, at_ms: [...new Set(recs.filter((r) => r.type === 4 && r.success && r.code === b.code && r.lockDate >= b.since_ms - 60_000)
        .map((r) => r.lockDate))].sort((x, y) => x - y).slice(0, 300) }));
      out.backfilled = backfill.length;
    }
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
      const list = jobs.some((j) => j.op === 'add') ? await readList() : [];  // one read a run, shared with the list read
      if (list === null) d.log('guest codes job: the lock passcode list could not be read; no code is added this run');
      else if (jobs.some((j) => j.op === 'add')) { out.lock_codes = list.length; out.lock_codes_ids = await idsKey(list); }
      // LOCKOUT GUARD: a removed row's delete still waiting in this run for the very passcode an add adopts (the same digits, the same guest) must not
      // run after the adopt, or the lock is left with no code while the app says on the lock. The new row takes the passcode over; that delete goes back
      // as done without a TTLock call. If the adopt fails, the delete waits too (the old code stays on the lock; both are tried again next pass).
      const delByPwd = new Map(jobs.filter((j) => j.op === 'delete').map((j) => [j.pwd_id!, j]));
      const settled = new Set<string>();
      for (const j of jobs) {
        if (settled.has(j.id)) continue;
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
            const old = delByPwd.get(m.p.id);
            if (old) settled.add(old.id);
            if (a.ok) {
              out.done++; report.lock!.push({ id: j.id, op: 'add', ok: true, pwd_id: m.p.id, adopted: true });
              if (old) { out.done++; report.lock!.push({ id: old.id, op: 'delete', ok: true, pwd_id: null }); }
            } else {
              out.failed++; report.lock!.push({ id: j.id, op: 'add', ok: false, errcode: a.errcode, errmsg: a.errmsg });
              if (old) out.jobs--; // stays pending, as the add
            }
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
  // the door activity is stored after the alerts, so a slow store never holds one back
  const save = async () => {
    if (!seen.length || !d.records) return;
    // a house code is named from the lock's own list when this run read it; the digits of a named line still go only for the database's guest match
    const names = new Map((shared ?? []).map((p) => [p.code, cleanMsg(p.name)]));
    await d.records(seen.map((x) => (x.code && names.get(x.code) ? { ...x, name: names.get(x.code)! } : x))).catch(() => d.log('guest codes job: door activity not saved'));
  };
  try {
    if (!r) return { ...out, ok: false, reason: 'report_failed' };
    nudges = nudges.concat(r.nudges ?? []);
    out.alerts = nudges.length;
    if (!nudges.length) return out;

    // one push per reason; a checkout_recent_use for a tight turnover (ref ...:tight: no hold, the code ended on the clock) has its own words. A held
    // check-out's checkout_recent_use (kept up to six hours, ending by itself: owner 25 Dec 08:17) comes once; the database makes no hourly repeat of it
    const byReason = new Map<string, Nudge[]>();
    for (const n of nudges) { const k = pushReason(n); byReason.set(k, [...(byReason.get(k) ?? []), n]); }
    const sent: { reason: string; ref: string }[] = [];
    // Lloyd 2026-12-27: from 20:00 to 06:00 an alert waits, unless a guest arrives that day or a guest can be locked out. A waiting alert stays unsent, so the
    // database gives it again each hour and it goes out after 06:00. A failed read counts as an arrival: the alert goes.
    const waits = isNight(d.nowMs()) && [...byReason.keys()].some((k) => !LOCKOUT.includes(k)) && !(await d.arrivalToday().catch(() => true));
    for (const [reason, list] of byReason) {
      if (waits && !LOCKOUT.includes(reason)) continue;
      const pushed = await d.notify(reason, list.length, await nudgeKey(reason, list.map((n) => n.ref)), out.lock_writes === true).catch(() => false);
      if (pushed) for (const n of list) sent.push({ reason: n.reason, ref: n.ref });
      else d.log(`guest codes job: alert ${reason} not sent; it is tried again in an hour`);
    }
    out.alerts_sent = sent.length;
    if (sent.length && !(await d.report({ nudges_sent: sent }))) return { ...out, ok: false, reason: 'report_failed' };
    return out;
  } finally { await save(); }
}
