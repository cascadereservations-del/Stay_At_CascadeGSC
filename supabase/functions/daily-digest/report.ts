// daily-digest report (phase 4, D-106 #4). Data in, Report out. Pure: no I/O, so digest.test.ts runs it.
// Shape is owned by cascade-core/format.ts: one decision, at most five lines, one action. Plain text.
import type { HeaderKind, Report } from '../_shared/cascade-core/format.ts';
import { problemSentence } from '../_shared/cascade-core/health-labels.ts';
import { maskTitle } from '../_shared/ops-money.ts'; // D-306: every report here is posted in OPS; Finance can type money into a notice or work-order title
import { RAIN_POSSIBLE_PCT, THUNDER_ALERT_PCT, THUNDER_SEVERE_PCT } from '../_shared/B_weather.ts';
import { staffLink } from '../_shared/cascade-core/staff-links.ts';
import { effectiveTime, timeLabel, type HouseTimes } from '../_shared/cascade-core/stay-times.ts';

export type CalRow = { guest_name?: string | null; raw_summary?: string | null; checkin_time?: string | null; checkout_time?: string | null; nights?: number | null };
export type ResRow = { guest_name: string | null; checkin_date: string | null; checkout_date: string | null };
export type Notice = { notice_type: string; title: string; effective_date: string; effective_time?: string | null; duration_hours?: number | null; feeder?: string | null };
export type StockItem = { name: string; qty_on_hand: number; unit?: string | null; runway: number };
export type Weather = {
  temp: number; apparent: number; rainProb: number; uvIndex: number; description: string; thunderProb: number;
  rainWindow?: { startHour: number; endHour: number; peakProb: number };
  tomorrow?: { description: string; high: number; low: number; rainProb: number; thunderProb: number };
};
export type MidStay = { guest: string; night: number; nights: number };
export type OpsInput = {
  today: string; tomorrow: string;
  arrivals: CalRow[]; departures: CalRow[]; tmrArrivals: CalRow[]; tmrDepartures: CalRow[];
  notices: Notice[]; stock: StockItem[]; weather: Weather | null; resRows: ResRow[];
  midStay?: MidStay[];
  /** SPEC-05 D: confirmed direct arrivals within 3 days without an ID on file (first name, check-in date). */
  idMissing?: Array<{ guest: string; checkin: string }>;
  /** D-290: a same-guest chain joined today or tomorrow - one stay, so not an arrival, a departure or a turnover. */
  stayOn?: Array<{ guest: string; junction: string; day: 'today' | 'tomorrow' }>;
  /** stay_times_fees_20270117: the house times. When given, every arrival and departure shows a time: the stay's own
   *  (marked early / late when it differs from the house time that way), else the house time. Without it, only own times show. */
  house?: HouseTimes;
};
export type OpsReport = Report & { kind: HeaderKind };
export type Pending = { transaction_date: string | null; payee_name: string | null; category: string | null; gross_amount: number | string | null; source: string | null };
export type FinanceInput = { pending: Pending[]; firstOfMonth: boolean; lastExport?: string | null; consoleUrl: string };

