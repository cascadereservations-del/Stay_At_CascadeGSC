// cascade-core stay-times (2027-01-17, release stay_times_fees_20270117). Early check-in / late check-out, pure helpers.
// The database owns the window (stay_time_quote_v1) and writes the fee lines on confirm; these helpers read its answer,
// check a guest's pick against it and work out the fee shown before the booking is sent. Times are Manila "HH:MM", 24 h.

export type HouseTimes = { check_in: string; check_out: string };
export const HOUSE_DEFAULT: HouseTimes = { check_in: '14:00', check_out: '12:00' };

/** stay_time_quote_v1's answer, as the edge functions get it. Times come back as "HH:MM:SS". */
export type StayWindow = {
  early_open: boolean; late_open: boolean; earliest_in: string; latest_out: string;
  check_in: string; check_out: string; early_max_hours: number; late_max_hours: number;
  early_fee_per_hour: number; late_fee_per_hour: number;
};

const HM = /^([01]\d|2[0-3]):([0-5]\d)(?::[0-5]\d)?$/;

/** "14:00", "14:00:00" -> minutes after midnight; anything else -> null. */
export function minutesOf(t: unknown): number | null {
  const m = HM.exec(String(t ?? '').trim());
  return m ? Number(m[1]) * 60 + Number(m[2]) : null;
}
const hm = (mins: number) => `${String(Math.floor(mins / 60)).padStart(2, '0')}:${String(mins % 60).padStart(2, '0')}`;

/** app_settings.house_times -> both times as "HH:MM", falling back per key to 14:00 / 12:00. */
export function houseTimes(value: unknown): HouseTimes {
  const v = (value && typeof value === 'object') ? value as Record<string, unknown> : {};
  const ci = minutesOf(v.check_in), co = minutesOf(v.check_out);
  return { check_in: ci === null ? HOUSE_DEFAULT.check_in : hm(ci), check_out: co === null ? HOUSE_DEFAULT.check_out : hm(co) };
}

/** The stay's own time when it has one, else the house time, as "HH:MM". */
export function effectiveTime(own: unknown, house: string): string {
  const m = minutesOf(own);
  return m === null ? house : hm(m);
}

/** Hours before the house check-in (early) or after the house check-out (late); 0 when not early or late. */
export function extraHours(time: unknown, house: HouseTimes, kind: 'early' | 'late'): number {
  const t = minutesOf(time);
  if (t === null) return 0;
  const diff = kind === 'early' ? (minutesOf(house.check_in) ?? 840) - t : t - (minutesOf(house.check_out) ?? 720);
  return Math.max(diff, 0) / 60;
}

/** "early" / "late" when the stay's own time differs from the house time that way, else null. */
export function timeLabel(own: unknown, house: HouseTimes, kind: 'arrival' | 'departure'): 'early' | 'late' | null {
  return extraHours(own, house, kind === 'arrival' ? 'early' : 'late') > 0 ? (kind === 'arrival' ? 'early' : 'late') : null;
}

/**
 * Airbnb confirmation mail times ("2:00 PM", "11:00 AM", "Noon", "14:00") -> "HH:MM", else null.
 * The Apps Script passes the text it found next to "Check-in" / "Checkout"; anything that is not a clock time is ignored.
 */
export function parseAirbnbTime(text: unknown): string | null {
  const s = String(text ?? '').trim().toLowerCase().replace(/\s+/g, ' ');
  if (!s) return null;
  if (/^(12 ?)?noon$/.test(s)) return '12:00';
  if (/^midnight$/.test(s)) return '00:00';
  const m = /^(\d{1,2})(?::(\d{2}))? ?([ap])\.? ?m\.?$/.exec(s);
  if (m) {
    const h = Number(m[1]), mi = Number(m[2] ?? '0');
    if (h < 1 || h > 12 || mi > 59) return null;
    return hm(((h % 12) + (m[3] === 'p' ? 12 : 0)) * 60 + mi);
  }
  const n = minutesOf(s);
  return n === null ? null : hm(n);
}

export type GuestPick = { ok: true; arrive: string | null; leave: string | null } | { ok: false; field: 'arrive_time' | 'leave_time'; reason: string };

/**
 * A guest's optional arrive/leave picks (whole hours, "HH:00") against the window. Empty or the house time means no change (null).
 * Early needs the early side open and no more than the cap; late the same on its side.
 */
