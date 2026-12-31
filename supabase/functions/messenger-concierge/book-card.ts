// D-472 (contract sections 4 and 5): Cassy's one booking card and the chat menu. Pure: the words, the Messenger bodies and the gate; the sends live in index.ts.
// The card is one Messenger button template after Cassy's own answer to a price, date or booking question, once per conversation, English only for every guest.
import { datesOf } from './booking.ts';

export const SITE_BOOK_URL = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/';
export const CARD_TEXT = 'You may view open dates and our direct rate here, whenever you are ready. 🌿';
export const CARD_BUTTON = 'View Dates & Reserve'; // 20 characters: Facebook's button title limit
export const CARD_URL = `${SITE_BOOK_URL}?utm_source=messenger`;
export const MENU_TITLE = '📅 View Open Dates & Reserve'; // under Facebook's 30-character menu title limit
export const MENU_URL = `${SITE_BOOK_URL}?utm_source=messenger_menu`;
export const GET_STARTED_PAYLOAD = 'GET_STARTED'; // priority.ts postbackText reads it as a plain "Hi"

// Contract section 7: the once-per-conversation marker is the column concierge_threads.book_card_at (never app_settings, which the public key can read).
// No writer resets it: every thread upsert in index.ts lists its columns, none spreads a whole row.

// ---- Does the guest want to book a NEW stay? (contract section 9: a closed vocabulary; an unknown word = no card) ----
// A blocklist cannot close an open language, so the veto list is gone. Every token of every guest turn on the thread (any age) and of this message must be on CARD_ALLOWED.
// A missed card is fine; a card to a guest who already has a stay is not. Words deliberately absent, never to be added: we us our my kami kita mi namo namin nako ko akin; already still pa na more another
// extra add additional one dugang dagdag isa; booked reserved booking reservation nag naka nakapag nagpa; check out; paid balance bayad gcash deposit; arrive here inside andito; car driver towel.
const MONTHS = 'january february march april may june july august september october november december jan feb mar apr jun jul aug sep sept oct nov dec';
const DAYS = 'monday tuesday wednesday thursday friday saturday sunday mon tue tues wed thu thur thurs fri sat sun';
const WHENS = 'today tonight tomorrow bukas ugma next this';
export const CARD_ALLOWED: ReadonlySet<string> = Object.freeze(new Set((
  'hi hello good morning afternoon evening day maam sir po opo please thanks thank salamat kumusta ' + // greetings and politeness ("thank you": see tokens())
  'how much hm magkano pila price rate rates is are there the a an for per on from to until and or of in at ba ang ng sa what can i want would like may pwede mag ' + // asking words; "mag" only for "pwede po mag book"
  'night nights stay unit room place house overnight weekend week month pax person people adults kids guest guests gabi gabii ' + // stay nouns
  'available availability open vacant vacancy bakante libre ' + 'book reserve ' + MONTHS + ' ' + DAYS + ' ' + WHENS
).split(' ')));
/** An EARLIER turn that is one whole question about the home, by somebody who is still choosing. Whole shapes, never single words: "I have a room for tonight" is made of
 *  harmless words and is a guest (review 2026-12-31). For old turns only. Politeness words are taken off first. */