export const peso = (n: unknown) => { const x = Number(n); return (isFinite(x) ? x : 0).toLocaleString('en-PH', { minimumFractionDigits: 2, maximumFractionDigits: 2 }); };
const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? '' : 's'}`;
export function formatTime12(t: string | null | undefined): string {
  if (!t) return '';
  const [hh, mm] = String(t).split(':');
  const h = parseInt(hh, 10);
  return `${h === 0 ? 12 : h > 12 ? h - 12 : h}:${mm} ${h >= 12 ? 'PM' : 'AM'}`;
}
const fmtHour = (h: number) => `${h === 0 ? 12 : h > 12 ? h - 12 : h}:00 ${h >= 12 ? 'PM' : 'AM'}`;
// Hand-built: toLocaleDateString differs between Deno builds ("Mon, Sep 14" vs "Mon 14 Sep").
const DOW = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'], MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
export const friendlyDate = (d: string) => { const x = new Date(d + 'T00:00:00Z'); return `${DOW[x.getUTCDay()]} ${x.getUTCDate()} ${MON[x.getUTCMonth()]}`; };
const uvLabel = (uv: number) => uv <= 2 ? 'Low' : uv <= 5 ? 'Moderate' : uv <= 7 ? 'High' : uv <= 10 ? 'Very High' : 'Extreme';

// v13 rule kept: row.guest_name wins; the fuzzy name only fills null-named Airbnb calendar rows.
function guestName(row: CalRow, resolved?: string): string {
  const name = String(row.guest_name ?? '').trim();
  if (name) return name;
  if (resolved) return resolved;
  const summary = String(row.raw_summary ?? '').trim();
  return summary && summary.toLowerCase() !== 'reserved' ? summary : 'Guest (name pending)';
}
function findGuestFuzzy(resRows: ResRow[], targetDate: string, field: 'checkin_date' | 'checkout_date'): string | undefined {
  const targetMs = new Date(targetDate + 'T00:00:00Z').getTime();
  let best: { name: string; diff: number } | undefined;
  for (const r of resRows) {
    if (!r.guest_name || !r[field]) continue;
    const diff = Math.abs(new Date(String(r[field]) + 'T00:00:00Z').getTime() - targetMs) / 86_400_000;
    if (diff <= 2 && (!best || diff < best.diff)) best = { name: r.guest_name, diff };
  }
  return best?.name;
}
function names(rows: CalRow[], resRows: ResRow[], date: string, kind: 'arrival' | 'departure', house?: HouseTimes): string {
  return rows.map((r) => {
    const g = guestName(r, findGuestFuzzy(resRows, date, kind === 'arrival' ? 'checkin_date' : 'checkout_date'));
    const bits: string[] = [];
    if (kind === 'arrival' && r.nights) bits.push(plural(Number(r.nights), 'night'));
    const own = kind === 'arrival' ? r.checkin_time : r.checkout_time;
    const t = house ? effectiveTime(own, kind === 'arrival' ? house.check_in : house.check_out) : own;
    const label = house ? timeLabel(own, house, kind) : null;
    if (t) bits.push(`${label === 'early' ? 'early check-in' : label === 'late' ? 'late check-out' : kind === 'arrival' ? 'from' : 'by'} ${formatTime12(t)}`);
    return bits.length ? `${g} (${bits.join(', ')})` : g;
  }).join(', ');
}
const NOTICE_ICON: Record<string, string> = { brownout: '⚡', holiday: '🏖', event: '📅', reminder: '🔔' };
function noticeText(n: Notice): string {
  const time = n.effective_time ? ` at ${formatTime12(n.effective_time)}` : '';
  const dur = n.duration_hours ? ` for ${n.duration_hours}h` : '';
  const feeder = n.feeder ? ` (${n.feeder})` : '';
  return `${NOTICE_ICON[n.notice_type] ?? '📌'} ${maskTitle(n.title)}${time}${dur}${feeder}`;
}
export function weatherLine(w: Weather | null): string {
  if (!w) return '';
  const bits = [`${w.description}, ${w.temp}°C (feels ${w.apparent}°C)`, `UV ${w.uvIndex} ${uvLabel(w.uvIndex)}`];
  if (w.rainWindow) {
    const { startHour, endHour, peakProb } = w.rainWindow;
    bits.push(`rain ${startHour === endHour ? `around ${fmtHour(startHour)}` : `${fmtHour(startHour)}–${fmtHour(endHour)}`} peak ${peakProb}%`);
  } else if (w.rainProb >= RAIN_POSSIBLE_PCT) bits.push(`rain possible (${w.rainProb}%)`);
  if (w.thunderProb >= THUNDER_ALERT_PCT) bits.push(`thunder ${w.thunderProb}%${w.thunderProb >= THUNDER_SEVERE_PCT ? ', secure outdoor items' : ''}`);
  return `Weather: ${bits.join(', ')}`;
}

const stayOnText = (s: { guest: string; junction: string }) => `${s.guest} stays on (same guest, two bookings joined ${friendlyDate(s.junction)}) - no turnover`;

/** D-375: above zero (zero is "Out of stock"), at most one left, and at or under the item's reorder level. */
export function lastUnitNames(items: Array<{ name: unknown; qty_on_hand: unknown; reorder_below: unknown }>): string[] {
  return items.filter((it) => {
    const qty = Number(it.qty_on_hand);
    return qty > 0 && qty <= 1 && qty <= Number(it.reorder_below);
  }).map((it) => String(it.name));
}

export function opsReport(i: OpsInput): OpsReport | null {
  const todayNotices = i.notices.filter((n) => n.effective_date === i.today);
  const tmrNotices = i.notices.filter((n) => n.effective_date === i.tomorrow);
  const brownout = i.notices.find((n) => n.notice_type === 'brownout');
  // Session 25 (Telegram plan §2): the digest speaks only when someone moves, a notice lands,
  // a stay reaches its second morning, or an item is actually OUT. Low-but-not-out stock and the
  // weather no longer make a quiet day "active" (one item at 0 had made this fire every day).
  const outOfStock = i.stock.filter((s) => s.qty_on_hand <= 0);
  const midStay = i.midStay ?? [];
  const a = i.arrivals.length, d = i.departures.length;
  const movement = a > 0 || d > 0 || i.tmrArrivals.length > 0 || i.tmrDepartures.length > 0;
  const idMissing = i.idMissing ?? [];
  const stayOn = i.stayOn ?? [];
  const empty = !movement && !stayOn.length&& !todayNotices.length && !tmrNotices.length && !midStay.length && !outOfStock.length && !idMissing.length;
  if (empty && !brownout) return null;

  const head = a || d ? [a ? plural(a, 'arrival') : '', d ? plural(d, 'departure') : ''].filter(Boolean).join(', ') : 'no arrivals or departures';
  const decision = `${friendlyDate(i.today)}: ${head}${a && d ? ', same-day turnover' : ''}.`;

  const lines: string[] = [];
  const brk = () => { if (lines.length && lines[lines.length - 1] !== '') lines.push(''); }; // group break (session 28)
  if (todayNotices.length) lines.push(todayNotices.map(noticeText).join('; '));
  if (a) lines.push(`📥 Arriving: ${names(i.arrivals, i.resRows, i.today, 'arrival', i.house)}`);
  if (d) lines.push(`📤 Departing: ${names(i.departures, i.resRows, i.today, 'departure', i.house)}`);
  for (const s of stayOn.filter((x) => x.day === 'today')) lines.push(`🔁 ${stayOnText(s)}`);
  for (const m of midStay) lines.push(`🛎 Mid-stay: ${m.guest}, night ${m.night} of ${m.nights} — towels and water topped up? everything okay? Open House: ${staffLink('calendar/house')}`);
  if (outOfStock.length) { brk(); lines.push(`📦 Out of stock: ${outOfStock.map((s) => s.name).join(', ')}`); }
  // SPEC-05 D: just under stock; one line, however many guests (the group cap stays five).
  if (idMissing.length) { brk(); lines.push(`🪪 ID still missing: ${idMissing.map((m) => `${m.guest}, arriving ${friendlyDate(m.checkin)}`).join('; ')}. Add the ID photo on the guest card, and this line stops: ${staffLink('calendar/house')}`); }
  const w = (a || d) ? weatherLine(i.weather) : '';
  if (w) { brk(); lines.push(`🌤 ${w}`); }
  const tmr: string[] = [];
  if (i.tmrArrivals.length) tmr.push(`arriving ${names(i.tmrArrivals, i.resRows, i.tomorrow, 'arrival', i.house)}`);
  if (i.tmrDepartures.length) tmr.push(`departing ${names(i.tmrDepartures, i.resRows, i.tomorrow, 'departure', i.house)}`);
  tmr.push(...stayOn.filter((x) => x.day === 'tomorrow').map(stayOnText));
  tmr.push(...tmrNotices.map(noticeText));
  const tw = (a || d || i.tmrArrivals.length || i.tmrDepartures.length) ? i.weather?.tomorrow : undefined;
  if (tw) tmr.push(`${tw.description} ${tw.low}–${tw.high}°C${tw.rainProb >= RAIN_POSSIBLE_PCT ? `, ${tw.rainProb}% rain` : ''}${tw.thunderProb >= THUNDER_ALERT_PCT ? ', thunder' : ''}`);
  if (tmr.length) { brk(); lines.push(`📆 Tomorrow: ${tmr.join('; ')}`); }

  const arr = a ? names(i.arrivals, i.resRows, i.today, 'arrival', i.house) : '';
  const dep = d ? names(i.departures, i.resRows, i.today, 'departure', i.house) : '';
  const action = brownout ? `Prepare for the ${noticeText(brownout).slice(2)}.`
    : outOfStock.length ? `Restock ${outOfStock.map((s) => s.name).join(', ')} today — out of stock.`
    : a && d ? `Coordinate the cleaning window between ${dep} and ${arr}.`
    : a ? `Have the unit ready before ${arr} arrives.`
    : d ? `Inspect the unit after ${dep} checks out.`
    : idMissing.length ? `Ask ${idMissing[0].guest} for the guests' IDs, so the door-code card can go out.`
    : midStay.length ? `send ${midStay[0].guest} this (Show as text to long-press it, or Revise with Cassy):\n📨 Hi ${midStay[0].guest}, quick check from Cascade Hideaway - is everything okay with the unit? If you need fresh towels, drinking water or anything else, just say the word. 🌿`
    : i.tmrArrivals.length ? `Prepare the unit for ${names(i.tmrArrivals, i.resRows, i.tomorrow, 'arrival', i.house)} tomorrow.`
    : todayNotices.length ? `Note ${maskTitle(todayNotices[0].title)}.`
    : '';
  const kind: HeaderKind = brownout || outOfStock.length ? 'attention' : 'daily';
  return { decision, lines, action, kind };
}

