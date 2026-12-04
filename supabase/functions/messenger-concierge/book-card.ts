// D-472 (contract sections 4 and 5): Cassy's one booking card and the chat menu. Pure: the words, the Messenger bodies and the gate; the sends live in index.ts.
// The card is one Messenger button template after Cassy's own answer to a price, date or booking question, once per conversation, English only for every guest.
import { AVAIL_WORD_RE, datesOf } from './booking.ts';

export const SITE_BOOK_URL = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/';
export const CARD_TEXT = 'You may view open dates and our direct rate here, whenever you are ready. 🌿';
export const CARD_BUTTON = 'View Dates & Reserve'; // 20 characters: Facebook's button title limit
export const CARD_URL = `${SITE_BOOK_URL}?utm_source=messenger`;
export const MENU_TITLE = '📅 View Open Dates & Reserve'; // under Facebook's 30-character menu title limit
export const MENU_URL = `${SITE_BOOK_URL}?utm_source=messenger_menu`;
export const GET_STARTED_PAYLOAD = 'GET_STARTED'; // priority.ts postbackText reads it as a plain "Hi"

// Contract section 7: the once-per-conversation marker is the column concierge_threads.book_card_at (never app_settings, which the public key can read).
// No writer resets it: every thread upsert in index.ts lists its columns, none spreads a whole row.

