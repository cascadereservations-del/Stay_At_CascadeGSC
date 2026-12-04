// D-472 (contract section 1-3): when a person answers a waiting guest, two phones and the OPS chat are told, so nobody adds a second reply
// without reading the first. The rule and every word live here; the three senders (Page inbox echo, Telegram card send, Staff app host-reply)
// and notify-staff-inbox import this one file. Pure: no env; the only I/O is readOpenDatesLine's one calendar read through a db handed in. Shared by two bundles (messenger-concierge, host-reply), so it imports only other shared files.
import { maskMoney } from '../ops-money.ts';
import { withHeader } from './format.ts';

export type AlertKind = 'guest_answered' | 'reply_twice';
export const ALERT_KINDS: readonly AlertKind[] = ['guest_answered', 'reply_twice'];
/** Bubbles sent one after another by one person are one reply: 20 s or less is nothing. */
export const REPLY_TWICE_MIN_MS = 20_000;
/** After 10 minutes a second reply is a new conversation turn, not a double answer. */
export const REPLY_TWICE_MAX_MS = 10 * 60_000;
export const QUOTE_CHARS = 60;

export type AlertTurn = { role?: string; text?: string; at?: string };
export type AlertState = {
  /** concierge_threads.last_host_at read BEFORE this reply is recorded. null = never answered by a person; undefined = the read failed or the column is missing (nothing fires). */
  prevHostAt: string | null | undefined;
  /** The thread history as stored; undefined or not an array = nothing fires. */
  history: AlertTurn[] | null | undefined;
  nowMs: number;
};
export type AlertDecision = { kind: AlertKind; guestAt: number };

const ms = (iso: unknown): number => (typeof iso === 'string' ? Date.parse(iso) : NaN);

/** Contract section 1. Returns the alert to fire, or null for nothing. Never throws. */
export function alertDecision(psid: string, s: AlertState): AlertDecision | null {
  try {
    if (!psid || String(psid).startsWith('probe:')) return null;
    if (s.prevHostAt === undefined || !Array.isArray(s.history) || !Number.isFinite(s.nowMs)) return null;
    const history = s.history;
    const last = history[history.length - 1];
    if (!last) return null;
    let guestTurn: AlertTurn | undefined;
    for (let i = history.length - 1; i >= 0; i--) if (history[i]?.role === 'guest') { guestTurn = history[i]; break; }
    if (!guestTurn) return null;
    const guestAt = ms(guestTurn.at);
    if (!Number.isFinite(guestAt)) return null;
    let prev: number | null = null;
    if (s.prevHostAt !== null) { prev = ms(s.prevHostAt); if (!Number.isFinite(prev)) return null; }
    if (last.role === 'guest' && (prev === null || prev < guestAt)) return { kind: 'guest_answered', guestAt };
    if (prev !== null && prev >= guestAt) {
      const gap = s.nowMs - prev;
      if (gap > REPLY_TWICE_MIN_MS && gap <= REPLY_TWICE_MAX_MS) return { kind: 'reply_twice', guestAt };
    }
    return null;
  } catch { return null; }
}

// ---- Phone push (section 2): lock screen text carries no name, contact, message text or amount. ----
export const ALERT_PUSH: Record<AlertKind, { title: string; body: string }> = {
  guest_answered: { title: '💬 A guest has been answered', body: 'Please read the reply before adding another.' },
  reply_twice: { title: '⚖️ Two replies were sent', body: 'Please check that both say the same thing.' },
};
/** One push per waiting guest message. */
export const alertClaimKey = (kind: AlertKind, psid: string, guestAt: number): string => `${kind}:${psid}:${guestAt}`;
/** The request body for notify-staff-inbox: exactly kind, psid, guest_at (no name, no text). Both senders build it here. */
export const alertPushBody = (kind: AlertKind, psid: string, guestAt: number): { kind: AlertKind; psid: string; guest_at: number } => ({ kind, psid, guest_at: guestAt });
/** The guest_at the push body carries: epoch ms, an integer in a sane range (2000 to 2100). */
export const validGuestAt = (v: unknown): v is number => typeof v === 'number' && Number.isInteger(v) && v >= 946_684_800_000 && v <= 4_102_444_800_000;