// ── Weekly roll-ups (Telegram plan §4): Monday, one message per group ────────────────
export type WeeklyOpsInput = {
  today: string;
  lowStock: StockItem[];
  /** D-375: low-stock items down to the last unit get their own weekly line. */
  lastUnit?: string[];
  workOrders: Array<{ title: string; priority?: string | null }>;
  /** Open concierge_handoffs rows, oldest first; `key` (the psid) merges one guest's rows. */
  handoffs: Array<{ guest: string | null; key?: string | null; risk: string | null; hours: number }>;
  /** D-285: the risk of every handoff created this week. */
  weekRisks?: Array<string | null>;
  arrivals: Array<{ guest: string; date: string; nights?: number | null }>;
};
const riskWords = (r: string | null) => r ? r.replace(/_/g, ' ') : 'question';
/** D-285: "3 access, 1 payment" - counts by risk, most first (ties by name). */
function riskCounts(risks: Array<string | null>): string {
  const n = new Map<string, number>();
  for (const r of risks) n.set(riskWords(r), (n.get(riskWords(r)) ?? 0) + 1);
  return [...n].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).map(([w, k]) => `${k} ${w}`).join(', ');
}
/** D-285: guests waiting on a person over 24 h, one entry per guest (its oldest row), oldest first. */
function waitingGuests(rows: WeeklyOpsInput['handoffs']): Array<{ guest: string; risk: string | null; days: number }> {
  const byGuest = new Map<string, { guest: string; risk: string | null; hours: number }>();
  for (const h of rows) {
    if (h.hours <= 24) continue;
    const k = h.key || h.guest || 'guest', seen = byGuest.get(k);
    if (!seen || h.hours > seen.hours) byGuest.set(k, { guest: h.guest ?? 'guest', risk: h.risk, hours: h.hours });
  }
  return [...byGuest.values()].sort((a, b) => b.hours - a.hours).map((w) => ({ guest: w.guest, risk: w.risk, days: Math.floor(w.hours / 24) }));
}
export function weeklyOpsReport(i: WeeklyOpsInput): Report {
  const lines: string[] = [];
  const brk = () => { if (lines.length && lines[lines.length - 1] !== '') lines.push(''); };
  if (i.arrivals.length) lines.push(`📥 This week: ${i.arrivals.map((x) => `${x.guest} ${friendlyDate(x.date)}${x.nights ? ` (${plural(Number(x.nights), 'night')})` : ''}`).join(', ')}`);
  else lines.push('📥 This week: no arrivals booked yet');
  const lastUnit = i.lastUnit ?? [];
  // names are not unique, so a same-named row with more stock stays on the Low stock line
  const otherLow = i.lowStock.filter((s) => !(lastUnit.includes(s.name) && Number(s.qty_on_hand) > 0 && Number(s.qty_on_hand) <= 1));
  if (lastUnit.length || otherLow.length) brk();
  if (lastUnit.length) lines.push(`📦 Down to the last unit: ${lastUnit.join(', ')}`);
  if (otherLow.length) lines.push(`📦 Low stock: ${otherLow.map((s) => `${s.name} ${s.qty_on_hand}${s.unit ? ' ' + s.unit : ''}`).join(', ')}`);
  if (i.workOrders.length) { brk(); lines.push(`🔧 Open work orders: ${i.workOrders.map((w) => maskTitle(w.title) + (w.priority ? ` (${w.priority})` : '')).join('; ')}`); }
  const waiting = waitingGuests(i.handoffs), week = riskCounts(i.weekRisks ?? []);
  const ho = [week && `Handed to you this week: ${week}`, waiting.length && `Still waiting over a day: ${waiting.map((w) => `${w.guest} (${riskWords(w.risk)}, ${plural(w.days, 'day')})`).join(', ')}`].filter(Boolean).join('. ');
  if (ho) { brk(); lines.push(`💬 ${ho}`); }
  const decision = `Week of ${friendlyDate(i.today)}: ${plural(i.arrivals.length, 'arrival')}, ${plural(i.lowStock.length, 'low-stock item')}, ${plural(i.workOrders.length, 'open work order')}, ${plural(waiting.length, 'unanswered guest')}.`;
  const action = waiting.length ? `Reply to ${waiting[0].guest} first.`
    : i.lowStock.length ? `Restock ${[...lastUnit, ...otherLow.map((s) => s.name)].slice(0, 3).join(', ')} this week.`
    : i.workOrders.length ? `Close out ${maskTitle(i.workOrders[0].title)}.`
    : i.arrivals.length ? `Prepare for ${i.arrivals[0].guest} on ${friendlyDate(i.arrivals[0].date)}.` : '';
  return { decision, lines, action };
}

