// Meter guard (D-354 / D-355 / D-461): pure helpers for submit-cleaning, kept out of index.ts so they can be tested
// (importing index.ts boots Deno.serve). Nothing here throws on missing or odd input, and nothing blocks or asks the cleaner:
// every function answers with a value the report can carry, and an admin alert (system-verifier V24) does the rest.
//
// Contract: docs/meter-guard-20261202/CONTRACT.md (read_at rule, meter_notes values, who computes what).

export type ReadAtSource = 'photo_exif' | 'photo_file' | 'checkout' | 'typed';
export type MeterNote = 'photo_time_off' | 'same_as_last' | 'back_to_back' | 'late_entry';

/** The only values meter_readings.meter_notes may hold (CHECK in the migration). */
export const METER_NOTES: readonly MeterNote[] = ['photo_time_off', 'same_as_last', 'back_to_back', 'late_entry'];
/** What a client may add. late_entry is server-only: the server alone knows when the report arrives. */
const CLIENT_NOTES: readonly MeterNote[] = ['photo_time_off', 'same_as_last', 'back_to_back'];

const DAY_MS = 86_400_000;
const ISO_DAY = /^\d{4}-\d{2}-\d{2}$/;
/** A photo time older than this is a wrong camera clock or a stale file: ignored, the next source is used (same as the client). */
const PHOTO_MAX_AGE_DAYS = 400;

/** The Manila calendar day (YYYY-MM-DD) of an instant. */
export function manilaDay(ms: number): string {
  return new Date(ms + 8 * 3_600_000).toISOString().slice(0, 10);
}

/** 'YYYY-MM-DD' plus n days, as 'YYYY-MM-DD'. */
function addDays(day: string, n: number): string {
  return new Date(Date.parse(day + 'T00:00:00Z') + n * DAY_MS).toISOString().slice(0, 10);
}

/** A photo time the server will believe: a valid date, not in the future (a 5 minute clock skew is tolerated), not more than 400 days old. */
function photoMs(v: unknown, nowMs: number): number | null {
  if (typeof v !== 'string' || !v) return null;
  const t = Date.parse(v);
  return Number.isFinite(t) && t <= nowMs + 5 * 60_000 && t >= nowMs - PHOTO_MAX_AGE_DAYS * DAY_MS ? t : null;
}

/** When the meter was read (contract rule): the earliest meter photo takenAt whose source is photo_exif, else the earliest
 *  photo_file one, else the checkout day at 12:00 Manila ('checkout'), else now ('typed'). An old client sends takenAt with no
 *  takenAtSource: that is the file time, so it counts as photo_file. */
export function deriveReadAt(meta: unknown, checkoutDate: string | null | undefined, now: Date = new Date()): { readAt: string; source: ReadAtSource } {
  const nowMs = now.getTime();
  const best: Record<'photo_exif' | 'photo_file', number | null> = { photo_exif: null, photo_file: null };
  if (Array.isArray(meta)) {
    for (const m of meta) {
      if (!m || typeof m !== 'object') continue;
      const e = m as Record<string, unknown>;
      const t = photoMs(e.takenAt, nowMs);
      if (t === null) continue;
      const src = e.takenAtSource === 'photo_exif' ? 'photo_exif' : 'photo_file';
      if (best[src] === null || t < best[src]!) best[src] = t;
    }
  }
  if (best.photo_exif !== null) return { readAt: new Date(best.photo_exif).toISOString(), source: 'photo_exif' };
  if (best.photo_file !== null) return { readAt: new Date(best.photo_file).toISOString(), source: 'photo_file' };
  const co = typeof checkoutDate === 'string' ? checkoutDate.slice(0, 10) : '';
  if (ISO_DAY.test(co)) {
    const t = Date.parse(`${co}T12:00:00+08:00`);
    // a checkout day still ahead of now is not a reading time: fall through to "typed"
    if (Number.isFinite(t) && t <= nowMs) return { readAt: new Date(t).toISOString(), source: 'checkout' };
  }
  return { readAt: now.toISOString(), source: 'typed' };
}

/** The notes the server recomputes itself, never trusting the client alone. */
export function serverNotes(a: {
  readAt: string; source: ReadAtSource; checkoutDate: string | null | undefined; now?: Date;
  electricCurr: number | null; electricPrev: number | null; waterCurr: number | null; waterPrev: number | null;
  occupiedStay: boolean;
}): MeterNote[] {
  const out: MeterNote[] = [];
  const co = typeof a.checkoutDate === 'string' ? a.checkoutDate.slice(0, 10) : '';
  const t = Date.parse(a.readAt);
  // photo_time_off: a photo-derived read day outside checkout-1 .. checkout+3 (D-462: that span is normal, nothing ties the photo closer)
  if ((a.source === 'photo_exif' || a.source === 'photo_file') && ISO_DAY.test(co) && Number.isFinite(t)) {
    const d = manilaDay(t);
    if (d < addDays(co, -1) || d > addDays(co, 3)) out.push('photo_time_off');
  }
  // same_as_last: a number that did not move on a meter with an occupied stay (either meter)
  const same = (c: number | null, p: number | null) => c !== null && p !== null && p > 0 && c === p;
  if (a.occupiedStay && (same(a.electricCurr, a.electricPrev) || same(a.waterCurr, a.waterPrev))) out.push('same_as_last');
  // late_entry: server-only, the report arrives more than 3 days after the checkout (the reading day when there is no checkout)
  const nowMs = (a.now ?? new Date()).getTime();
  const base = ISO_DAY.test(co) ? co : Number.isFinite(t) ? manilaDay(t) : '';
  if (base && Date.parse(manilaDay(nowMs) + 'T00:00:00Z') - Date.parse(base + 'T00:00:00Z') > 3 * DAY_MS) out.push('late_entry');
  return out;
}