const POLITE = new Set('hi hello good morning afternoon evening maam sir po pong opo please thanks thank ba'.split(' '));
// Plain check-in/out time and distance/location questions (real test 2026-12-31: they hid the button). The place list is closed too.
// Check-out alone is left out: that question most likely comes from a guest who has a stay (audit 31 Dec).
const IO = '(?:check ?in(?: (?:and )?check ?out)?|check ?out (?:and )?check ?in)(?: time)?';
const PLACE = '(?:the )?(?:airport|gensan airport|sm(?: city| mall| gensan)?|robinsons(?: place| mall)?|kcc(?: mall)?|veranza|s r|downtown|city proper|city center|center|town|terminal|bus terminal|port|fish port)';
const HOME = '(?: (?:it|you|kayo|mo|(?:the|your|inyong) (?:place|unit|house|home)))?';
const ASKED_BEFORE_RE = new RegExp('^(?:' + [
  `(?:what(?: s| is)? time(?: is| for)?(?: the| your| ang)?|when(?: is)?(?: the| your)?|what(?: s| is)(?: the| your)?) ${IO}`,
  `what time (?:can (?:i|we)|pwede(?: mag)?) ${IO}`, `${IO} time`,
  `(?:anong|ano ang|unsa|unsang|unsay) oras(?: pwede)?(?: ang| mag| mo| maka| ka)?(?: mag| maka)? ${IO}`,
  `how far(?: away)?(?: is| are)?${HOME}(?: (?:from |to |sa )?${PLACE}(?: from (?:(?:the |your )?(?:place|unit|house)|here|you))?)?`,
  `(?:gaano|gano|unsa|unsa ka) ?kalayo${HOME}(?: (?:sa|ang|from|to))? ${PLACE}`,
  `(?:malayo|layo)${HOME} (?:sa|from) ${PLACE}`, `pila ka (?:km|kilometro|minutes|minutos) (?:sa|from|to) ${PLACE}`,
  '(?:(?:what(?: s| is)|can i (?:get|have|know)|send(?: me)?|share) )?(?:(?:the|your) )?(?:exact )?(?:location|address)',
  'where (?:is (?:it|the (?:place|unit|house))|are you located|is your (?:place|unit))(?: located)?', // a bare "where are you" can be a guest at the gate
  '(?:saan|asa)(?: ang| mo| kayo)* (?:banda|dapit|location|address|unit|place|lugar)(?: (?:ang|mo|kayo|banda|dapit|location|address|unit|place|lugar|ninyo|niyo|nyo))*',
  '(?:(?:may|meron|is there|do you have|any|with|free)(?: bang| a| any| free)? )?(?:swimming pool|pool|parking|parking space)',
  '(?:do you allow|are|is|can i bring|pwede|allowed)(?: ang| a| the| my)? (?:pets?|dogs?|cats?|aso|pusa)(?: allowed)?', '(?:pets?|dogs?|cats?) allowed',
  '(?:(?:may|meron|wala|any|no|is there|do you have)(?: bang| a| any)? )?(?:mas malaking |bigger )?(?:discounts?|promos?)',
  '(?:(?:may|meron|do you have|can i see)(?: bang| the| any| some)? )?(?:photos?|pictures?|pics)(?: of the (?:unit|place|house|room))?',
].join('|') + ')$');
const askedBefore = (tk: string[]): boolean => ASKED_BEFORE_RE.test(tk.filter((w) => !POLITE.has(w)).join(' '));
const MONTH_SET = new Set(MONTHS.split(' '));
const isNumber = (w: string) => /^\d{1,4}$/.test(w);
const isOrdinal = (w: string) => /^\d{1,2}(?:st|nd|rd|th)$/.test(w);
/** NFKC, lower case, curly quotes, emoji and punctuation to spaces; `12-14`, `12/10`, `2pax` split into pieces ("24th" stays one token). */
function tokens(s: string): string[] {
  const t = String(s).normalize('NFKC').toLowerCase().replace(/[\u2018\u2019\u201B\u2032]/g, "'").replace(/[^\p{L}\p{N}]+/gu, ' ')
    .replace(/(\d)(?!(?:st|nd|rd|th)(?:\s|$))(\p{L})/gu, '$1 $2').replace(/(\p{L})(\d)/gu, '$1 $2').replace(/\bthank you\b/g, 'thank').trim();
  return t ? t.split(/\s+/) : [];
}
/** Every token is allowed ("in" only after a month or before a number, ordinal or month); an empty list is not. */
function allAllowed(tk: string[]): boolean {
  if (!tk.length) return false;
  return tk.every((w, i) => {
    if (w === 'in') return MONTH_SET.has(tk[i - 1] ?? '') || isNumber(tk[i + 1] ?? '') || isOrdinal(tk[i + 1] ?? '') || MONTH_SET.has(tk[i + 1] ?? '');
    return CARD_ALLOWED.has(w) || isNumber(w) || isOrdinal(w);
  });
}
const AVAIL_SET = new Set('available availability open vacant vacancy bakante libre'.split(' '));
const PRICE_SET = new Set('hm magkano pila price rate rates'.split(' '));
const WHEN_SET = new Set([...MONTHS.split(' '), ...DAYS.split(' '), ...WHENS.split(' '), ...'night nights gabi gabii weekend week month room unit'.split(' ')]);
/** Section 9 (3): the current message holds one ask: availability beside a date/night/weekend/week/month/room/unit word; a price word; or book|reserve inside a request phrase. */
function oneAsk(tk: string[]): boolean {
  if (tk.some((w) => AVAIL_SET.has(w)) && tk.some((w) => WHEN_SET.has(w) || isNumber(w) || isOrdinal(w))) return true;
  const s = tk.join(' ');
  if (tk.some((w) => PRICE_SET.has(w)) || /\bhow much\b/.test(s)) return true;
  return /\b(?:(?:i )?(?:want|would like) to|can i|how to|how can i|pwede(?: po)?(?: ba)?(?: mag)?) (?:book|reserve)\b/.test(s);
}
const MONTH_DAY_RE = /\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}\b|\b\d{1,2}\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\b/i;
const hasDate = (t: string, now: Date): boolean => { try { return datesOf(t, now).length > 0; } catch { return false; } };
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
/** Section 9 (1) and (3): the history (every guest turn, any age) and this message are all on the allowed list, and this message holds one ask. */
export function newStayAsk(text: string, priorGuest: string[]): boolean {
  const tk = tokens(text);
  return allAllowed(tk) && oneAsk(tk) && priorGuest.every((p) => allAllowed(tokens(p)) || askedBefore(tokens(p)));
}
/** The conditions, all required: every word of the guest's turns is on the allowed list, this message asks about a stay, and Cassy's reply carries the rate or dates (or asks for them).
 *  `history` is the thread's turns BEFORE this one. No card for an unreadable history, an empty or attachment turn, or a history at the 32-entry cap (older turns are unseen). */
export const HISTORY_CAP = 32;
/** On since 2026-12-31 (Lloyd asked for the button; a photo sent with text now gives no card, see cardAsked). false = the rollback. */
export const CARD = { on: true };

export function cardWanted(text: string, reply: string, history: unknown, now: Date = new Date()): boolean {
  const t = String(text ?? '');
  if (!t.trim() || !Array.isArray(history) || history.length >= HISTORY_CAP) return false;
  const prior: string[] = [];
  for (const h of history as Array<{ role?: unknown; text?: unknown } | null>) {
    if (!h || typeof h !== 'object') return false; // unreadable
    if (h.role === 'guest') { if (typeof h.text !== 'string') return false; prior.push(h.text); }
  }
  return newStayAsk(t, prior) && replyStates(reply, now);
}

/** A photo sent with text = no button: the words alone do not show what it is. (A wider rule, "her reply has the site link", was tried and dropped: a guest with a booking got the button.) */
export const cardAsked = (text: string, reply: string, history: unknown, hasAttachment: boolean, now: Date = new Date()): boolean =>
  !hasAttachment && cardWanted(text, reply, history, now);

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
  if (g.flowStep && !['dates', 'checkout', 'offer'].includes(g.flowStep)) return 'flow_past_dates'; // offer = "Shall we hold those dates?": nothing is held yet, the guest still chooses (real test 2026-12-31)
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