// ---- Telegram (section 3) ----
/** Manila time, h:mm am/pm. */
export function manilaClock(nowMs: number): string {
  const d = new Date(nowMs + 8 * 3_600_000);
  const h = d.getUTCHours(), m = d.getUTCMinutes();
  return `${h % 12 || 12}:${String(m).padStart(2, '0')} ${h < 12 ? 'am' : 'pm'}`;
}
export const firstName = (name: string | null | undefined): string => String(name ?? '').trim().split(/\s+/)[0] || 'a guest';
/** Contract section 7: phones, emails and any run of 4 or more digits are hidden, before money is masked and before the cut. */
const HIDDEN = '[hidden]';
export const maskQuote = (text: string): string => maskMoney(String(text ?? '')
  .replace(/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g, HIDDEN)
  .replace(/\+?\d(?:[\s().-]?\d){8,}/g, HIDDEN) // a phone number in any spacing: 9 or more digits
  .replace(/\d{4,}/g, HIDDEN));
/** The first 60 characters (code points, so an emoji is never cut in half) of the reply, masked first (so a cut never leaves half an amount), with an ellipsis only when cut. '' when there is no text. */
export function quoteLine(text: string | null | undefined): string {
  const t = maskQuote(String(text ?? '')).replace(/\s+/g, ' ').trim();
  if (!t) return '';
  const cps = Array.from(t);
  return `“${cps.length > QUOTE_CHARS ? `${cps.slice(0, QUOTE_CHARS).join('')}…` : t}”`;
}
// ---- Claims (section 7): one alert per echo mid, one Telegram line per <kind>:<psid>:<guest_at>. The claim itself is staff_push_claim_v1 (the callers hold the database). ----
/** Telegram claim key for one waiting guest message (the phone push claims the unprefixed key in notify-staff-inbox). */
export const alertTgClaimKey = (kind: AlertKind, psid: string, guestAt: number): string => `tg:${alertClaimKey(kind, psid, guestAt)}`;
export const echoClaimKey = (mid: string): string => `reply_echo:${mid}`;
/** A claim key over 200 characters is replaced by its SHA-256 (hex) with the same prefix. */
export async function claimKeyOf(key: string): Promise<string> {
  if (key.length <= 200) return key;
  const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(key));
  return `${key.slice(0, key.indexOf(':') + 1)}${Array.from(new Uint8Array(buf), (b) => b.toString(16).padStart(2, '0')).join('')}`;
}
/** Section 7: alert state reads give up after 1.5 s; the answer is then the fallback (nothing fires). Never throws; clears its timer. */
export const ALERT_READ_MS = 1500;
export async function bounded<T>(p: Promise<T>, fallback: T, ms = ALERT_READ_MS): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([p.catch(() => fallback), new Promise<T>((res) => { timer = setTimeout(() => res(fallback), ms); })]);
  } catch { return fallback; } finally { if (timer !== undefined) clearTimeout(timer); }
}
// ---- Open nights block (owner tick 11, 2026-12-04): reply_twice card only. Same source Cassy reads (calendar_events, cancelled excluded; holds and the synced Airbnb calendar live there too). ----
export const OPEN_NIGHTS_WINDOW = 60;
export const OPEN_NIGHTS_MAX_RANGES = 3;
export const OPEN_NIGHTS_HEADER = '📅 Open nights now';
export const OPEN_NIGHTS_NONE = `No open nights in the next ${OPEN_NIGHTS_WINDOW} nights`;
const YMD = /^\d{4}-\d{2}-\d{2}$/;
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const dayAfter = (d: string): string => new Date(Date.parse(`${d}T00:00:00Z`) + 86_400_000).toISOString().slice(0, 10);
/** Today in Manila (YYYY-MM-DD) for an epoch ms. */
export const manilaDay = (nowMs: number): string => new Date(nowMs + 8 * 3_600_000).toISOString().slice(0, 10);
/** The window: first night = tonight in Manila, endExclusive = 60 nights later. */
export function openNightsWindow(nowMs: number): { from: string; endExclusive: string } {
  const from = manilaDay(nowMs);
  return { from, endExclusive: new Date(Date.parse(`${from}T00:00:00Z`) + OPEN_NIGHTS_WINDOW * 86_400_000).toISOString().slice(0, 10) };
}
/** Booked nights from calendar rows (check-in night through the night before check-out). null when any row is unusable: never a partial list. */
export function bookedNightsOf(rows: unknown, from: string, endExclusive: string): Set<string> | null {
  if (!Array.isArray(rows)) return null;
  const booked = new Set<string>();
  for (const r of rows as Array<{ checkin_date?: unknown; checkout_date?: unknown }>) {
    const a = r?.checkin_date, b = r?.checkout_date;
    if (typeof a !== 'string' || typeof b !== 'string' || !YMD.test(a) || !YMD.test(b)) return null;
    for (let d = a < from ? from : a; d < b && d < endExclusive; d = dayAfter(d)) booked.add(d);
  }
  return booked;
}
const nightLabel = (a: string, b: string): string => {
  const [, am, ad] = a.split('-').map(Number), [, bm, bd] = b.split('-').map(Number);
  const x = `${MONTHS[am - 1]} ${ad}`;
  if (a === b) return x;
  return am === bm ? `${x} to ${bd}` : `${x} to ${MONTHS[bm - 1]} ${bd}`;
};
/** The one dates line: open NIGHTS, inclusive, earliest first, at most 3 ranges (+ ' · more later'). A range that reaches the window end stops at the last night read.
 *  null = the booked set could not be read (never "all open"); a read set with no open night = OPEN_NIGHTS_NONE. */
