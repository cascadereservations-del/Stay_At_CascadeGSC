// Report email upgrade (Dec 2026): the checked figures the cleaning report e-mail shows, worked out once here and sent to
// Code.gs as payload.verified. Code.gs only formats them, so the e-mail never does its own sums or its own meter math.
// Pure helpers first (no I/O, unit-tested); the one I/O helper, loadReportFacts, never throws: a failed read leaves a
// field null and the e-mail shows less, never a wrong number and never a failed report.
import {
  agreesAllowingForDecimalPoint, asVisionResult, ELECTRIC_TOLERANCE, MIN_CONFIDENCE, WATER_TOLERANCE, type Which,
} from '../verify-meter-photo/logic.ts';

export type PhotoStatus = 'match' | 'mismatch' | 'unreadable' | 'pending';
export interface MeterFact {
  typed: number | null; prev: number | null; delta: number | null; perNight: number | null;
  photo: { status: PhotoStatus; reading: number | null };
}
export interface WaterTier { upto: number | null; php: number }
export interface Billing { minPhp: number; minM3: number; tiers: WaterTier[] }
export interface Costs {
  electric: { phpPerKwh: number; rateMonth: string; php: number } | null;
  water: { minPhp: number; minM3: number; daysInMonth: number; nightMinPhp: number; allowanceM3: number;
           extraM3: number; tierPhp: number; php: number } | null;
  subtotal: number | null; perNight: number | null;
}
export interface ReportFacts {
  v: 1;
  stay: { checkin: string | null; checkout: string | null; nights: number };
  electric: MeterFact; water: MeterFact;
  orderMsg: string | null;
  costs: Costs | null;
}

const YMD = /^\d{4}-\d{2}-\d{2}$/;
const r2 = (n: number) => Math.round(n * 100) / 100;
const num = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? v : null);

/** The Storage path of a public or signed object URL of `bucket` (…/object/public|sign/<bucket>/<path>), or null. */
export function storagePath(url: unknown, bucket: string): string | null {
  if (typeof url !== 'string') return null;
  const m = url.match(new RegExp(`/object/(?:public|sign)/${bucket}/([^?#]+)`));
  if (!m) return null;
  try { return decodeURIComponent(m[1]) || null; } catch { return null; }
}

/** Which uploaded meter photo is which meter: meterPhotoMeta names the meter per fileId; else the order of
 *  section_meter (electric first), the order Code.gs has always assumed. */
export function meterPhotoUrls(sectionMeter: unknown, meta: unknown): Record<Which, string | null> {
  const out: Record<Which, string | null> = { electric: null, water: null };
  const photos = Array.isArray(sectionMeter) ? sectionMeter as Record<string, unknown>[] : [];
  const metas = Array.isArray(meta) ? meta as Record<string, unknown>[] : [];
  // Two passes, like the e-mail: photos named by meterPhotoMeta first, then the rest fill the empty slots in order.
  const left: Record<string, unknown>[] = [];
  photos.forEach((p) => {
    const m = metas.find((x) => x && p && x.fileId && x.fileId === p.fileId);
    const which = (m?.meter === 'electric' || m?.meter === 'water') ? m.meter as Which : null;
    if (which && !out[which] && typeof p?.url === 'string') out[which] = p.url;
    else if (p) left.push(p);
  });
  left.forEach((p) => {
    const which: Which | null = !out.electric ? 'electric' : !out.water ? 'water' : null;
    if (which && typeof p.url === 'string') out[which] = p.url;
  });
  return out;
}

/** The photo check of one meter from its cached read (meter_photo_prechecks.result): the same tolerance, confidence and
 *  decimal-point rule as the verifier sweep, so the e-mail never says "matches" where the sweep would say otherwise. */
export function photoCheck(cached: unknown, typed: number | null, which: Which): MeterFact['photo'] {
  const r = asVisionResult(cached);
  if (!r) return { status: 'pending', reading: null };
  if (!r.is_meter || r.reading === null || r.confidence < MIN_CONFIDENCE) return { status: 'unreadable', reading: null };
  if (typed === null) return { status: 'pending', reading: r.reading };
  const tol = which === 'electric' ? ELECTRIC_TOLERANCE : WATER_TOLERANCE;
  return { status: agreesAllowingForDecimalPoint(r.reading, typed, tol) ? 'match' : 'mismatch', reading: r.reading };
}

/** The tariff from app_settings.utility_billing, key by key, falling back to the s127 default (Gensan Water). */
export function billingFrom(cfg: unknown): Billing {
  const def: Billing = { minPhp: 212, minM3: 10, tiers: [{ upto: 20, php: 23.05 }, { upto: 30, php: 26.65 }, { upto: 40, php: 30.5 }, { upto: null, php: 34.5 }] };
  const w = (cfg as { water?: Record<string, unknown> } | null)?.water;
  if (!w || typeof w !== 'object') return def;
  const tiers = Array.isArray(w.tiers) && (w.tiers as unknown[]).every((t) => {
    const o = t as Record<string, unknown>;
    return o && num(o.php) !== null && (o.upto === null || num(o.upto) !== null);
  }) && (w.tiers as unknown[]).length ? (w.tiers as WaterTier[]) : def.tiers;
  return { minPhp: num(w.min_php) ?? def.minPhp, minM3: num(w.min_m3) ?? def.minM3, tiers };
}

/** The electricity rate for a stay: the rate of the month the stay ends in, else the newest earlier month (the
 *  utility_rate_by_month_v1 rule). rows = [{ rate_month: 'YYYY-MM-DD', php_per_kwh }]. */