export function checkGuestPick(arrive: unknown, leave: unknown, w: StayWindow): GuestPick {
  const house: HouseTimes = { check_in: effectiveTime(w.check_in, HOUSE_DEFAULT.check_in), check_out: effectiveTime(w.check_out, HOUSE_DEFAULT.check_out) };
  const one = (v: unknown, kind: 'early' | 'late'): string | null | { reason: string } => {
    if (v === undefined || v === null || v === '') return null;
    if (typeof v !== 'string' || !/^([01]\d|2[0-3]):00$/.test(v)) return { reason: 'Pick a whole hour, like 12:00.' };
    const h = extraHours(v, house, kind);
    const back = kind === 'early' ? minutesOf(v)! > minutesOf(house.check_in)! : minutesOf(v)! < minutesOf(house.check_out)!;
    if (back) return { reason: kind === 'early' ? `Check-in starts at ${house.check_in}; pick ${house.check_in} or earlier.` : `Check-out is at ${house.check_out}; pick ${house.check_out} or later.` };
    if (h === 0) return null;
    const open = kind === 'early' ? w.early_open : w.late_open;
    if (!open) return { reason: kind === 'early' ? 'Early check-in is not available: another guest checks out that day.' : 'Late check-out is not available: another guest checks in that day.' };
    const cap = kind === 'early' ? w.early_max_hours : w.late_max_hours;
    if (h > cap) return { reason: kind === 'early' ? `Early check-in is up to ${cap} h (from ${effectiveTime(w.earliest_in, house.check_in)}).` : `Late check-out is up to ${cap} h (until ${effectiveTime(w.latest_out, house.check_out)}).` };
    return v;
  };
  const a = one(arrive, 'early');
  if (a && typeof a === 'object') return { ok: false, field: 'arrive_time', reason: a.reason };
  const l = one(leave, 'late');
  if (l && typeof l === 'object') return { ok: false, field: 'leave_time', reason: l.reason };
  return { ok: true, arrive: a as string | null, leave: l as string | null };
}

export type StayTimeFee = { early_hours: number; late_hours: number; early_fee: number; late_fee: number; total: number };

/** Hours x the per-hour price, the same sum the confirm hook writes as fee lines. */
export function stayTimeFee(arrive: string | null, leave: string | null, w: StayWindow): StayTimeFee {
  const house: HouseTimes = { check_in: effectiveTime(w.check_in, HOUSE_DEFAULT.check_in), check_out: effectiveTime(w.check_out, HOUSE_DEFAULT.check_out) };
  const early_hours = extraHours(arrive, house, 'early'), late_hours = extraHours(leave, house, 'late');
  // Rounded down to the peso, like _folio_floor_v1 on the lines the confirm hook writes.
  const early_fee = Math.floor(early_hours * (Number(w.early_fee_per_hour) || 0));
  const late_fee = Math.floor(late_hours * (Number(w.late_fee_per_hour) || 0));
  return { early_hours, late_hours, early_fee, late_fee, total: early_fee + late_fee };
}

type RpcClient = { rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<{ data: unknown; error: unknown }> };

/** stay_time_quote_v1 for the dates, or null (no window, or the call failed: callers then offer house times only). */
export async function loadStayWindow(db: RpcClient, checkin: string, checkout: string): Promise<StayWindow | null> {
  const { data, error } = await db.rpc('stay_time_quote_v1', { p_checkin: checkin, p_checkout: checkout });
  if (error || !data || typeof data !== 'object') return null;
  return data as StayWindow;
}

const clock12 = (t: string) => { const [h, m] = t.split(':').map(Number); return `${h % 12 === 0 ? 12 : h % 12}:${String(m).padStart(2, '0')} ${h >= 12 ? 'PM' : 'AM'}`; };

/** "1:00 PM (late check-out)" or "12:00 PM": the check-out time as the cleaning messages show it. */
export function checkoutText(own: unknown, house: HouseTimes): string {
  const t = effectiveTime(own, house.check_out);
  return timeLabel(own, house, 'departure') ? `${clock12(t)} (late check-out)` : clock12(t);
}

// deno-lint-ignore no-explicit-any
type TableClient = { from: (relation: string) => any };

/**
 * The check-out time of the stay that left on `date` (its own, else the house time), for the cleaning messages.
 * Reads house_times and the confirmed Airbnb / direct row leaving that day; a failed read gives the house time (or 12:00).
 */
export async function loadCheckoutText(db: TableClient, propertyId: string, date: string): Promise<string> {
  let houseValue: unknown = null, own: unknown = null;
  try {
    const [hs, cal] = await Promise.all([
      db.from('app_settings').select('value').eq('key', 'house_times').maybeSingle(),
      db.from('calendar_events').select('checkout_time').eq('property_id', propertyId).eq('status', 'confirmed')
        .in('source', ['airbnb', 'direct']).eq('checkout_date', date).limit(1),
    ]);
    houseValue = hs?.data?.value ?? null;
    own = Array.isArray(cal?.data) ? cal.data[0]?.checkout_time ?? null : null;
  } catch { /* the house time (or 12:00) below */ }
  return checkoutText(own, houseTimes(houseValue));
}