export type WeeklyFinanceInput = {
  today: string;
  pending: Pending[];
  overdueLines: string[];
  /** SPEC-18: `check` picks the problem sentence; `label` is the stored PASSING assertion and is never printed. */
  warns: Array<{ check?: string; label: string; n: number; status: string; d?: Record<string, any> }>;
  consoleUrl: string;
  /** SPEC-10 control 11: one row per reviewer from finance_decisions_week_v1. */
  decisions?: Array<{ reviewer: string; approved: number; rejected: number }>;
  /** D-285: cassy_week_v1 (guest turns, probes excluded); null when the read failed. */
  cassy?: CassyWeek | null;
};
export type CassyWeek = {
  turns: number; linted: number; rules: Array<{ rule: string; n: number }>; misses: number; teach: Array<{ words: string; n: number }>;
  /** Quality numbers, optional: the function may run before the SQL release adds them to cassy_week_v1. */
  flagged?: number; flag_counts?: Array<{ flag: string; n: number }>; takeovers?: number; lessons_new?: number;
};
const FLAG_WORDS: Record<string, string> = {
  retry: 'asked again', reask: 're-asked contact', lang_flip: 'language switch', repeat: 'repeated reply', dates_unread: 'dates not read',
};
const RULE_WORDS: Record<string, string> = {
  too_long: 'too long', two_asks: 'two questions', too_dense: 'too dense', form_speak: 'form wording', robot_word: 'robot word',
  shouting: 'capitals', cold_opener: 'cold opener', command_tone: 'command tone', exclaim: 'exclamation', boilerplate: 'boilerplate', no_answer: 'did not answer',
};
/** One line for flagged replies, host takeovers and waiting lessons; '' when all are 0 or absent (D-160). */
function qualityLine(c: CassyWeek): string {
  const parts: string[] = [];
  const flagged = c.flagged ?? 0, takeovers = c.takeovers ?? 0, lessons = c.lessons_new ?? 0;
  if (flagged > 0) {
    const why = (c.flag_counts ?? []).filter((f) => f.n > 0).map((f) => `${FLAG_WORDS[f.flag] ?? f.flag.replace(/_/g, ' ')} ${f.n}`).join(', ');
    parts.push(`${flagged} of ${c.turns} ${c.turns === 1 ? 'reply' : 'replies'} flagged${why ? ` (${why})` : ''}.`);
  }
  if (takeovers > 0) parts.push(`Host stepped in ${plural(takeovers, 'time')}.`);
  if (lessons > 0) parts.push(`${plural(lessons, 'lesson')} waiting.`);
  return parts.length ? `🔎 Cassy: ${parts.join(' ')}` : '';
}
/** D-285: the voice line and the teach list; each only when its count is above 0 (D-160). */
export function cassyLines(c: CassyWeek | null | undefined): string[] {
  if (!c) return [];
  const out: string[] = [];
  if (c.linted > 0) out.push(`🗣 Cassy: ${c.linted} of ${plural(c.turns, 'guest message')} got a reply that broke a voice rule (${c.rules.map((r) => `${RULE_WORDS[r.rule] ?? r.rule.replace(/_/g, ' ')} ${r.n}`).join(', ')})`);
  if (c.misses > 0) {
    const asked = c.teach.map((t) => t.n > 1 ? `${t.words} (${t.n})` : t.words).join(', ');
    out.push(`📚 Cassy had no house answer ${plural(c.misses, 'time')}.${asked ? ` Asked about: ${asked}.` : ''} Teach with: cassy teach: ...`);
  }
  const quality = qualityLine(c);
  if (quality) out.push(quality);
  return out;
}

