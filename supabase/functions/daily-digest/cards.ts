// daily-digest stay cards (D-290 chains, guest-details reminder). Pure: data in, card text out, so digest.test.ts runs it.
// Both cards go to OPS and never show guest money. The tap handlers (stc:done, crm:done) live in telegram-expense.
import { DASH_URL, TEMPLATE_MARK, groups, withHeader, type Btn } from '../_shared/cascade-core/format.ts';
import { chainSpan, type Chain } from '../_shared/cascade-core/chains.ts';
import { midStayText, midstaySchedule } from '../_shared/cascade-core/midstay.ts';
import { friendlyDate, type MidStay } from './report.ts';

export type Card = { text: string; buttons: Btn[]; kind: string; ref: string; title: string; detail: string };
const first = (n: string | null | undefined) => String(n ?? '').trim().split(/\s+/)[0] || 'The guest';
const daysBetween = (a: string, b: string) => Math.round((Date.parse(b + 'T00:00:00Z') - Date.parse(a + 'T00:00:00Z')) / 86_400_000);
const bytes = (s: string) => new TextEncoder().encode(s).length;
/** A booking is direct when its calendar uid says so (`direct:<id>`); anything else came through Airbnb. */
const isDirect = (uid: string, source?: string | null) => uid.startsWith('direct:') || source === 'direct';

/** Junctions that fall on `date`, for the "stays on" line. */
export const stayOnFor = (chains: Chain[], date: string, day: 'today' | 'tomorrow') =>
  chains.filter((c) => c.junction_date === date).map((c) => ({ guest: first(c.guest_name), junction: c.junction_date, day }));

/** Mid-stay nudge for an in-house booking, counted from the start of the whole chained stay (D-290). */
export function midStayFor(row: { uid?: string | null; guest: string; checkin_date: string; checkout_date: string; nights?: number | null }, today: string, chains: Chain[]): MidStay | null {
  const span = row.uid ? chainSpan(row.uid, row.checkin_date, row.checkout_date, chains) : null;
  const start = span?.start ?? row.checkin_date;
  const nights = span ? daysBetween(span.start, span.end) : Number(row.nights ?? daysBetween(row.checkin_date, row.checkout_date));
  const night = daysBetween(start, today) + 1;
  return nights < 3 || night !== 2 ? null : { guest: row.guest, night, nights };
}

/** One OPS card per chain junction: what happened, then Marifel's steps in Airbnb. Done button when the callback fits 64 bytes. */
export function chainCard(c: Chain): Card {
  const j = friendlyDate(c.junction_date), g = String(c.guest_name ?? '').trim() || 'The guest';
  const aFirst = !isDirect(c.first_uid, c.first_source), aNext = !isDirect(c.next_uid);
  const what = aFirst && aNext ? 'two Airbnb bookings' : !aFirst && !aNext ? 'two direct bookings' : 'two bookings (one Airbnb, one direct)';
  const happened = `${g} stays ${friendlyDate(c.first_checkin)} to ${friendlyDate(c.next_checkout)} on ${what}, joined ${j}. No turnover and no cleaning on ${j}.`;
  const a = c.first_code ?? 'the first booking', b = c.next_code ?? 'the second booking';
  const steps: string[] = [];
  if (aFirst) steps.push(`On ${a} (ends ${j}) skip "Checkout Reminder w/ Next Guest" and "5.2 After Departure".`);
  else steps.push(`${a} is a direct booking: our messages already adjust.`);
  if (aNext) steps.push(`On ${b} (starts ${j}) skip "2. Pre-Arrival Welcome" and send a short note instead of re-asking IDs (the booking confirmation went out automatically).`);
  else steps.push(`${b} is a direct booking: our messages already adjust.`);
  if (aFirst || aNext) steps.push('Keep the same door code for the whole stay.');
  if (aFirst && aNext) steps.push("Next time use Airbnb's Change reservation to extend instead of a second booking.");
  const todo = aFirst || aNext
    ? ['Marifel, in Airbnb:', ...steps.map((s, i) => `${i + 1}. ${s}`)]
    : ['Our messages already adjust, no Airbnb action.', 'Keep the same door code for the whole stay.'];
  const cb = c.first_code ? `stc:done:${c.junction_date}:${c.first_code}` : '';
  return {
    text: withHeader('attention', `${first(g)} stays on`, groups([happened], todo)),
    buttons: cb && bytes(cb) <= 64 ? [{ text: '✅ Done', callback_data: cb }] : [],
    kind: 'stay_continues', ref: `${c.junction_date}:${c.first_code ?? c.first_uid}`.slice(0, 100),
    title: `${first(g)} stays on across ${j} (two bookings): no turnover`.slice(0, 200), detail: happened,
  };
}

export type DetailsStay = { guestId: string; guest: string; checkin: string; code?: string | null; source?: string | null };

