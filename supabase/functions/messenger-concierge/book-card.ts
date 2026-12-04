// D-472 (contract sections 4 and 5): Cassy's one booking card and the chat menu. Pure: the words, the Messenger bodies and the gate; the sends live in index.ts.
// The card is one Messenger button template after Cassy's own answer to a price, date or booking question, once per conversation, English only for every guest.
import { AVAIL_WORD_RE, BOOK_RE, datesOf, PRICE_RE } from './booking.ts';

export const SITE_BOOK_URL = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/';
export const CARD_TEXT = 'You may view open dates and our direct rate here, whenever you are ready. 🌿';
export const CARD_BUTTON = 'View Dates & Reserve'; // 20 characters: Facebook's button title limit
export const CARD_URL = `${SITE_BOOK_URL}?utm_source=messenger`;
export const MENU_TITLE = '📅 View Open Dates & Reserve'; // under Facebook's 30-character menu title limit
export const MENU_URL = `${SITE_BOOK_URL}?utm_source=messenger_menu`;
export const GET_STARTED_PAYLOAD = 'GET_STARTED'; // priority.ts postbackText reads it as a plain "Hi"

// Contract section 7: the once-per-conversation marker is the column concierge_threads.book_card_at (never app_settings, which the public key can read).
// No writer resets it: every thread upsert in index.ts lists its columns, none spreads a whole row.

// ---- Does the guest's message ask about a STAY? (section 7: a stay meaning, not just a word) ----
const PRICE_WORDS_RE = /\b(?:rates?|prices?|pricing|costs?|total|presyo|bayad)\b/i;
const STAY_NOUN_RE = /\b(?:nights?|stays?|staying|rooms?|dates?|weekend|week|month)\b/i;
const RATE_NOUN_RE = /\b(?:rates?|per night|nightly)\b/i;
const MONTH_DAY_RE = /\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}\b|\b\d{1,2}\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\b/i;
/** Something other than the stay: the gate, the pool, a fare, food, parking and the like. It vetoes the price and availability readings (a booking intent still counts). */
const OTHER_TOPIC_RE = /\b(?:gate|pool|fare|tricycle|trike|taxi|grab|jeepney|food|restaurants?|menu|wi-?fi|parking|laundry|airport|mall|pharmacy|hospital|atm|garbage|trash|elevator|lights?|water|electricity|noise|neighbou?rs?)\b/i;
/** A message about a booking that already exists ("I have a booking via Airbnb for Dec 10, what time is check in?"). */
const EXISTING_RE = /\b(?:(?:i|we)(?:'ve| have| had| already have| made| got)\b[^.?!]{0,25}\b(?:book(?:ing|ed)|reserv\w*)|(?:my|our|the existing|an existing) (?:booking|reservation)|(?:book(?:ed|ing)|reserv(?:ed|ation)) (?:via|through|on|in|with|under|na)|already (?:booked|reserved)|airbnb (?:booking|reservation)|(?:booking|confirmation|reservation) (?:ref|id|code|number|no)|check-?in time|what time (?:is|do|can)|nakabook|naka-?book)/i;
const isExisting = (t: string): boolean => EXISTING_RE.test(t);
const hasDate = (t: string, now: Date): boolean => { try { return datesOf(t, now).length > 0; } catch { return false; } };
/** The message asks about dates, a rate or a booking for a stay, and is not about the gate, the pool or a fare, nor an existing booking. */
export function cardAsked(text: string, now: Date = new Date()): boolean {
  const t = String(text ?? '');
  if (!t.trim() || isExisting(t)) return false;
  const other = OTHER_TOPIC_RE.test(t);
  const dated = hasDate(t, now) || MONTH_DAY_RE.test(t);
  if (BOOK_RE.test(t)) return true; // a booking intent that is not about an existing booking
  if (other) return false;
  if (AVAIL_WORD_RE.test(t) && (dated || STAY_NOUN_RE.test(t))) return true; // an availability word with a date or a stay word
  const price = PRICE_RE.test(t) || PRICE_WORDS_RE.test(t);
  return price && (dated || STAY_NOUN_RE.test(t) || RATE_NOUN_RE.test(t)); // a price ask about the stay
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
