// ocr-receipt: what a receipt says besides its lines (its date, its order number) and which stock item its words meant last time. Pure except loadAliases; facts.test.ts covers it.
import { score, tokens } from './match.ts';

const DAY = 86_400_000;
export const manilaDay = (now: number) => new Date(now + 8 * 3_600_000).toISOString().slice(0, 10);

/** The model is told today's date. Without it, it filled in a year of its own (a receipt of 24-12-2026 came back as 2023, twice, on 25 Dec 2026). */
export const withToday = (prompt: string, now = Date.now()): string => `${prompt}
Today is ${manilaDay(now)} in the Philippines. Copy the year exactly as printed, digit by digit. Shopping apps here print day-month-year (24-12-2026 is 24 December 2026). If the day and month can be read two ways, take the reading nearest to today that is not after it. If no year is printed, use the year that puts the date nearest to today and not after it. On an order page with several dates, use the date it was ordered or paid; only if there is none, the date it was delivered.`;

/** Added to the expense prompt when the receipt goes to stock. */
export const SUPPLY_KEYS = `
Also return these keys:
  "order_no": string | null,     // the order, invoice or receipt number as printed; never a card, account or phone number
  "tracking_no": string | null   // the parcel or waybill number as printed
and in every entry of line_items:
  "pack_size": number | null     // pieces inside ONE unit when the text says so ("1 + 1" -> 2, "6+1" -> 7, "12s" -> 12), else null
"qty" is only the count printed next to the item (x1 -> 1); never multiply it by the pack size.`;

/** A date over a year old on a receipt photographed now is a misread year: the same day and month in the latest year that is not in the future. `read` keeps what was read, so the app can say so. */
export function recentDate(d: string | null, now = Date.now()): { date: string | null; read?: string } {
  if (!d || Date.parse(`${d}T00:00:00Z`) >= Date.parse(`${manilaDay(now)}T00:00:00Z`) - 365 * DAY) return { date: d };
  const today = manilaDay(now), y = Number(today.slice(0, 4)), md = d.slice(4), year = `${y}${md}` <= today ? y : y - 1, out = `${year}${md}`;
  const t = new Date(`${out}T00:00:00Z`);
  return Number.isNaN(t.getTime()) || t.toISOString().slice(0, 10) !== out ? { date: null, read: d } : { date: out, read: d }; // 29 February in a common year
}

const luhn = (s: string) => [...s].reverse().reduce((a, c, i) => { let n = Number(c); if (i % 2) { n *= 2; if (n > 9) n -= 9; } return a + n; }, 0) % 10 === 0;
/** Order or parcel number: capitals and digits only (the column's check). Null when it holds no digit, is too short or long, or could be a card number. */
export function refNo(v: unknown): string | null {
  const s = String(v ?? '').toUpperCase().replace(/[^A-Z0-9]+/g, '');
  if (!/^[A-Z0-9]{4,40}$/.test(s) || !/\d/.test(s) || (/^\d{13,19}$/.test(s) && luhn(s))) return null;
  return s;
}

// ---- learned names (receipt_item_aliases) ----

/** Same text as the SQL s_d479_alias_norm_v1: lower-case, every run of non [a-z0-9] to one space, trimmed. */
export const aliasNorm = (s: unknown): string => String(s ?? '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
export type Alias = { item_id: string; pack_factor: number | null; pack_read?: number | null }; // pack_read = the pack size printed when a person confirmed it
const posNum = (v: unknown): number | null => { const x = Number(v); return Number.isFinite(x) && x > 0 ? x : null; };

/** Service role read. A read error only costs the memory: the person is asked, nothing is guessed. A match whose receipt was undone (forgotten_at) is skipped. */
// deno-lint-ignore no-explicit-any
export async function loadAliases(db: any, propertyId: string, active: Set<string>): Promise<Map<string, Alias>> {
  const r = await db.from('receipt_item_aliases').select('alias_norm,item_id,pack_factor,pack_read').eq('property_id', propertyId).is('forgotten_at', null);
  if (r.error) { console.warn('ocr_aliases_failed', String(r.error.message).slice(0, 120)); return new Map(); }
  const m = new Map<string, Alias>();
  for (const a of (r.data ?? []) as Array<{ alias_norm: string; item_id: string; pack_factor: unknown; pack_read: unknown }>) if (active.has(a.item_id)) m.set(a.alias_norm, { item_id: a.item_id, pack_factor: posNum(a.pack_factor), pack_read: posNum(a.pack_read) });
  return m;
}

export const SAME_TEXT = 0.85;
/** The remembered match for a line: the same text, or nearly the same text with exactly the same numbers ("... 650..." and "... 650ml" are one item; 650 and 1000 are not). Two different matches that near = no memory. */
export function rememberedFor(line: string, aliases: Map<string, Alias>): (Alias & { alias: string }) | null {
  const norm = aliasNorm(line), hit = aliases.get(norm);
  if (hit) return { ...hit, alias: norm };
  const nums = (s: string) => tokens(s).filter((t) => /^\d+$/.test(t)).sort().join(' '), mine = nums(line);
  const near = [...aliases].filter(([alias]) => nums(alias) === mine).map(([alias, a]) => ({ ...a, alias, s: score(line, alias) })).filter((x) => x.s >= SAME_TEXT).sort((x, y) => y.s - x.s);
  if (!near.length || near.some((x) => x.item_id !== near[0].item_id || x.pack_factor !== near[0].pack_factor)) return null;
  return { item_id: near[0].item_id, pack_factor: near[0].pack_factor, pack_read: near[0].pack_read, alias: near[0].alias };
}