/** SPEC-10 control 11: who decided what this week. Empty when nobody decided anything — D-160,
 *  the roll-up posts on movement, and "0 confirmed · 0 declined" is not movement. */
export function decisionsLine(rows: WeeklyFinanceInput['decisions']): string {
  const d = rows ?? [];
  const ok = d.reduce((s, r) => s + r.approved, 0), no = d.reduce((s, r) => s + r.rejected, 0);
  if (ok + no === 0) return '';
  const who = d.filter((r) => r.approved > 0).map((r) => `${r.reviewer} ${r.approved}`).join(', ');
  return `🧑‍⚖️ Bookings decided this week: ${ok} confirmed${who ? ` (${who})` : ''} · ${no} declined`;
}
export function weeklyFinanceReport(i: WeeklyFinanceInput): Report {
  const total = i.pending.reduce((s, r) => s + Number(r.gross_amount ?? 0), 0);
  const lines: string[] = [];
  const brk = () => { if (lines.length && lines[lines.length - 1] !== '') lines.push(''); };
  if (i.pending.length) lines.push(`🧾 ${plural(i.pending.length, 'receipt')} awaiting review, ₱${peso(total)} in total`);
  const decided = decisionsLine(i.decisions);
  if (decided) { brk(); lines.push(decided); }
  const cassy = cassyLines(i.cassy);
  if (cassy.length) { brk(); lines.push(...cassy); }
  if (i.overdueLines.length) brk();
  for (const l of i.overdueLines.slice(0, 2)) lines.push(`⏳ ${l}`);
  if (i.warns.length) brk();
  for (const w of i.warns.slice(0, 2)) lines.push(`${w.status === 'fail' ? '🔴' : '🟡'} ${problemSentence(w.check ?? '', w.n, w.d)}`);
  const decision = `Finance week of ${friendlyDate(i.today)}: ${plural(i.pending.length, 'receipt')} pending, ${plural(i.overdueLines.length, 'overdue payout')}, ${plural(i.warns.length, 'health warning')}.`;
  const action = i.overdueLines.length ? 'Chase the overdue payout first.'
    : i.pending.length ? `Confirm the receipts in the admin console: ${i.consoleUrl}`
    : i.warns.length ? 'Open Settings → System health and clear the warnings.'
    : i.cassy && i.cassy.misses > 0 ? `Teach Cassy ${i.cassy.teach.length ? `about ${i.cassy.teach[0].words} ` : ''}with cassy teach: ...` : '';
  return { decision, lines, action };
}