export function openDatesLine(booked: Set<string> | null | undefined, nowMs: number): string | null {
  try {
    if (!booked || !Number.isFinite(nowMs)) return null;
    const { from, endExclusive } = openNightsWindow(nowMs);
    const ranges: Array<[string, string]> = [];
    let start: string | null = null, last = from;
    for (let d = from; d < endExclusive; d = dayAfter(d)) {
      if (booked.has(d)) { if (start) { ranges.push([start, last]); start = null; } }
      else { if (!start) start = d; last = d; }
    }
    if (start) ranges.push([start, last]);
    if (!ranges.length) return OPEN_NIGHTS_NONE;
    const shown = ranges.slice(0, OPEN_NIGHTS_MAX_RANGES).map(([a, b]) => nightLabel(a, b)).join(' · ');
    return ranges.length > OPEN_NIGHTS_MAX_RANGES ? `${shown} · more later` : shown;
  } catch { return null; }
}
export type CalendarDb = { from(table: string): any };
/** One bounded read (1.5 s in all, query included) of the calendar, then the line. Any error, partial result (row cap hit), unreadable row or timeout = null = no block. Never throws. */
export const OPEN_NIGHTS_ROW_CAP = 400;
export async function readOpenDatesLine(db: CalendarDb | null | undefined, nowMs: number): Promise<string | null> {
  try {
    if (!db) return null;
    const { from, endExclusive } = openNightsWindow(nowMs);
    const read = (async () => {
      const { data, error } = await db.from('calendar_events').select('checkin_date, checkout_date').neq('status', 'cancelled').lt('checkin_date', endExclusive).gt('checkout_date', from).limit(OPEN_NIGHTS_ROW_CAP);
      if (error || !Array.isArray(data) || data.length >= OPEN_NIGHTS_ROW_CAP) return null;
      return openDatesLine(bookedNightsOf(data, from, endExclusive), nowMs);
    })();
    return await bounded<string | null>(read, null);
  } catch { return null; }
}

export type AlertSource = { page: true } | { page?: false; staff: string };
/** The whole OPS card text (header and body), every part through maskMoney like its neighbours. */
export function alertTelegramText(kind: AlertKind, o: { nowMs: number; guestName?: string | null; text?: string | null; source: AlertSource; openDates?: string | null }): string {
  const at = manilaClock(o.nowMs);
  // The dates block is appended AFTER maskMoney: it holds only night labels (no money), and masking must not touch its digits. Only reply_twice carries it.
  if (kind === 'reply_twice') return maskMoney(withHeader('guest', '', `⚖️ A second reply, ${at}\n${ALERT_PUSH.reply_twice.body}`)) + (o.openDates ? `\n\n${OPEN_NIGHTS_HEADER}\n${o.openDates}` : '');
  const from = o.source.page ? 'From the Page inbox' : `From ${String(o.source.staff ?? '').trim() || 'Cascade host'}`;
  const q = quoteLine(o.text);
  return maskMoney(withHeader('guest', '', [`💬 Replied to ${firstName(o.guestName)}, ${at}`, from, ...(q ? [q] : [])].join('\n')));
}