export function rateFor(rows: unknown, onYmd: string): { phpPerKwh: number; rateMonth: string } | null {
  if (!Array.isArray(rows) || !YMD.test(onYmd)) return null;
  const month = onYmd.slice(0, 7);
  let best: { phpPerKwh: number; rateMonth: string } | null = null;
  for (const row of rows as Record<string, unknown>[]) {
    const m = typeof row?.rate_month === 'string' ? row.rate_month.slice(0, 7) : null;
    const p = num(Number(row?.php_per_kwh));
    if (!m || p === null || p <= 0 || m > month) continue;
    if (!best || m > best.rateMonth) best = { phpPerKwh: p, rateMonth: m };
  }
  return best;
}

const daysIn = (ymd: string) => { const [y, m] = ymd.split('-').map(Number); return new Date(Date.UTC(y, m, 0)).getUTCDate(); };

/** The stay's share of the bills. Electric: kWh x the month's rate (the fixed monthly charge is left out). Water: the
 *  monthly minimum spread over the days of the month the stay ends in, x nights, plus the first tier's price for use above
 *  the minimum's share of cubic metres for those nights. An estimate by design, labelled as such in the e-mail. */
export function stayCosts(
  deltaKwh: number | null, deltaM3: number | null, nights: number, onYmd: string | null,
  rate: { phpPerKwh: number; rateMonth: string } | null, bill: Billing,
): Costs | null {
  if (!onYmd || !YMD.test(onYmd) || !(nights > 0)) return null;
  const electric = rate && deltaKwh !== null && deltaKwh >= 0
    ? { phpPerKwh: rate.phpPerKwh, rateMonth: rate.rateMonth, php: r2(deltaKwh * rate.phpPerKwh) } : null;
  let water: Costs['water'] = null;
  if (deltaM3 !== null && deltaM3 >= 0) {
    const dim = daysIn(onYmd);
    const nightMinPhp = r2(bill.minPhp / dim);
    const allowanceM3 = Math.round((bill.minM3 / dim) * nights * 1000) / 1000;
    const extraM3 = Math.max(0, Math.round((deltaM3 - allowanceM3) * 1000) / 1000);
    const tierPhp = bill.tiers[0]?.php ?? 0;
    water = { minPhp: bill.minPhp, minM3: bill.minM3, daysInMonth: dim, nightMinPhp, allowanceM3, extraM3, tierPhp,
      php: r2(nightMinPhp * nights + extraM3 * tierPhp) };
  }
  if (!electric && !water) return null;
  const subtotal = (electric && water) ? r2(electric.php + water.php) : null;
  return { electric, water, subtotal, perNight: subtotal !== null ? r2(subtotal / nights) : null };
}

export function buildReportFacts(a: {
  checkin: string | null; checkout: string | null; nights: number; isMidStay: boolean;
  elecTyped: number | null; waterTyped: number | null; prevElec: number | null; prevWater: number | null;
  deltaKwh: number | null; deltaM3: number | null; kwhPerNight: number | null; m3PerNight: number | null;
  orderMsg: string | null; elecCached: unknown; waterCached: unknown; rateRows: unknown; billingCfg: unknown; costDay: string | null;
}): ReportFacts {
  const nights = a.isMidStay ? 0 : (a.nights > 0 ? a.nights : 0);
  const costs = a.orderMsg ? null   // a meter that went backwards has no trustworthy use to price
    : stayCosts(a.deltaKwh, a.deltaM3, nights, a.costDay, rateFor(a.rateRows, a.costDay ?? ''), billingFrom(a.billingCfg));
  return {
    v: 1,
    stay: { checkin: a.checkin, checkout: a.checkout, nights },
    electric: { typed: a.elecTyped, prev: a.prevElec, delta: a.deltaKwh, perNight: a.kwhPerNight, photo: photoCheck(a.elecCached, a.elecTyped, 'electric') },
    water: { typed: a.waterTyped, prev: a.prevWater, delta: a.deltaM3, perNight: a.m3PerNight, photo: photoCheck(a.waterCached, a.waterTyped, 'water') },
    orderMsg: a.orderMsg,
    costs,
  };
}

// deno-lint-ignore no-explicit-any
type Db = any;

/** The three reads the facts need: the cached meter reads, the electricity rates and the water tariff. Each read is on
 *  its own; any failure is a null. utility_rates has no service_role grant, so the rates come through
 *  cleaning_report_rates_v1 (security definer, service_role only). */
export async function loadReportFacts(db: Db, bucket: string, photos: unknown, meta: unknown): Promise<{
  elecCached: unknown; waterCached: unknown; rateRows: unknown; billingCfg: unknown;
}> {
  const urls = meterPhotoUrls((photos as Record<string, unknown> | null)?.section_meter, meta);
  const cached = async (which: Which) => {
    const path = storagePath(urls[which], bucket);
    if (!path) return null;
    try {
      const { data, error } = await db.from('meter_photo_prechecks').select('result').eq('object_name', path).eq('meter', which).maybeSingle();
      return error ? null : data?.result ?? null;
    } catch { return null; }
  };
  const rates = async () => {
    try { const { data, error } = await db.rpc('cleaning_report_rates_v1'); return error ? null : data; } catch { return null; }
  };
  const [elecCached, waterCached, rateBody] = await Promise.all([cached('electric'), cached('water'), rates()]);
  const body = rateBody as { rates?: unknown; billing?: unknown } | null;
  return { elecCached, waterCached, rateRows: body?.rates ?? null, billingCfg: body?.billing ?? null };
}