const sourceLabel = (src: string, category: string) => src === 'ocr' ? `receipt, ${category}` : src === 'telegram' ? category : `${category} (${src})`;

export function financeReport(i: FinanceInput): Report | null {
  const count = i.pending.length;
  if (!count && !i.firstOfMonth) return null;
  const total = i.pending.reduce((s, r) => s + Number(r.gross_amount ?? 0), 0);
  const decision = count ? `${plural(count, 'receipt')} awaiting review, ₱${peso(total)} in total.` : 'Books are clean: no receipts awaiting review.';
  const lines: string[] = [];
  if (i.firstOfMonth) lines.push(`Monthly CSV: download Airbnb Transaction History and send the .csv to this chat (last export covered ${i.lastExport ?? 'unknown'}).`);
  const room = 5 - lines.length;
  const shown = i.pending.slice(0, count > room ? room - 1 : room);
  for (const r of shown) {
    lines.push(`${r.transaction_date ? String(r.transaction_date).slice(5) : '—'} · ${r.payee_name ?? '—'} · ₱${peso(r.gross_amount)} · ${sourceLabel(String(r.source ?? ''), String(r.category ?? ''))}`);
  }
  if (count > shown.length) lines.push(`…and ${count - shown.length} more`);
  const action = count ? `Confirm them in the admin console: ${i.consoleUrl}` : i.firstOfMonth ? 'Send this month’s Airbnb CSV to this chat.' : '';
  return { decision, lines, action };
}