// ---- Does the guest want to book a NEW stay? (contract section 8: three independent conditions, all required) ----
// A missed card is fine; a card to a guest who already has a stay is not. Every list is matched on whole words.
const MONTH_DAY_RE = /\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}\b|\b\d{1,2}\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\b/i;
const hasDate = (t: string, now: Date): boolean => { try { return datesOf(t, now).length > 0; } catch { return false; } };
/** A date, a range, a night, a week, a month or a weekday (English, Tagalog, Bisaya). */
const WHEN_WORD_RE = /\b(?:nights?|gabi|gabii|gabe|weeks?|weekend|months?|buwan|semana|linggo|sabado|domingo|lunes|martes|miyerkules|miyerkoles|huwebes|biyernes|byernes|sab|mon|tue|tues|wed|thu|thur|thurs|fri|sat|sun|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b/i;
const AVAIL_EXTRA_RE = /\b(?:vacant|vacancy|libre|walang laman)\b/i;
/** About a night, a stay, a unit or the dates (a price ask needs one of these unless it is a bare first-message ask). */
const STAY_WORD_RE = /\b(?:nights?|gabi|gabii|gabe|stay|stays|staying|rooms?|units?|dates?|weekend|weeks?|months?|per night|nightly)\b/i;
const PRICE_ASK_RE = /\b(?:how much|magkano|tagpila|pila|price|prices|pricing|rates?|cost|costs|hm|presyo|bayad)\b/i;
/** "Magkano po?", "hm po", "pila?": the whole message is the price ask. */
const BARE_PRICE_RE = /^\W*(?:(?:how much|magkano|tagpila|pila|price|rate|hm)\b[\s,.!?]*(?:(?:po|ba|ang|naman|na|is it|please|pls)\b[\s,.!?]*)*)$/i;
const GREETING_RE = /^\W*(?:(?:hi+|hello+|hey+|helo|good\s+(?:morning|afternoon|evening|day)|magandang\s+\w+|maayong\s+\w+|kumusta|kamusta|musta|po|there|cassy|cascade|everyone|team|guys|get started)\b[\s,.!?]*)+$/i;
/** Something other than the stay: the gate, the pool, a fare, food, a kitchen, a massage, a van and the like. It vetoes the reading of THIS message. */
const OTHER_TOPIC_RE = /\b(?:gate|pool|fare|tricycle|trike|taxi|grab|jeepney|van|vans|food|restaurants?|menu|wi-?fi|parking|laundry|airport|mall|pharmacy|hospital|doctor|clinic|atm|garbage|trash|elevator|lights?|water|electricity|noise|neighbou?rs?|kitchen|massage|spa|smoke|alarm|tour|tours|rental|delivery)\b/i;
/** Section 8 (3): a guest turn that shows an existing stay or booking, in English, Tagalog and Bisaya. Whole words; it vetoes the card whichever turn of the last 7 days holds it. */
const VETO_RE = new RegExp(String.raw`\b(?:` + [
  'extend|extends|extended|extension|extending',
  '(?:late|early)\\W?(?:check\\W?(?:in|out)|checkin|checkout)',
  'check\\W?in\\W+today|checking\\W?in|check\\W?out\\W+today',
  'extra\\W+(?:pax|person|persons|people|bed|beds|towel|towels|guest|guests|mattress|pillow|pillows)',
  '(?:my|our)\\W+(?:stay|booking|reservation|room|unit|aircon|reserve)',
  '(?:booking|reservation|reserve|stay)\\W+(?:ko|namo|namin|nako|nila|ni)',
  'booked\\W+already|already\\W+(?:booked|reserved|paid)|nakabook|naka\\W?book|nag\\W?book\\W+na|nakareserve|na\\W?book\\W+na',
  'confirmed|confirmation',
  'airbnb|agoda|expedia|booking\\.com',
  'door\\W+code|door\\W+lock|passcode|pin|code|wi-?fi\\W+password|wi-?fi|password',
  'naa\\W+mi|naa\\W+ko|nasa\\W+mi|andito|nandito|dito\\W+na|we\\W+are\\W+here|we\\W?re\\W+here|i\\W+am\\W+here|we\\W+arrived|we\\W+arrive|arriving|arrive|arrival|dumating|nakarating|naabot',
  'broken|sira|guba|aircon|air\\W?con|ac|no\\W+water|brownout|blackout|walang\\W+tubig|walay\\W+tubig|walay\\W+kuryente|walang\\W+kuryente|leak|leaking|clogged',
  'refund|refunds|cancel|cancelled|canceled|cancellation|change\\W+(?:the\\W+|our\\W+|my\\W+)?dates?|reschedule|rebook',
  'complaint|complain|complaints|doctor|smoke|emergency|gate',
].join('|') + String.raw`)\b`, 'i');
/** Section 8 (2): Cassy's own reply states a rate or nightly amount, open or booked dates, or asks for the dates or guest count of a new stay. */
const REPLY_MONEY_RE = /(?:₱|\bphp\b|\bpesos?\b|\bp(?=\d))\s?\d[\d,]*(?:\.\d+)?|\b\d[\d,]*(?:\.\d+)?\s*(?:pesos?|php|per night|\/\s?night|a night|nightly)\b/i;
const REPLY_STATE_RE = /\b(?:available|availability|open|vacant|bakante|bakanti|libre|booked|fully booked|taken|occupied|wala na|no vacancy)\b/i;
const REPLY_ASK_RE = /\b(?:what|which|anong|unsa|saang)\W+(?:dates?|day|days|petsa|date range)\b|\bhow many\W+(?:guests?|people|pax|persons|of you|adults)\b|\b(?:ilan|pila)\W+(?:po\W+)?(?:ang\W+)?(?:guests?|kayo|tao|pax|kamo|ka\W+tao)\b|\bcheck\W?in\W+and\W+check\W?out\b|\b(?:share|send|give|tell)\W+(?:me\W+|us\W+)?(?:your\W+|the\W+)?(?:dates?|travel dates|stay dates)\b|\bilang\W+gabi\b|\bhow many\W+nights\b/i;
export function replyStates(reply: string, now: Date = new Date()): boolean {
  const r = String(reply ?? '');
  if (!r.trim()) return false;
  if (REPLY_MONEY_RE.test(r)) return true;
  if (REPLY_ASK_RE.test(r)) return true;
  return REPLY_STATE_RE.test(r) && (MONTH_DAY_RE.test(r) || hasDate(r, now)); // open or booked dates: the state word beside a date
}
/** Section 8 (1): a NEW-stay question by an allowlist of intent shapes. `priorGuest` = the guest's earlier turns on this thread (before this one). */
export function newStayAsk(text: string, priorGuest: string[], now: Date = new Date()): boolean {
  const t = String(text ?? '').trim();
  if (!t || OTHER_TOPIC_RE.test(t)) return false;
  const dated = hasDate(t, now) || MONTH_DAY_RE.test(t) || WHEN_WORD_RE.test(t);
  if ((AVAIL_WORD_RE.test(t) || AVAIL_EXTRA_RE.test(t)) && dated) return true; // (a) availability word with a date, range, night, week or month
  if (PRICE_ASK_RE.test(t) && (STAY_WORD_RE.test(t) || hasDate(t, now) || MONTH_DAY_RE.test(t))) return true; // (b) a price ask about a night, stay, unit or dates
  if (BARE_PRICE_RE.test(t) && priorGuest.every((p) => GREETING_RE.test(p))) return true; // (b) a bare price ask on a first message (only greetings before)
  return /\b(?:book|reserve|magpa-?book|pa-?book|mag-?book|mag-?reserve|i-?book)\b/i.test(t); // (c) book or reserve as a verb in a request (the noun "booking" and the past "booked" never match; a possessive is vetoed)
}
/** The three conditions, all required: the guest's text asks about a NEW stay, Cassy's reply carries the rate or dates (or asks for them), and no guest turn of the last
 *  7 days (this one included) shows an existing stay. `history` is the thread's turns BEFORE this one; anything but an array = a failed read = no card. */
export function cardWanted(text: string, reply: string, history: unknown, now: Date = new Date()): boolean {
  const t = String(text ?? '');
  if (!t.trim() || !Array.isArray(history)) return false;
  const guest = (history as Array<{ role?: unknown; text?: unknown; at?: unknown }>).filter((h) => h && h.role === 'guest').map((h) => ({ text: String(h.text ?? ''), at: Date.parse(String(h.at ?? '')) }));
  const weekAgo = now.getTime() - 7 * 86_400_000;
  if (VETO_RE.test(t) || guest.some((g) => (Number.isNaN(g.at) || g.at >= weekAgo) && VETO_RE.test(g.text))) return false; // 3: the veto wins
  return newStayAsk(t, guest.map((g) => g.text), now) && replyStates(reply, now);
}

/** The Send API body: a button template with one web_url button. RESPONSE window: it follows Cassy's reply to the guest's own message. */
export function cardPayload(psid: string) {
  return {
    recipient: { id: psid }, messaging_type: 'RESPONSE',
    message: { attachment: { type: 'template', payload: { template_type: 'button', text: CARD_TEXT, buttons: [{ type: 'web_url', url: CARD_URL, title: CARD_BUTTON }] } } },
  };
}

export type CardGate = {
  mode: string;                 // only 'auto' sends anything
  replySent: boolean | void;    // false = Messenger refused the reply; void = a probe (nothing is sent anywhere)
  text: string;                 // the guest's message
  asked: boolean;               // a price, date or booking question
  staying: boolean;             // staying now (stayingNow, which includes a verified stay)
  verified: boolean;
  hostHeld: boolean;            // a person holds the chat
  handoff: boolean;
  hostOpen: number;             // open host matters on this thread
  risk: string;
  flowStep: string | null;      // the active booking flow's step
  hasBooking: boolean;          // this thread already made a booking (lastRef)
  longStay: boolean;            // 28 nights or more: the host arranges it
};
/** The reason the card is NOT sent, or null when it may go. */
export function cardBlock(g: CardGate): string | null {
  if (g.mode !== 'auto') return 'mode';
  if (g.replySent === false) return 'reply_failed';
  if (!g.text || !g.asked) return 'not_asked';
  if (g.staying || g.verified) return 'staying';
  if (g.hostHeld) return 'host_held';
  if (g.handoff || g.hostOpen > 0) return 'handoff';
  if (g.risk !== 'routine') return 'risk';
  if (g.flowStep && g.flowStep !== 'dates' && g.flowStep !== 'checkout') return 'flow_past_dates';
  if (g.hasBooking) return 'booked';
  if (g.longStay) return 'long_stay';
  return null;
}

/** ?profile=set: get_started plus ONE persistent menu item. ?profile=clear (the rollback) deletes exactly these two fields. */
export const PROFILE_SET_BODY = {
  get_started: { payload: GET_STARTED_PAYLOAD },
  persistent_menu: [{ locale: 'default', composer_input_disabled: false, call_to_actions: [{ type: 'web_url', title: MENU_TITLE, url: MENU_URL }] }],
};
export const PROFILE_CLEAR_BODY = { fields: ['persistent_menu', 'get_started'] };

// deno-lint-ignore no-explicit-any
type MarkerDb = { from: (t: string) => any };
/** Any open handoff of the guest's, any risk, any age (a pending 28-night request is one): a fresh read. null = the read failed. */
async function openHandoffs(db: MarkerDb, psid: string): Promise<number | null> {
  const { data, error } = await db.from('concierge_handoffs').select('id').eq('psid', psid).eq('status', 'open').limit(1);
  if (error) return null;
  return Array.isArray(data) ? data.length : 0;
}
/** The once-per-conversation send (section 7). No open handoff (a failed read = no card); then the claim
 *  `update concierge_threads set book_card_at = now where psid = X and book_card_at is null` returning the row: exactly one row back = send,
 *  anything else (an error, a missing column, zero rows) = no card. A refused send leaves the marker set: never a second card. Never throws; one log line per failure. */
export async function sendCardOnce(db: MarkerDb, psid: string, send: (psid: string) => Promise<boolean>, nowIso: string, log: (m: string) => void = () => {}): Promise<'sent' | 'skipped' | 'failed'> {
  try {
    const open = await openHandoffs(db, psid);
    if (open === null) { log('book_card_handoff_read_failed'); return 'failed'; }
    if (open > 0) return 'skipped';
    const { data, error } = await db.from('concierge_threads').update({ book_card_at: nowIso }).eq('psid', psid).is('book_card_at', null).select('psid');
    if (error) { log(`book_card_marker_failed ${String(error.message ?? error).slice(0, 160)}`); return 'failed'; }
    if (!Array.isArray(data) || data.length !== 1) return 'skipped';
    if (await send(psid)) return 'sent';
    log(`book_card_not_sent ${psid.slice(-6)}`); // the marker stays set
    return 'failed';
  } catch (e) { log(`book_card_failed ${String(e).slice(0, 160)}`); return 'failed'; }
}