/** The final meter_notes: server notes plus the allowed client notes (meterChecks.notes), unknown values dropped, no repeats,
 *  contract order. A missing or malformed client list is the same as an empty one. */
export function mergeMeterNotes(server: readonly MeterNote[], clientNotes: unknown): MeterNote[] {
  const have = new Set<string>(server);
  if (Array.isArray(clientNotes)) {
    for (const n of clientNotes) if (typeof n === 'string' && (CLIENT_NOTES as readonly string[]).includes(n)) have.add(n);
  }
  return METER_NOTES.filter((n) => have.has(n));
}

/** The client's meterChecks.notes out of the raw payload, or [] (old clients send none). */
export function clientNotesOf(meterChecks: unknown): unknown[] {
  if (!meterChecks || typeof meterChecks !== 'object') return [];
  const n = (meterChecks as Record<string, unknown>).notes;
  return Array.isArray(n) ? n : [];
}

/** The id of the reading this one chained to: the electric neighbour first, else the water one; null when neither is known. */
export function prevReadingId(n: { prevElec?: { row?: { id?: string | null } } | null; prevWater?: { row?: { id?: string | null } } | null }): string | null {
  return n.prevElec?.row?.id ?? n.prevWater?.row?.id ?? null;
}

export { isCountedFlag } from '../_shared/meter-order.ts';

/** The columns the guard adds to a meter_readings insert. Kept apart so a failed insert (migration not applied yet) can retry without them. */
export const GUARD_COLUMNS = ['read_at', 'read_at_source', 'prev_reading_id', 'meter_notes'] as const;

/** The same insert row without the guard columns. */
export function withoutGuardColumns<T extends Record<string, unknown>>(row: T): Omit<T, typeof GUARD_COLUMNS[number]> {
  const copy: Record<string, unknown> = { ...row };
  for (const c of GUARD_COLUMNS) delete copy[c];
  return copy as Omit<T, typeof GUARD_COLUMNS[number]>;
}

/** True when an insert error is the database not knowing a guard column yet (SQL not applied before the function). */
export function isMissingGuardColumn(err: { code?: string; message?: string } | null | undefined): boolean {
  if (!err) return false;
  const msg = String(err.message ?? '');
  return (err.code === '42703' || err.code === 'PGRST204' || /column/i.test(msg)) && GUARD_COLUMNS.some((c) => msg.includes(c));
}

type InsertErr = { code?: string; message?: string } | null | undefined;
type InsertRes = { data?: { id?: string }[] | null; error?: InsertErr };

/** True when the insert came back as a database or PostgREST error response (it carries a code): the statement was rolled back, so a
 *  retry cannot double-insert. A network failure has no code and may have reached the database, so it is never retried. */
export function isDatabaseErrorResponse(err: InsertErr): boolean {
  return !!err && typeof err.code === 'string' && err.code !== '';
}

/** The meter_readings insert with one safety net: any database error response (a missing guard column before the SQL is applied, or
 *  a failed guard value such as a prev_reading_id that no longer exists) is retried without the guard columns, so the reading is
 *  never lost to the guard. A prev_reading_id foreign key failure first drops only that column, so read_at and the notes stay. A thrown error or a network failure is NOT retried (the first attempt may have landed). */
export async function insertMeterReading<T extends Record<string, unknown>>(
  insert: (row: T | Omit<T, typeof GUARD_COLUMNS[number]>) => PromiseLike<InsertRes>,
  row: T,
): Promise<{ res: InsertRes; guardColumns: boolean; retried: boolean }> {
  const first = await insert(row);
  if (!isDatabaseErrorResponse(first.error)) return { res: first, guardColumns: true, retried: false };
  if (first.error?.code === '23503' && String(first.error.message ?? '').includes('prev_reading_id')) {
    const { prev_reading_id: _drop, ...rest } = row;
    const second = await insert(rest as unknown as T);
    if (!isDatabaseErrorResponse(second.error)) return { res: second, guardColumns: true, retried: true };
  }
  return { res: await insert(withoutGuardColumns(row)), guardColumns: false, retried: true };
}