/** The guest-details reminder: one OPS card per stay, with an Open guest link and a Saved button. */
export function detailsCard(s: DetailsStay, today: string): Card {
  const chat = s.source === 'direct' ? 'Messenger' : 'Airbnb';
  const line = `Guest details not saved yet: ${s.guest} ${s.checkin >= today ? 'arrives' : 'arrived'} ${friendlyDate(s.checkin)}${s.code ? ` (${s.code})` : ''}. Save the names, mobile number and ID photos they sent in the ${chat} chat to the dashboard.`;
  return {
    text: withHeader('attention', 'guest details', groups([line])),
    buttons: [{ text: 'Open guest', url: `${DASH_URL}guests/${s.guestId}` }, { text: '✅ Saved', callback_data: `crm:done:${s.checkin}:${s.guestId}` }],
    kind: 'guest_details', ref: `${s.checkin}:${s.guestId}`,
    title: `Save guest details: ${s.guest}, ${friendlyDate(s.checkin)}`.slice(0, 200), detail: line,
  };
}

// ── D-451: the free mid-stay clean ──────────────────────────────────────────────────────────────────────────────
// The mid-stay guest message is no longer sent automatically. On an offer day (stay start + 3, +8, +13 ...) the admin gets one OPS card with the
// message to send by hand; on each clean day (offer day + 1) the cleaners get a Staff task. A chained stay is one stay (chainSpan).
export type StayRow = { uid?: string | null; guest_name?: string | null; raw_summary?: string | null; checkin_date: string; checkout_date: string };
export type MidStayClean = { start: string; end: string; n: number; of: number; first: string; name: string };
const addDays = (d: string, n: number) => { const x = new Date(d + 'T00:00:00Z'); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };

/** Offers and cleans due `today`, one per STAY (rows of a chain share a start, so they count once). Rows whose stay includes today, check-in and check-out day too. */
export function midStayPlan(rows: StayRow[], today: string, chains: Chain[]): { offers: MidStayClean[]; cleans: MidStayClean[] } {
  const offers: MidStayClean[] = [], cleans: MidStayClean[] = [], seen = new Set<string>();
  for (const r of rows) {
    const checkin = String(r.checkin_date), checkout = String(r.checkout_date);
    const span = r.uid ? chainSpan(String(r.uid), checkin, checkout, chains) : null;
    const start = span?.start ?? checkin, end = span?.end ?? checkout;
    if (seen.has(start)) continue;
    seen.add(start);
    const s = midstaySchedule({ start, end, today });
    if (!s.offer && !s.clean) continue;
    const raw = String(r.guest_name ?? '').trim() || (String(r.raw_summary ?? '').trim().toLowerCase() !== 'reserved' ? String(r.raw_summary ?? '').trim() : '');
    const item: MidStayClean = { start, end, n: s.n, of: s.of, first: raw ? raw.split(/\s+/)[0] : 'the guest', name: raw };
    (s.offer ? offers : cleans).push(item);
  }
  return { offers, cleans };
}

/** The OPS card for an offer day. The full message sits under a 📨 ⤵ block (last), so Show as text and Revise appear. No money, phone or e-mail. */
export function midStayOfferCard(o: MidStayClean, today: string): Card {
  const clean = friendlyDate(addDays(today, 1));
  const what = `Mid-stay clean offer: ${o.first}, clean ${o.n} of ${o.of} would be tomorrow (${clean}).`;
  const stay = `Stay ${friendlyDate(o.start)} to ${friendlyDate(o.end)}.`;
  const text = withHeader('guest', 'mid-stay clean offer', groups([what, stay],
    ['Do: send it by hand if you want to offer it (Show as text, then long-press to copy).', 'The cleaners get a reminder task on the clean day (only go in if the guest said yes).'])) +
    `

${TEMPLATE_MARK.trim()} ⤵
${midStayText(o.name ? o.first : 'there')}`;
  return { text, buttons: [], kind: 'midstay_offer', ref: `${o.start}:${o.n}`, title: what.slice(0, 200), detail: what };
}

/** The Staff task for a clean day: first name only, no phone, PIN or money. `due` is the clean day. */
export function midStayCleanTask(o: MidStayClean, today: string): { ref: string; title: string; detail: string; due: string } {
  return {
    ref: `${o.start}:${o.n}`,
    title: `Mid-stay clean today: ${o.first} (only if the guest said yes - check with Marifel)`,
    detail: `Clean ${o.n} of ${o.of} of ${o.first}'s stay (${friendlyDate(o.start)} to ${friendlyDate(o.end)}). Only go in if the guest said yes; Marifel knows.`,
    due: today,
  };
}

/** Files one Staff task per clean via midstay_clean_task_v1 (idempotent per stay and clean, so reruns never duplicate). A failure is logged, never thrown. Returns how many calls succeeded. */
export async function openMidStayCleanTasks(db: { rpc: (name: string, args: Record<string, unknown>) => PromiseLike<{ error?: { message?: string } | null }> },
  propertyId: string, cleans: MidStayClean[], today: string): Promise<number> {
  let ok = 0;
  for (const o of cleans) {
    const t = midStayCleanTask(o, today);
    try {
      const { error } = await db.rpc('midstay_clean_task_v1', { p_property_id: propertyId, p_source_ref: t.ref, p_title: t.title, p_detail: t.detail, p_due: t.due });
      if (error) console.warn(`midstay_clean_task_v1 ${t.ref}: ${String(error.message).slice(0, 160)}`);
      else ok++;
    } catch (e) { console.warn(`midstay_clean_task_v1 ${t.ref} threw: ${String(e).slice(0, 160)}`); }
  }
  return ok;
}
