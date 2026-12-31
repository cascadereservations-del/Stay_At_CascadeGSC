// Messenger book intent (booking PRD §A, session 27). Pure functions, no I/O: a code-driven
// slot-filling flow that index.ts runs BEFORE the model. The model never books; it only answers
// questions. State is one jsonb on concierge_threads.booking_flow.
import { cardOn, currentCard, isLongStay, legacyBalance, ownPrices, quote, type Quote, type RateCard } from '../_shared/cascade-core/pricing.ts';
// D-268 / D-269: every guest-facing word lives in persona.ts; this file decides the move and seals the facts.
import { parseEmail, parsePhone } from '../_shared/guest-chat-parse.ts'; // record booking phase 2: parsers live in _shared (guest-facebook-enrich uses them); re-exported below
import * as P from './persona.ts';
import { thinPo } from './voice.ts'; // read inside functions only (voice.ts imports this file)
export { botReply, CASSY_INTRO, cancelReply, greetBlock, greeting, paymentPromise, pick } from './persona.ts';

/** Register: en = Native English protocol, tl = Native Filipino (Taglish, purposeful po), bis = Native Bisaya (Bislish, no po). */
export type Lang = 'en' | 'tl' | 'bis';
export type Flow = {
  /** SPEC-31 s1: 'cancel_requested' = the guest asked to cancel or change while the hold was open; the host decides.
   *  SPEC-33 s2: 'receipt_declined' = the host tapped Decline on the receipt; the host follows up by hand. */
  step: 'dates' | 'checkout' | 'pax' | 'offer' | 'contact' | 'confirm' | 'await_receipt' | 'receipt_sent' | 'confirmed' | 'cancelled' | 'cancel_requested' | 'receipt_declined';
  checkin?: string; checkout?: string; pax?: number; phone?: string; email?: string | null;
  /** SPEC-14 (D-184): the name for the reservation, asked in the details step; it wins over the Facebook profile name. */
  name?: string;
  /** The next ask already carried the full-name request (owner 2026-11-29). Picks the wording only; it never gates a step. */
  full_name_asked?: boolean;
  /** s138 (D-428): every stay is paid in full to confirm, so this is always true on a new booking; kept for stored flows and the host card's reader */
  pay_full?: boolean; asked?: 'availability' | 'question' | null;
  /** SPEC-28 section 2: the first message also asked something besides availability ("is Oct 26 to 28 open? is there wifi?") */
  question?: boolean;
  /** session 28: the guest's register, re-read on every turn - 'tl' = Taglish with "po" (Tagalog or Bisaya guests) */
  lang?: Lang;
  bis_turns?: number; // consecutive Bisaya guest turns (settleLang)
  /** A tier discount taken off before the guest pays (only in the chat of their own earlier stay). */
  off?: { label: string; amount: number };
  booking_id?: string; ref?: string; deposit?: number; total?: number; hold?: boolean; hold_expires_at?: string | null;
  receipt_token?: string; receipt_expires_at?: string; started_at: string; updated_at: string;
  /** SPEC-31 s3: a photo reached us outside the upload (lapsed hold, second photo); the host matches it by hand. */
  photo_at?: string;
  /** SPEC-44: when a paid claim last re-posted Finance's request card (once an hour per booking). */
  paid_bump_at?: string;
  /** Live 2026-09-26 (Suzanne): the nearest open window we offered after a reserved line; a plain yes takes it. */
  alt?: Window;
  /** Live 2026-09-28 (Suzanne, Lloyd: "convert the guest in the optimal number of responses"): the guest already said yes
   *  to the offered window, so after the guest count the flow goes straight to the details - no second "set it aside?". */
  agreed?: boolean;
  /** The offered window's price was already given (a price question at the dates step): it is not repeated. */
  quoted?: boolean;
  /** SPEC-39 4.4: children in the party ("2 adults with 1 kid"); `pax` is the total. */
  children?: number;
  /** SPEC-39 3.6b: the guest's tone, read once when the details complete (toneOf), so a re-shown card keeps its voice. */
  tone?: P.Tone;
  /** SPEC-45: ID reads of guest photos today (Manila day), capped per thread (id-capture.ts). */
  id_reads?: { day: string; n: number };
};

export const BOOK_RE = /\b(book(ing)?|reserve|reservation|magpa-?book|pa-?book|i-?book|mag-?reserve|hold (the|my|our) dates|arrange (it|the booking)|(do|settle) it here|here in (the|this) chat|dito (po )?sa chat|diri sa chat)\b/i; // session 30: invitations now offer the chat route, so its natural answers start the flow
/** SPEC-44: "bayad na po", "nagbayad na", "nasend ko na", "gi-send na nako", "gcash na po", "I transferred it" - a claim, not a
 *  question ("paano mag-transfer?", "nabayaran na ba?", "magkano bayad"), not something else sent ("sent my ID po"), and not a bare
 *  "transfer" ("we want to transfer the dates"). Fable audit (s76) widened the words and added the exclusions. Opus round 2: a
 *  negation or a later payment never fires ("not paid yet", "hindi pa ako nakabayad", "mag-bayad ako mamaya", "bayad later po"). */
const PAID_WORD_RE = /\b(paid|sent|na[- ]?send|gi-?send|(?:nag|naka|nakapag|na)?bayad|nabayaran|bayran|gcash na|na-?gcash|transferred|transfer done)\b/i;
const NOT_PAID_RE = /\?|^\s*(how|where|when|what|can|could|should|is|did|pwede|puwede|paano|pano|saan|kailan|unsaon|asa|unsa)\b|\b(magkano|how much|tagpila)\b|\b(not|hindi|di|wala|later|mamaya|yet)\b|\bmag-?bayad\b|\b(sent|na[- ]?send|gi-?send)\b(\s+(?:ko|na|po|nako|you|to you))*\s+(?:my|our|the|ang|akong|amo)\s+(?:valid\s+)?(?:ids?|photos?|pics?|pictures?|details|info|selfie|passport|license)\b/i;
export const paidClaim = (t: string): boolean => PAID_WORD_RE.test(t) && !NOT_PAID_RE.test(t);
/** s78 (Angel replay turns 13 and 19): a booked guest names WHEN they will pay - on arrival ("pay the deposit pag nasa area na",
 *  "deposit upon check-in") or later ("we will send the deposit tomorrow po"). Neither is a paid claim. A PAY VERB within 40
 *  characters of the timing, either order, and a money word in the message (Fable audit f3c4126: "Is the deposit refundable at
 *  check-in?" and "What time is check in? We arrive tonight, is the unit full?" are questions, not timing proposals). */
const PAY_MONEY_RE = /\b(?:deposit|balance|bayad\w*|(?:ba)?bayaran|magbayad|payment|pay|dp|down ?payment|full|remaining)\b/i;
const PAY_VERB = String.raw`\b(?:pay|paying|send|sending|bayad\w*|(?:ba)?bayaran|magbayad|settle|transfer|i-?send|hand(?: it)? over|give|ibigay|abot)\b`;
const PAY_ARRIVE = String.raw`\b(?:on arrival|upon arrival|arrival|pag[- ]?dating|pag[- ]?abot|when (?:we|i) (?:arrive|get there|check in)|(?:at|upon|on|sa) check-?in|(?:pag|kung|when|once) (?:nasa|andyan|andito|naa|nandyan|nandito|we'?re|we are|i'?m)\b[^.?!\n]{0,15}\b(?:area|there|here|unit|place|na))\b`;
const PAY_LATER = String.raw`\b(?:tomorrow|tmrw|bukas|later|mamaya|ugma|tonight|mamayang gabi)\b`;
const payNear = (a: string, b: string) => new RegExp(String.raw`${a}[^.?!\n]{0,40}${b}|${b}[^.?!\n]{0,40}${a}`, 'i');
const ARRIVE_PAY_RE = payNear(PAY_VERB, PAY_ARRIVE), LATER_PAY_RE = payNear(PAY_VERB, PAY_LATER);
export function payTiming(text: string): 'arrival' | 'later' | null {
  if (!PAY_MONEY_RE.test(text)) return null;
  return ARRIVE_PAY_RE.test(text) ? 'arrival' : LATER_PAY_RE.test(text) ? 'later' : null;
}
export const CANCEL_RE = /\b(cancel|stop|wag na|huwag|never ?mind|nevermind|not now|forget it|change of plans|di na tuloy|hindi na tuloy|dili na|wag na lang)\b/i;
const YES_RE = /^\s*(yes|yes po|oo|oo po|sige|sige po|go|confirm|confirmed|ok|okay|okay po|ok po|proceed|tama|correct|yup|yep|y)\s*[.!]*\s*$/i;
const SKIP_RE = /^\s*(skip|wala|none|no email|no)\s*[.!]*\s*$/i;
const PAY_WORD = String.raw`\b(?:pay|paid|payment|bayad\w*|(?:ba)?bayaran|balance|send|transfer|gcash)\b`, A_DATE = String.raw`\b(?:jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\.?\s*\d{1,2}\b|\b\d{1,2}[\/-]\d{1,2}\b`;
/** After the hold: a payment word within a few words of a date - that date is the payment day, not a new stay. */
const PAY_DAY_RE = new RegExp(String.raw`(?:${A_DATE})[^.?!\n]{0,20}${PAY_WORD}|${PAY_WORD}[^.?!\n]{0,20}(?:${A_DATE})`, 'i');
/** A request to move the stay (after the hold, new dates alone are not one). */
const CHANGE_RE = /\b(move|change|instead|rather|make it|reschedule|resched|extend|shorten|adjust|switch|baguhin|ibahin|palit\w*|ilis\w*|usb\w*|usab\w*|ibalhin\w*|ilipat|lipat\w*)\b/i;
/** A guest-count word: a number beside it is a correction of the party, not a phone or a date. */
const PAX_WORD_RE = /\b(guest|pax|person|people|tao|tawo|adult|kami|kabuok|mi\b|kids?|child|children)/i;
/** Incident 2026-10-07 (Angel, "Avajlable po oct 8-11?" started no flow, so the model said "available" alone - no rate, no
 *  party ask, no hold): the availability word as guests type it - "available", "availble", "avalable", "avajlable", "avl",
 *  "availability", "bakante", "bakanti". A letter-shape rule rather than a list; a date is still needed to start the flow. */
const AVAIL_WORD = String.raw`av[a-z]{0,3}l[a-z]{0,3}b[a-z]{0,5}|ava[a-z]{0,2}ble|avai?l|avl|ba?kant[ei]`;
const AVAIL_RE = new RegExp(String.raw`\b(?:${AVAIL_WORD}|vacant|open|free|may (?:vacancy|slot)|meron pa)\b`, 'i');
/** The narrower ask (no "free" or "meron pa"), for rolledPastStay and index.ts's past-stay reply - one word rule everywhere. */
export const AVAIL_WORD_RE = new RegExp(String.raw`\b(?:${AVAIL_WORD}|open)\b`, 'i');
/** 2026-12-30 (Irish, "Hello po available"): does the message ask whether the HOME is free, without naming a stay? A clause counts
 *  only when every word is one of these, so "is the hair dryer available?" and "what time does the gate open?" do not.
 *  'pure' = nothing else is asked, so code writes the whole answer; 'mixed' = the model answers the rest. */
const ASK_WORDS = new Set(('hello hi hey good morning afternoon evening day magandang umaga hapon gabi maam mam madam sir miss host po opo ask lang sana inquire inquiry inquiring about just '
  + 'is are am i we may do does you your yours have has u ur meron mayroon naa moy mo any the a an this that it its ang ba pa kayo kayong ninyo nyo inyong still po ko namin sa at for in of on right currently cascade hideaway '
  + 'unit room rooms house home place property space bnb airbnb staycation stay book booking date dates night nights slot slots vacancy vacancies there bukas can wanna want to know if kung check thanks thank salamat please pls '
  + 'pax person persons people guest guests adult adults kids children kami lang na bang yung yun yan ito siya paba poba bay ni bai one two three four family group couple long short longer term stays us our me my your be will would '
  + 'pwede puwede bukas karon ngayon now currently mag magstay mag-stay mastay rent rental transient whole entire cozy').split(' '));
const ASK_MORE = /^(?:\d{1,2}|how|much|magkano|hm|rate|rates|price|per|jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?|weekends?|weekdays?|week|month|next|when|what|which|kailan|kanus-?a)$/;
const HOME_FREE_RE = new RegExp(String.raw`\b(?:${AVAIL_WORD}|vacan\w*|openings?|open|libre|available(?:pa|po|ba)+)\b`, 'i');
/** A looser reading, for a message openAsk does not know every word of: an availability word beside the home itself. */
export const asksHomeFree = (text: string): boolean => text.split(/[.,;:?!\n]+/).some((c) => HOME_FREE_RE.test(c) && !AMENITY_RE.test(c) && /\b(?:unit|home|house|place|property|bnb|airbnb|stay|book(?:ing)?)\b/i.test(c) && !/\b(?:in|inside|at|sa loob ng) (?:the |your )?(?:unit|home|house|place|property)\b/i.test(c));
export function openAsk(text: string): 'pure' | 'mixed' | null {
  let ask = false, more = false;
  for (const c of text.toLowerCase().replace(/ma'am/g, 'maam').split(/[.,;:?!\n]+|\b(?:and|tapos|then)\b/)) {
    const words = c.match(/[\p{L}\d'-]+/gu) ?? [];
    if (!words.length) continue;
    const rest = words.filter((w) => !ASK_WORDS.has(w) && !HOME_FREE_RE.test(w));
    if (HOME_FREE_RE.test(c) && rest.every((w) => ASK_MORE.test(w))) ask = true;
    if (rest.length) more = true;
  }
  return !ask ? null : more ? 'mixed' : 'pure';
}
/** SPEC-14 (D-184): the answers to the hold offer ("Shall we hold those dates for you?") */
const OFFER_YES_RE = /^\W*(yes|yes please|yes po|sure|of course|ok(ay)?( po)?|sige( po)?|oo( po)?|opo|go|please do|proceed|set (it|them) aside)\b/i;
const OFFER_NO_RE = /^\W*(no|not (yet|now)|hindi( po)?|dili|wala( pa)?|later|maybe later)\b/i;
/** "wala po bang mas malaking discount?" opens on wala and is a question, not a no (Messenger test 2026-12-31: it cancelled the offer). */
const offerNo = (t: string) => OFFER_NO_RE.test(t) && !/^\W*(?:(?:wala|hindi|dili)(?: na| pa)?(?: po)?(?: na| pa)? ba(?:ng)?|(?:no|wala)(?: na| pa| po| pong| kayo| kayong| any| bigger| other| more| mas malaking)* (?:discounts?|promos?|tawad))\b/i.test(t);
const ASK_RE = /\?|\b(magkano|how much|pila|tagpila|hm|pwede|can (i|we)|is (it|there)|are there|meron)\b/i;
export const PRICE_RE = /\b(how much|magkano|tagpila|pila|price|rate|cost|hm)\b/i;
const QUESTION_WORD_RE = /\b(magkano|pila|tagpila|hm|how|what|where|when|which|why|do you|does|can|could|pwede|puwede|is (it|there)|are there|meron|ano|saan|paano|asa|unsa)\b/i;
/** Moved here from voice.ts (which imports this file) so start() can use it without an import cycle. */
export const AMENITY_RE = /\b(amenities|amenity|included|inclusions|photos?|pictures?|pics|wifi|wi-fi|internet|aircon|air-?con|\bac\b|kitchen|tv|netflix|washing|laundry|parking)\b|what'?s (it|the place|the unit|the home) like/i;
/** SPEC-39 (D-300.2 trigger 2): the guest wants to SEE the home - the one amenity-like ask the site answers better than a fact. */
export const SEE_RE = /\b(photos?|pictures?|pics|images?|see (?:the )?(?:home|unit|place|house|room)|what(?:'s| is) (?:it|the place|the unit|the home) like|look like|tingnan|makita|itsura|pakita|tan-?aw|hitsura|virtual tour|video)\b/i;
/** Reviews and trust (SPEC-13; moved here from voice.ts for toneOf). */
export const TRUST_RE = /\b(reviews?|feedback|legit|legitimate|scam|trust|trustworthy|tinuod)\b|\bsafe( po)? ba\b|\bluwas ba\b/i;
/** SPEC-39 3.6b: hesitation, first-timer or price worry anywhere in the thread - the gentle payment nudge. */
const HESITATE_RE = /\b(first time|unang beses|una ko|never (?:booked|tried)|not sure|hindi (?:pa )?(?:ako |kami )?sure|dili (?:pa )?sure|safe (?:po )?ba|legit|scam|think about|pag-?isipan|hunahunaon|medyo mahal|mahal|discount|baka|kaya ba|worried|nervous)\b/i;
/** Lloyd 2026-09-17 14:40: English and Taglish come first; Bislish only once the guest KEEPS replying in Bisaya.
 *  A first Bisaya turn is answered in Taglish; the second consecutive one switches the register to Bislish. */
/** D-311.8 (Lloyd 2026-10-07, golden reg-bot-bis / s63-*-bis): Bisaya and Bislish guests get ENGLISH, never full Bisaya and
 *  no longer Taglish. `prev` and the count stay for the stored flows that carry them. */
export function settleLang(_prev: Lang | undefined, detected: Lang, bisTurns: number): { lang: Lang; bisTurns: number } {
  if (detected !== 'bis') return { lang: detected, bisTurns: 0 };
  return { lang: 'en', bisTurns: bisTurns + 1 };
}
/** The ONE language detector (SPEC-28 section 4). index.ts used its own copy, which disagreed with this file's: "pwede ba"
 *  was Bisaya here and Taglish there. Lloyd 2026-09-13: "how far from SM po" is an English sentence with a courtesy
 *  particle, not Taglish - it gets English back (one "po" welcome). Taglish needs a Tagalog content word. */
export function guestLang(text: string): 'taglish' | 'bisaya' | 'english_po' | 'english' {
  const t = ` ${text.toLowerCase()} `;
  if (/\b(naa|unsa|asa|kanus-a|pila|maayong|salamat kaayo|ba mo|mo ba|nimo|karon|kaayo|kini|namo|nako|unya|gani|diri|didto|wala'y|walay|palihog|tagpila|pila ka|usbon|usba|mi|kabuok|tawo|ug|og|dili|among|ugma|gahapon|muabot|moabot)\b/.test(t)) return 'bisaya';
  if (/\b(ang|ng|mga|kayo|ninyo|magkano|pwede|puwede|salamat|meron|kailan|saan|paano|bukas|ngayon|opo|hindi|kasi|namin|natin|sige|okay lang|ayos|kami|ako|niyo|nyo|gusto|bakante|kaming|muna|lng|pwde|nasa|yung|dito)\b/.test(t)) return 'taglish'; // s78 G10: text-speak Taglish ("2 nights lng po ang pwde", "pag nasa area na")
  if (/\b(?:welcome|thanks?|thank you|ingat)\s+te\b/.test(t)) return 'bisaya'; // "welcome te, ya"; after the Taglish check: "te" is also Tagalog for "ate"
  const particles = (t.match(/\b(po|ba|lang|naman|opo)\b/g) ?? []).length;
  if (particles >= 2 || /\bhm po\b|\bhm\b[^.?!]{0,20}\b(night|gabi|rate)\b/.test(t)) return 'taglish';      // "may parking po ba?"; "hm po per night?" is Filipino text-speak (golden run 2026-09-17: it got plain English)
  if (particles === 1) return 'english_po';  // "how far from SM po"
  return 'english';
}
/** Lloyd 2026-12-16 (sticky register): a message with no language signal - "ok", "yes", "sige", "thanks" alone, contact details, numbers or
 *  dates only, a photo - takes the register of the latest guest message that has one. An English sentence is a signal (English). */
const NOSIGNAL_FILLER = /\b(?:ok|okay|k|yes|yep|yup|sige|thanks?|thank|you|noted|hi|hello|hey|good|morning|afternoon|evening|night|am|pm|to|and|the|a|for|from|st|nd|rd|th|pax|adults?|guests?|kids?|mr|mrs|ms|opo)\b/gi;
export function noLangSignal(text: string): boolean {
  const t = text.trim();
  if (!t) return true;
  if (guestLang(t) !== 'english') return false;
  if (/\?/.test(t) && t.split(/\s+/).length >= 3) return false;
  const words = t.replace(/[\w.+-]+@[\w.-]+/g, ' ').replace(/\+?\d[\d\s().-]*/g, ' ')
    .replace(/\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\b/gi, ' ').replace(NOSIGNAL_FILLER, ' ').match(/[A-Za-z\u00C0-\u024F']{2,}/g) ?? [];
  return words.length <= 3;
}
/** The register of `text`, looking back up to 6 guest turns (newest last in `guestHistory`) when it carries no signal. */
export function stickyGuestLang(text: string, guestHistory: string[]): ReturnType<typeof guestLang> {
  if (!noLangSignal(text)) return guestLang(text);
  for (const h of guestHistory.slice(-6).reverse()) if (!noLangSignal(h)) return guestLang(h);
  return guestLang(text);
}
export const detectLang = (text: string): Lang => ({ taglish: 'en', bisaya: 'bis', english_po: 'en', english: 'en' } as const)[guestLang(text)];
const MONTHS: Record<string, number> = { jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, sept: 9, oct: 10, nov: 11, dec: 12 };
const MON3 = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const FLOW_TTL_MS = 24 * 3_600_000;

const pad = (n: number) => String(n).padStart(2, '0');
const iso = (y: number, m: number, d: number) => `${y}-${pad(m)}-${pad(d)}`;
function valid(y: number, m: number, d: number): boolean {
  const t = new Date(Date.UTC(y, m - 1, d)); return t.getUTCFullYear() === y && t.getUTCMonth() === m - 1 && t.getUTCDate() === d;
}
/** Year for a month/day the guest typed: this year, or next year if that day is already past. */
function yearFor(m: number, d: number, now: Date): number {
  const y = now.getUTCFullYear();
  const today = iso(y, now.getUTCMonth() + 1, now.getUTCDate());
  return iso(y, m, d) < today ? y + 1 : y;
}

/** Parse up to two dates from free text. Handles "Sep 24-26", "Sept 24 to Oct 2", "24-26 Sep", "9/24-9/26", "2026-09-24". */
export function parseDates(text: string, now = new Date()): string[] {
  const out: string[] = [];
  const push = (y: number, m: number, d: number) => { if (valid(y, m, d) && out.length < 2) out.push(iso(y, m, d)); };
  // SPEC-39 4.2 (live 2026-10-04: "end of this month until November 30th" became "the night of Nov 30"): a month's end is
  // its last day, written out as "oct 31" so the ranges below read it like any other date. Manila's month for "this month".
  const ends = (m: number, y = yearFor(m, 28, now)) => `${MON3[m - 1]} ${new Date(Date.UTC(y, m, 0)).getUTCDate()}`;
  const t = text.toLowerCase().replace(/(\d)(st|nd|rd|th)\b/g, '$1')
    .replace(/\b(?:(?:the )?end of (?:this|the) month|month-?end|katapusan (?:ng|sa) (?:buwan|bulan))\b/g, () => { const m = new Date(now.getTime() + 8 * 3_600_000); return ends(m.getUTCMonth() + 1, m.getUTCFullYear()); })
    .replace(/\bend of (jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\b/g, (_m, mo: string) => ends(MONTHS[mo]));
  for (const m of t.matchAll(/\b(20\d\d)-(\d{1,2})-(\d{1,2})\b/g)) push(+m[1], +m[2], +m[3]);
  if (out.length) return out;
  for (const m of t.matchAll(/\b(jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\.?\s*(\d{1,2})(?:,?\s*(20\d\d))?(?:\s*(?:-|–|to|hanggang|until|till)\s*(?:(jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\.?\s*)?(\d{1,2})(?:,?\s*(20\d\d))?)?/g)) {
    const m1 = MONTHS[m[1]], d1 = +m[2], y1 = m[3] ? +m[3] : yearFor(m1, d1, now);
    push(y1, m1, d1);
    if (m[5]) { const m2 = m[4] ? MONTHS[m[4]] : m1; const d2 = +m[5]; const y2 = m[6] ? +m[6] : (m2 < m1 ? y1 + 1 : y1); push(y2, m2, d2); }
  }
  if (out.length) return out;
  for (const m of t.matchAll(/\b(\d{1,2})(?:\s*(?:-|–|to|hanggang)\s*(\d{1,2}))?\s+(?:of\s+)?(jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\b/g)) {
    const mo = MONTHS[m[3]], d1 = +m[1], y = yearFor(mo, d1, now);
    push(y, mo, d1); if (m[2]) push(y, mo, +m[2]);
  }
  if (out.length) return out;
  // "9/24-9/26" (month/day, the booking site's convention)
  for (const m of t.matchAll(/\b(\d{1,2})[\/.](\d{1,2})(?:[\/.](20\d\d))?\b/g)) {
    const mo = +m[1], d = +m[2]; if (mo < 1 || mo > 12) continue; push(m[3] ? +m[3] : yearFor(mo, d, now), mo, d);
  }
  if (out.length) return out;
  // Session 49: "Available today?", "available tonight?", "bukas po?" (live wordings). Manila's date, since the guest
  // means their own today; "tonight then tomorrow" gives a one-night pair.
  const manila = new Date(now.getTime() + 8 * 3_600_000);
  const rel = (n: number) => { const x = new Date(manila.getTime() + n * 86_400_000); push(x.getUTCFullYear(), x.getUTCMonth() + 1, x.getUTCDate()); };
  const rels = [...t.matchAll(/\b(today|tonight|ngayon(?:g gabi)?|karon(?:g gabii)?|tomorrow|tmrw|bukas|ugma)\b/g)]
    .map((m) => (/^(tomorrow|tmrw|bukas|ugma)$/.test(m[1]) ? 1 : 0));
  for (const n of [...new Set(rels)].sort()) rel(n);
  return out;
}

// Live 2026-09-24 14:13-14:15Z (Suzanne): "Can i book Oct. 30" was kept from the flow by the "can i" guard, the bot
// offered to arrange it "right here in the chat", the guest said "Yes please", and nothing started - the model promised
// payment details that no code sends. The bot's own chat-route offer (voice.ts CHAT_ROUTE, decisionInvite, facts.ts).
// A whole-message yes, by words rather than one regex, so "Yes pls", "okay sige", "go na po" and "dito na lang po"
// all count (live wordings in concierge_threads, 2026-09-24). Not OFFER_YES_RE: that is a prefix match for the
// flow's own offer step, and after a chat offer "ok po salamat" or "ok let me think about it" must never start a
// booking. Every word must be a yes-word or filler, and at least one must be a real yes; a bare "ok" or "g" is not.
const YES_STRONG = new Set(['yes', 'yess', 'yup', 'yep', 'yeah', 'sure', 'course', 'sige', 'sge', 'opo', 'oo', 'go', 'proceed', 'book', 'arrange', 'reserve', 'here', 'dito', 'diri', 'chat', 'please']);
const YES_FILLER = new Set(['ok', 'okay', 'okie', 'k', 'na', 'po', 'pls', 'plz', 'pls.', 'of', 'let', 'lets', 's', 'do', 'it', 'ahead', 'lang', 'nalang', 'nlng', 'man', 'sir', 'maam', 'ma', 'am', 'the', 'in', 'sa', 'kay', 'ta', 'mi', 'us', 'that', 'this', 'one', 'now', 'naman', 'nga', 'thank', 'you']);
export function isChatYes(text: string): boolean {
  const words = text.toLowerCase().replace(/[^a-z' ]+/g, ' ').replace(/'/g, '').split(/\s+/).filter(Boolean);
  if (!words.length || words.length > 8) return false;
  if (words.some((w) => /^(no|not|dont|wag|huwag|ayaw|dili|think|isip|later|muna|wait|salamat|thanks|how|magkano|pila|much)$/.test(w))) return false;
  return words.every((w) => YES_STRONG.has(w) || YES_FILLER.has(w)) && words.some((w) => YES_STRONG.has(w) && w !== 'please' && w !== 'chat');
}
const PAY_ASK_RE = /\b(payment (link|details?|options?|methods?|instructions?)|pay(ment)? (via|thru|through|using)|how (do|can|will|should) (i|we) pay|where (do|can|should) (i|we) (pay|send)|gcash (number|no|details?|account|qr)|(send|give)( me| us)?( the)? (qr|account|bank|gcash|payment)|qr ?code|account (details?|number|name)|bank details?|paano (po )?(mag ?bayad|magbayad|mag-bayad)|saan (po )?(mag ?bayad|magbabayad)|asa (mi )?(mo ?bayad|magbayad))\b/i;
// SPEC-39: a first reply with the dates known no longer carries the chat invitation (D-299.10), so the model's own offer to
// hold or book those dates is an offer a "yes please" accepts too.
const CHAT_OFFER_RE = /\b(arrange\b[^.\n]{0,60}\b(in (the|this) chat|here in (the )?chat|sa chat)|(right )?here in (the|this) chat|dito (po )?sa chat|diri sa chat|(hold|reserve|book|set aside) (those|these|that|the|your) (dates|nights?)|i-?hold\b[^.?!\n]{0,20}\b(dates|night))\b/i; // R2-4: holdOffer's one-night form too

/**
 * Should this message start the in-chat booking flow, and from which guest text? Null means no.
 * 1. A booking word or availability question starts it, unless it asks HOW to book; a hedge ("can I", "pwede ba",
 *    "possible") keeps it out only when the message carries no date - "can I book Oct 30" is a request.
 * 2. A plain yes to the bot's own "we can arrange it here in the chat" starts it from the guest's latest dated message.
 */
export function bookingStart(text: string, priorGuestTexts: string[], lastBotText: string, now = new Date()): string | null {
  if (rolledPastStay(text, now)) return null; // s74 G1: a past stay told about (price asked, or "book again") starts no flow for next year's dates
  const how = /\b(how (do|can) (i|we)|paano)\b/i.test(text);
  const hedged = /\b(can i|pwede( po)? ba|possible)\b/i.test(text);
  // The dated-hedge exception needs a booking WORD: "available po ba Oct 5? pwede po ba check in 12 noon?" is two
  // questions for the model, and starting the flow there would drop the second one (golden first-noon-checkin).
  if (BOOK_RE.test(text) && !how && (!hedged || parseDates(text, now).length > 0)) return text;
  if (availStart(text, now) && !how && !hedged) return text;
  const dated = [text, ...[...priorGuestTexts].reverse()].find((t) => parseDates(t, now).length > 0) ?? null;
  if (isChatYes(text) && CHAT_OFFER_RE.test(lastBotText)) return dated ?? text;
  // 3. Asking HOW TO PAY once the guest has given dates, with no flow running (live 14:22Z "Payment link"): the model
  //    invented a total, an account and "we'll send the details in a moment". Payment options and the QR exist only in
  //    the flow, so start it. With no dates yet, "what payment methods?" is a question for the model.
  if (PAY_ASK_RE.test(text) && dated) return dated;
  return null;
}

/** SPEC-14 (D-184): an availability question that carries a future check-in starts the flow, book word or not. */
export function availStart(text: string, now = new Date()): boolean {
  if (!AVAIL_RE.test(text)) return false;
  const d = parseDates(text, now);
  return !!d[0] && d[0] >= now.toISOString().slice(0, 10);
}
const NUM_W: Record<string, number> = { one: 1, a: 1, isa: 1, isang: 1, usa: 1, two: 2, dalawa: 2, dalawang: 2, duha: 2, three: 3, tatlo: 3, tatlong: 3, tulo: 3, four: 4, apat: 4, upat: 4, five: 5, lima: 5, limang: 5 };
/** s74 G1 (live: "5 days from December 25 po" was asked for nights again): "<N> days|nights from|starting <date>" (en), "simula" /
 *  "mula" (tl), "gikan" / "sugod" (bis) is a stay of N nights from that date - stayNights (index.ts) already counts days as nights.
 *  One date only (two dates are the range) and a future one; null otherwise. */
export function stayFromPhrase(text: string, now = new Date()): { checkin: string; checkout: string } | null {
  const m = /\b(\d{1,2}|one|a|isa|isang|usa|two|dalawa|dalawang|duha|three|tatlo|tatlong|tulo|four|apat|upat|five|lima|limang)\s*(?:ka\s*)?(?:po\s*)?(?:days?|nights?|araw|adlaw|gabi|gabii)\s+(?:po\s+)?(?:from|starting|starts?|beginning|simula(?:ng)?|mula|gikan|sugod|magsisimula)\s+(?:on\s+|sa\s+|ng\s+|the\s+)?(.+)$/i.exec(text);
  if (!m || /\bwithin\b/i.test(text)) return null; // "within 5 days from Dec 25 can I cancel?" is a policy question, not a stay
  const n = /^\d+$/.test(m[1]) ? +m[1] : NUM_W[m[1].toLowerCase()], d = parseDates(m[2], now);
  return n >= 1 && n <= 60 && d.length === 1 && d[0] >= dayStrOf(now) ? { checkin: d[0], checkout: addDay(d[0], n) } : null;
}
const dayStrOf = (now: Date) => new Date(now.getTime() + 8 * 3_600_000).toISOString().slice(0, 10); // Manila
/** The dates a message names: a "<N> days from <date>" stay as its check-in and check-out, else parseDates. */
/** 2026-12-15 (live: "available po for 17-18?" named no month, so no dates were read, no hold question followed and the reply ended on
 *  the price): "for 17-18" is the next 17th to 18th. Only after "for|on|sa", and never a party or length ("for 2-3 adults"). */
export function bareDayRange(text: string, now = new Date()): string[] {
  const m = /\b(?:for|on|sa)\s+(\d{1,2})\s*(?:-|to|hanggang|until|til|till)\s*(\d{1,2})\b(?!\s*(?:adults?|pax|guests?|people|persons?|kids?|children|nights?|days?|weeks?|months?|hours?|hrs?|mins?|minutes?|am|pm|tao|katao|araw|gabi|gabii|of\s+us|po\s+(?:adults?|pax|tao|katao)|[:/%\d]))/i.exec(text);
  // Opus audit 2026-12-15: "for 2-3 weeks", "call me on 9-10" are not stays: only read a bare range in an availability or booking ask.
  if (!m || !(AVAIL_WORD_RE.test(text) || /\b(book|reserve|stay|vacant|bakante|open|pwede|puwede|may\s+slot|meron)\b/i.test(text))) return [];
  const a = +m[1], b = +m[2], today = dayStrOf(now);
  if (a < 1 || b <= 4 || b <= a || b > 31 || b - a > 14) return []; // Fable 2026-12-15: "for 2-3 po" is a party size, not Jan 2-3
  let y = +today.slice(0, 4), mo = +today.slice(5, 7);
  if (a < +today.slice(8, 10)) { mo++; if (mo > 12) { mo = 1; y++; } }
  return valid(y, mo, a) && valid(y, mo, b) ? [iso(y, mo, a), iso(y, mo, b)] : [];
}
export const datesOf = (text: string, now = new Date()): string[] => { const s = stayFromPhrase(text, now); if (s) return [s.checkin, s.checkout]; const p = parseDates(text, now); return p.length ? p : bareDayRange(text, now); };
/** s74 G1: a past stay told about ("last time we stayed Sep 5 to 7") whose date parseDates rolled into NEXT year (this year's
 *  Sep 5 is gone). Not rolled = still ahead ("same as last year, Oct 19 to 21" in October) and a typed year is taken as said. */
export function rolledPastStay(text: string, now = new Date()): boolean {
  if (!PAST_REF_RE.test(text) || /\b20\d\d\b|\b(?:this coming|next year|susunod na taon|sunod nga tuig)\b/i.test(text)) return false; // a typed year or "this coming January" is the stay asked for
  // a plain booking or availability ask that merely mentions a past visit ("can I book Jan 2 to 4? we stayed before") is for the dates given; "again" says otherwise
  if ((/\b(book|reserve)\b/i.test(text) || AVAIL_WORD_RE.test(text)) &&!/\b(again|ulit|balik|same dates)\b/i.test(text)) return false;
  const d = parseDates(text, now)[0], today = dayStrOf(now);
  return !!d && d.slice(0, 4) > today.slice(0, 4) && `${today.slice(0, 4)}${d.slice(4)}` < today;
}
const PAST_REF_RE = /\b(last (?:time|year|month)|stayed|nag-?stay|dati|niadtong|kaniadto|previously|previous|(?:booked|been (?:here|there)|came) before)\b/i;
/** "2 nights", "one night", "isang gabi", "duha ka gabii" -> the count; null when the message names no nights. */
export function nightsIn(text: string): number | null {
  const w = NUM_W;
  const m = /\b(\d{1,2}|one|a|isa|isang|usa|two|dalawa|dalawang|duha|three|tatlo|tatlong|tulo|four|apat|upat|five|lima|limang)\s*(?:ka\s*)?(?:po\s*)?(?:nights?|gabi|gabii)\b/i.exec(text);
  if (!m) return null;
  const n = /^\d+$/.test(m[1]) ? +m[1] : w[m[1].toLowerCase()];
  return n >= 1 && n <= 60 ? n : null;
}
const COUNT: Record<string, number> = { one: 1, isa: 1, two: 2, dalawa: 2, duha: 2, three: 3, tatlo: 3, tulo: 3, four: 4, apat: 4, upat: 4 };
const count = (w: string) => (/^\d+$/.test(w) ? +w : COUNT[w.toLowerCase()] ?? 0);
const N = String.raw`(\d{1,2}|one|two|three|four|isa|dalawa|tatlo|apat|duha|tulo|upat)\s*(?:po\s*)?`;
const ADULTS_RE = new RegExp(String.raw`\b${N}(?:adults?|matanda)\b`, 'i');
const KIDS_RE = new RegExp(String.raw`\b${N}(?:kids?|children|child|bata|anak|toddlers?|bab(?:y|ies))\b`, 'i');
/** SPEC-39 4.4 (live 2026-10-04: "2 adults with 1 kid" was booked as 2): the children named beside the adults, else 0. */
export function kidsIn(text: string): number {
  const k = KIDS_RE.exec(text);
  return k && ADULTS_RE.test(text) ? count(k[1]) : 0;
}
/** s73 F4 (golden pay-brisk-en, "Oct 19 to 21 available? 2"): a bare count of 1-6 closing the message after a "?" or after a
 *  date range and a comma ("Oct 19 to 21, 2") is the party. "Oct 5, 6" (two dates) is not. */
const TRAILING_PAX_RE = /(?:\?|(?:-|–|\bto|\buntil|\bhanggang)\s*(?:[a-z]+\.?\s*)?\d{1,2}\s*,)\s*([1-6])\s*[.!]?\s*$/i;
export function parsePax(text: string): number | null {
  // SPEC-39 4.4: adults and children both named - the party is the two together.
  const a = ADULTS_RE.exec(text), kids = kidsIn(text);
  if (a && kids) return count(a[1]) + kids || null;
  const words = COUNT;
  // A count next to a guest word wins over any other number ("Sep 24 to 26 for 2 adults" -> 2).
  // Lloyd 2026-09-18: a courtesy particle may sit between the count and the guest word - "2 po kami" is two guests.
  const m = /\b(\d{1,2}|one|two|three|four|isa|dalawa|tatlo|apat|duha|tulo|upat)\s*(?:po|pa|ba|po\s+ba)?\s*(?:adults?|pax|persons?|people|guests?|tao|tawo|kami|mi|ka|kabuok)\b/i.exec(text)
    ?? /\b(?:for|para sa|kaming)\s+(\d{1,2}|one|two|three|four|isa|dalawa|tatlo|apat|duha|tulo|upat)\b(?!\s*(?:nights?|days?|gabi|araw))/i.exec(text) // "book for 2" (live 2026-09-17 09:53)
    ?? TRAILING_PAX_RE.exec(text)
    ?? /\b(\d{1,2}|one|two|three|four|isa|dalawa|tatlo|apat|duha|tulo|upat)\b/i.exec(text);
  if (!m) return null;
  const n = /^\d+$/.test(m[1]) ? +m[1] : words[m[1].toLowerCase()];
  return n >= 1 ? n : null;
}
/** D-222: the stated capacity (facts, booking site and house rules: up to 3 guests, children included) - more than 3
 *  people, or 4+ adults said outright. One rule for flow start, the guest step and the offer. */
export function overCapacity(text: string, p: number): boolean {
  const a = /\b(\d{1,2}|four|five|six|apat|lima|anim|upat)\s*(?:po\s*)?adults?\b/i.exec(text);
  const words: Record<string, number> = { four: 4, five: 5, six: 6, apat: 4, lima: 5, anim: 6, upat: 4 };
  const adults = a ? (/^\d+$/.test(a[1]) ? +a[1] : words[a[1].toLowerCase()]) : 0;
  return p > 3 || adults >= 4;
}
/** SPEC-14 (D-184): the name for the reservation - the message minus phone and e-mail, title-cased.
 *  Courtesy words and slot answers are not names, so "yes po" and "skip" never become one. */
const NAME_STOP = /^(yes|yeah|yep|sure|ok|okay|sige|oo|opo|po|salamat|thanks?|thank|you|hi|hello|hey|my|name|is|the|for|reservation|and|or|email|e-?mail|mobile|number|contact|address|no|none|skip|na|lang|ako|si|im|this|kay|ang|sa|ni|akong|nako|namo|tawag|jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec|nights?|days?|guests?|adults?|pax|kids?|children)$/i;
export function parseName(text: string): string | null {
  const rest = text
    .replace(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, ' ')
    .replace(/[+\d][\d\s().-]{4,}\d/g, ' ');
  // The name ends at the first courtesy/slot word after it starts: live 2026-10-04 "Ma. Elizabeth Reyes. 0916... You can
  // reach me at x@y.com" became "Ma Elizabeth Reyes Can" when every non-stop word anywhere counted.
  const toks: string[] = [];
  for (const raw of rest.match(/[\p{L}][\p{L}'.-]*/gu) ?? []) {
    const w = raw.replace(/[^\p{L}'-]/gu, '');
    if (NAME_STOP.test(w)) { if (toks.length) break; continue; }
    // SPEC-39 3.7: "Ma." is how Maria is written - the stored name keeps it as typed (the card reads "Ma. Elizabeth Reyes").
    if (w.length >= 2) toks.push(w.length <= 2 && raw.endsWith('.') ? `${w}.` : w);
  }
  if (!toks.length) return null;
  return toks.slice(0, 4).map((w) => w.charAt(0).toUpperCase() + w.slice(1).toLowerCase()).join(' ');
}
export { parseEmail, parsePhone };
/** Words that never count as a part of a person's name: particles, suffixes, titles, placeholders and chat words parseName
 *  lets through ("got it", "send ko mamaya", "wala akong apelyido"). Short real surnames (Go, Uy, Sy, To) stay out of it. */
const NOT_NAME_PART = /^(de|del|dela|delos|la|las|los|da|di|van|von|san|santa|jr|sr|ii|iii|iv|mr|mrs|ms|dr|sir|maam|madam|atty|engr|guest|airbnb|messenger|reserved|blocked|wait|later|mamaya|send|got|it|here|there|same|again|wala|walang|akong|apelyido|surname|just|sorry|please|pls|noted|done|only|lang|po|ko|mo|ako|name|full)$/i;
/** Owner 2026-11-29: a complete name has at least a first and a last name. Initials ("D."), a leading "Ma." (Maria), short
 *  abbreviations and the words above do not count. A two-word first name ("Mary Jane") cannot be told apart and counts. */
export function isCompleteName(name: string | null | undefined): boolean {
  const parts = (name ?? '').trim().split(/[\s,]+/).filter(Boolean);
  return parts.filter((t, i) => {
    const w = t.replace(/[^\p{L}]/gu, '');
    return w.length >= 2 && !/\d/.test(t) && !(t.endsWith('.') && w.length <= 3) && !(i === 0 && /^ma$/i.test(w)) && !NOT_NAME_PART.test(w);
  }).length >= 2;
}
// First capture helpers. parseName reads any chat as a name ("ok thanks so much").
const nameWords = (t: string) => (t.match(/[\p{L}][\p{L}'.-]*/gu) ?? []).map((w) => w.replace(/[^\p{L}'-]/gu, '').toLowerCase()).filter((w) => w.length >= 2);
const noContact = (t: string) => t.replace(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, ' ').replace(/[+\d][\d\s().-]{4,}\d/g, ' ');
const bare = (t: string) => noContact(t).replace(/\b(po ba|po|lang)\b/gi, ' ').replace(/^\W*(full\s+)?name\s*:/i, ' ');
/** The name when the text is nothing but a name: every word left belongs to the parsed name. */
const onlyName = (t: string) => { const n = parseName(bare(t)); return n && nameWords(bare(t)).join(' ') === nameWords(n).join(' ') ? n : null; };
const SELF_RE = /\b(?:my\s+(?:full\s+|complete\s+)?name\s+is|(?:(?:full|complete|buong)\s+)?(?:name|pangalan|ngalan)\s+(?:ko|nako)(?:\s+po)?(?:\s+(?:ay|is|kay|si))?(?:\s+po)?|akong\s+(?:(?:full|complete|tibuok)\s+(?:nga\s+)?)?(?:name|ngalan)(?:\s+(?:kay|is))?|ako(?:\s+po)?\s+si)\b[\s:,-]*/i;
/** The words after a self-statement, up to the end of that clause ("Ma." does not end it). */
const clause = (t: string) => noContact(t).split(/[,;!?\n]|\s(?:and|at|tapos|ug)\s|(?<=\p{L}{3})\.\s/iu)[0];
/** "Ben's wife": the clause is about somebody tied to a name, not the guest's own name. "O'Shea" is not one. */
const POSSESSIVE_RE = /\p{L}['’]s(?!\p{L})/iu;
// The first capture is parseName, except when what it read is the label itself ("full name: Ben Cruz" was read as "Full").
const NEGATED_RE = /\b(not|hindi|dili)\b/i;
const LABEL_WORD_RE = /^(full|complete|buong|tibuok|name|pangalan|ngalan)$/i;
const LABEL_ONLY_RE = /^(full|complete|buong|tibuok|name|pangalan|ngalan|my|akong|ang|ko|nako|nga|po)$/i;
/** A bare label opening a line or a clause: "Full name: ...", "buong pangalan ...". Group 1 is its separator. */
const LABEL_RE = /(?:^|[\n,;])\W*(?:(?:my|ang|akong)\s+)?(?:(?:full|complete|buong|tibuok)\s+(?:name|pangalan|ngalan)|name)(?:\s+po)?(\s*[:=-]|\s+(?:is|ay|kay)\b)?[\s:,-]*/iu;
// "full name ba kailangan", "full name ng asawa ko ...": a full-name label that nothing connects to a name gives no name.
const ANY_FULL_RE = /\b(?:full|complete|buong|tibuok(?:\s+nga)?)\s+(?:name|pangalan|ngalan)\b/i;
const LINKED_FULL_RE = new RegExp(ANY_FULL_RE.source + String.raw`(?:\s+(?:ko|nako|po)\b)*(?:\s*[:：]|\s+(?:is|ay|kay)\b)`, 'i');
function firstName(parsed: string | null, text: string): string | undefined {
  if (ANY_FULL_RE.test(text) && !LINKED_FULL_RE.test(text)) return undefined;
  const words = parsed?.split(' ') ?? [];
  if (!words.some((w) => LABEL_WORD_RE.test(w))) return parsed ?? undefined;
  const t = noContact(text);
  const self = SELF_RE.exec(t), label = self ? null : LABEL_RE.exec(t), m = self ?? label;
  if (!m) return words.every((w) => LABEL_ONLY_RE.test(w)) ? undefined : parsed!;
  const c = bare(clause(t.slice(m.index + m[0].length)));
  const n = NEGATED_RE.test(c) || POSSESSIVE_RE.test(c) ? null : parseName(c);
  if (!n || n.split(' ').every((w) => LABEL_ONLY_RE.test(w))) return undefined;
  // After a marker the words that are nothing but a name count; with no separator ("full name later") only a complete one does.
  if ((self || label![1]) && onlyName(c)) return n;
  return isCompleteName(n) && nameWords(c).join(' ').startsWith(nameWords(n).join(' ')) ? n : undefined;
}
// The ONE way a stored name is ever replaced, at every step (owner re-plan 2026-11-29): the stored name is partial and one
// whole line of the message is "Full name: <stored first name> <one surname>". Free text around a name cannot be told from
// a surname ("Ben Cruz haha"), so nothing else may be on that line. When unsure, nothing is written.
const FULL_LINE_RE = /^(?:(?:my\s+)?full\s+name|tibuok\s+ngalan)(?:\s+(?:ko|nako|po))*\s*[:：]\s*(.+?)(?:\s+(?:po|opo))?\s*\.?$/iu;
const PARTICLE_RE = /^(de|del|dela|delos|la|las|los|da|di|van|von|san|santa)$/i;
const SUFFIX_RE = /^(jr|sr|ii|iii|iv)\.?$/i;
const NAME_TOKEN_RE = /^\p{L}[\p{L}\p{M}'’-]*$/u;
/** Never a surname: the words of the asked format and joining words. */
const NOT_SURNAME_RE = /^(last|lastname|surname|and|at|ug|with|kasama|kauban)$/i;
/** The first name; "Ma." (Maria) is only read together with the word after it. */
function leadName(name: string): string {
  const w = name.toLowerCase().split(/[\s,]+/).map((x) => x.replace(/[^\p{L}'-]/gu, ''));
  return w.slice(0, w[0] === 'ma' ? 2 : 1).join(' ');
}
const titled = (raw: string) => {
  const w = raw.replace(/\./g, ''), t = w.charAt(0).toUpperCase() + w.slice(1).toLowerCase();
  return w.length <= 2 && raw.endsWith('.') ? `${t}.` : t;
};
/** The labelled full name that replaces the partial `had`, or null. */
function fullNameFor(had: string | undefined, text: string): string | null {
  if (!had || isCompleteName(had)) return null;
  const line = text.split(/\r?\n/).map((l) => FULL_LINE_RE.exec(l.trim())).find((m) => m);
  if (!line) return null;
  // the one comma allowed is the one before a suffix
  const words = line[1].replace(/\s*,\s*(?=(?:jr|sr|ii|iii|iv)\.?$)/i, ' ').split(/\s+/);
  const first = words.splice(0, /^ma\.?$/i.test(words[0]) ? 2 : 1);
  const suffix = SUFFIX_RE.test(words.at(-1) ?? '') ? words.pop()! : '';
  const surname = words.pop() ?? '';
  if (![...first, surname].every((w) => NAME_TOKEN_RE.test(w) || /^ma\.$/i.test(w)) || !words.every((w) => PARTICLE_RE.test(w))) return null;
  if ([PARTICLE_RE, SUFFIX_RE, NOT_SURNAME_RE, POSSESSIVE_RE, NAME_STOP, NOT_NAME_PART].some((re) => re.test(surname))) return null;
  const full = [...[...first, ...words, surname].map(titled), ...(suffix ? [/^[iv]+\.?$/i.test(suffix) ? suffix : titled(suffix)] : [])].join(' ');
  return isCompleteName(full) && leadName(full) === leadName(had) ? full : null;
}

const dm = (d: string) => { const x = new Date(d + 'T00:00:00Z'); return `${['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][x.getUTCMonth()]} ${x.getUTCDate()}`; };
/** SPEC-14 (D-184): "Nov 17 to 19" inside one month, "Nov 30 to Dec 2" across two. */
export const dmRange = (a: string, b: string) => { const A = dm(a), B = dm(b); return A.slice(0, 3) === B.slice(0, 3) ? `${A} to ${B.slice(4)}` : `${A} to ${B}`; };
/** SPEC-28 section 4: the example stay in the dates ask was a hard-coded "Sep 24 to 26", in the past by session 50.
 *  Now 7 to 9 days from today, formatted like every other range. */
export const exampleDates = (now = new Date()) => dmRange(new Date(now.getTime() + 7 * 86_400_000).toISOString().slice(0, 10), new Date(now.getTime() + 9 * 86_400_000).toISOString().slice(0, 10));
export type Window = { start: string; end: string; nights: number; open_ended?: boolean };
export const windowText = (w: Window) => w.open_ended ? `${dm(w.start)} onwards` : dmRange(w.start, w.end);
/** Lloyd 2026-09-18: a window that runs to the next booking oversells - a guest asking for 2 nights was offered
 *  "Oct 9 to 28". The offer is trimmed to the stay they asked for; a shorter window is left as it is. */
export function trimWindow(w: Window, nights: number): Window {
  if (nights < 1 || w.nights <= nights) return w;
  const end = new Date(Date.parse(w.start + 'T00:00:00Z') + nights * 86_400_000).toISOString().slice(0, 10);
  return { start: w.start, end, nights };
}
/** Runs of open nights across a horizon, as check-in -> check-out windows (pure: the caller fetches the calendar). */
export function openWindows(bookedNights: Set<string>, today: string, horizonEnd: string): Window[] {
  const out: Window[] = [];
  const next = (d: string) => new Date(Date.parse(d + 'T00:00:00Z') + 86_400_000).toISOString().slice(0, 10);
  const span = (a: string, b: string) => Math.round((Date.parse(b + 'T00:00:00Z') - Date.parse(a + 'T00:00:00Z')) / 86_400_000);
  let runStart: string | null = null;
  for (let d = today; d < horizonEnd; d = next(d)) {
    if (bookedNights.has(d)) { if (runStart) { out.push({ start: runStart, end: d, nights: span(runStart, d) }); runStart = null; } }
    else if (!runStart) runStart = d;
  }
  if (runStart) out.push({ start: runStart, end: horizonEnd, nights: span(runStart, horizonEnd), open_ended: true });
  return out;
}
const nights = (a: string, b: string) => Math.round((Date.parse(b + 'T00:00:00Z') - Date.parse(a + 'T00:00:00Z')) / 86_400_000);
const peso = (v: number) => `₱${v.toLocaleString('en-PH')}`;
/** SPEC-34: the stored rate card's quote (pricing.ts) - the same one submit-booking stores and the site shows.
 *  `card` defaults to the card index.ts loaded for this turn; tests get the seed card. */
export function quoteTotal(checkin: string, checkout: string, card: RateCard = currentCard()): { nights: number; rate: number; total: number; deposit: number; q: Quote } {
  const q = quote(card, checkin, checkout);
  return { nights: q.n, rate: q.tier_rate, total: q.total, deposit: q.deposit, q };
}
const php = (v: number) => `PHP ${v.toLocaleString('en-PH')}`;
/** D-262: promo nights anchored on the standard rate (never a "was" price); a mixed stay names both parts. */
function promoRateLine(lang: Lang | undefined, x: ReturnType<typeof quoteTotal>, std: number): string {
  const { q } = x, pn = q.nights.filter((n) => n.source === 'promo'), name = q.promo_name!, pr = php(q.promo_rate!);
  // Only one promotion below the standard, on nights in a row, is told as a promotion. A raised night, or several prices in one stay, is its total.
  const one = pn.every((n) => n.rate === pn[0].rate && n.promo === pn[0].promo) && q.nights.indexOf(pn[pn.length - 1]) - q.nights.indexOf(pn[0]) === pn.length - 1;
  if (!one || q.promo_rate! >= std) return q.n === 1 ? P.oneNight(php(q.total), lang) : P.staySum(q.n, php(q.total), lang);
  const when = pn.length === 1 ? dm(pn[0].date) : dmRange(pn[0].date, pn[pn.length - 1].date);
  if (q.promo_nights === q.n) return q.n === 1
    ? P.promoOneNight(pr, name, php(std), lang)
    : P.promoAllNights(q.n, name, pr, php(std), php(q.total), lang);
  return P.promoMixed({ n: q.n, total: php(q.total), promoNights: q.promo_nights, when, name, promoRate: pr, rest: q.n - q.promo_nights, restRate: php(q.tier_rate), std: php(std) }, lang);
}
/** SPEC-14 (D-184): the direct-booking rate, said before the offer. Every figure comes from quoteTotal (the rate card). */
export function rateLine(flow: Flow, _now = new Date(), card: RateCard = currentCard()): string {
  if (isLongFlow(flow)) return P.longStayLine(flow.lang); // s138: never a quote for 28+ nights
  const q = quoteTotal(flow.checkin!, flow.checkout!, card), STD_RATE = cardOn(card, flow.checkin!).base; // the standard on the check-in date
  const body = q.q.promo_nights > 0 ? promoRateLine(flow.lang, q, STD_RATE) : q.q.auto_nights > 0 ? (q.nights === 1 ? P.oneNight(php(q.total), flow.lang) : P.staySum(q.nights, php(q.total), flow.lang)) : q.nights >= 2
    ? P.nightsPrice(q.nights, php(q.rate), php(STD_RATE), php(q.total), flow.lang)
    : P.oneNight(php(q.rate), flow.lang);
  return body;
}
/** s138 (D-429): 28 nights or more is arranged by the host (first month to confirm, then monthly). Never quoted, never held,
 *  never submitted: the flow ends with one line and the host card (index.ts raises it from action 'long_stay'). */
export const isLongFlow = (f: Flow): boolean => !!f.checkin && !!f.checkout && isLongStay(nights(f.checkin, f.checkout));
export function longStay(f: Flow): Step | null {
  return isLongFlow(f) ? { flow: { ...f, step: 'cancelled' }, reply: P.longStayLine(f.lang), action: 'long_stay' } : null;
}
/** A long-stay reply that opens the conversation (greetNow) carries the greeting and the signature like any first reply: the host card
 *  turns `handoff` on, which skips the signing in index.ts. */
export const longStayFirst = (reply: string, f: Flow, name: string | null, greetNow: boolean, seed = ''): string =>
  P.signFirst(greetNow ? P.greeting(name, f.lang, false, seed).trimEnd() + '\n\n' + reply : reply, greetNow);
const manilaToday = (now: Date) => new Date(now.getTime() + 8 * 3_600_000).toISOString().slice(0, 10);
export const addDay = (d: string, n = 1) => new Date(Date.parse(d + 'T00:00:00Z') + n * 86_400_000).toISOString().slice(0, 10);
/** Live 2026-09-26 (Suzanne, "Available today?" was answered "Sep 26 to 27 is already reserved"): one night is named the way
 *  a host says it - "tonight (Sep 26)", "the night of Oct 5" - in English; Taglish and Bislish keep the range. */
function stayLabel(checkin: string, checkout: string, lang: Lang | undefined, now: Date): string {
  if ((lang && lang !== 'en') || nights(checkin, checkout) !== 1) return dmRange(checkin, checkout); // "Oct 3 to 4" is how Filipino guests write one night
  return checkin === manilaToday(now) ? `tonight (${dm(checkin)})` : `the night of ${dm(checkin)}`;
}
/** A code answer to "is it available?" from the calendar rows that overlap the stay (pure: index.ts fetches).
 *  `offer` (flow paths only, where index.ts keeps the window as flow.alt): the nearest window is offered as a yes/no
 *  question, so a guest whose night is taken is one "yes" from the next step (Lloyd 2026-09-26: conversion, same warmth). */
export function availabilityLine(flow: Flow, bookedNights: Set<string> | null, nearest?: Window | null, now = new Date(), offer = false): string {
  if (!flow.checkin || !flow.checkout) return '';
  const dates = stayLabel(flow.checkin, flow.checkout, flow.lang, now);
  // null = the calendar could not be read: never claim the dates are open (session 30).
  if (!bookedNights) return P.datesChecking(dates, flow.lang);
  for (let d = flow.checkin; d < flow.checkout; d = new Date(Date.parse(d + 'T00:00:00Z') + 86_400_000).toISOString().slice(0, 10)) {
    if (bookedNights.has(d)) {
      if (!nearest) return P.datesReserved(dates, flow.lang);
      const one = nearest.nights === 1 && !nearest.open_ended;
      return P.datesReservedNearest(dates, one ? dm(nearest.start) : windowText(nearest), one, offer && !nearest.open_ended, flow.lang);
    }
  }
  return P.datesOpen(dates, flow.lang);
}

export function isActive(flow: Flow | null | undefined, now = new Date()): flow is Flow {
  return !!flow && !['confirmed', 'cancelled', 'cancel_requested', 'receipt_declined'].includes(flow.step) && now.getTime() - Date.parse(flow.updated_at) < FLOW_TTL_MS;
}
/** SPEC-31 s3: the booking this thread made, whatever its step, while it is under 8 days old - isActive drops it after
 *  24 h, and a receipt photo or a "paid na" after the hold lapsed still belongs to it. A new flow overwrites it. */
export function lastRef(flow: Flow | null | undefined, now = new Date()): Flow | null {
  return flow?.ref && now.getTime() - Date.parse(flow.updated_at) < 8 * 86_400_000 ? flow : null;
}
/** SPEC-31: the register of a code line after the QR - the guest's own words when they carry a language, else the flow's.
 *  Bislish only when the flow already settled on it (D-172). */
export function replyLang(text: string, fallback: Lang | undefined): Lang {
  const d = detectLang(text);
  if (d === 'bis') return 'en'; // D-311.8
  if (d === 'tl') return 'tl';
  return (text.match(/[a-z]{3,}/gi) ?? []).length >= 3 ? 'en' : fallback ?? 'en';
}
const manilaAt = (iso: string) => new Date(iso).toLocaleString('en-PH', { timeZone: 'Asia/Manila', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', hour12: true });
/** SPEC-31: the host card's note - which booking, and whether its hold still stands. */
export function holdNote(flow: Flow, now = new Date(), extra = ''): string {
  const hold = !flow.hold_expires_at ? 'no hold (full payment)'
    : Date.parse(flow.hold_expires_at) < now.getTime() ? `hold lapsed ${manilaAt(flow.hold_expires_at)}` : `hold until ${manilaAt(flow.hold_expires_at)}`;
  return [`Ref ${flow.ref}`, extra, hold].filter(Boolean).join(' · ');
}
// D-258 (Lloyd 2026-09-26, "more english than this awkward tagalog"): the SPEC-31/33 payment-path lines are English in every
// register; Taglish keeps one courtesy "po". Their words are persona.ts's (APPROVED, unchanged).
/** SPEC-31 s1 (REVIEW F1): "cancel po" while the hold is open. Code says it and a host card does it - nothing is
 *  released from the chat. A date in the same message is a change, not a cancel. */
export function holdCancelReply(flow: Flow, name: string | null, lang: Lang, change: boolean): string {
  // After a receipt, "nothing is charged" would be false: the 5-day rule decides, and the host says so.
  const kind = change ? 'change' : flow.step === 'receipt_sent' ? 'receipt' : 'cancel';
  return P.holdCancelLine(kind, name, dmRange(flow.checkin!, flow.checkout!), lang);
}
/** Rule 8 (R2-1): the formatted balance of a flow whose booking was made under the old rule (stored amount due below the stay total), else undefined. */
export function flowBalance(flow: Flow): string | undefined {
  const q = quoteTotal(flow.checkin!, flow.checkout!);
  const bal = legacyBalance({ total: flow.total ?? q.total, deposit: flow.deposit, nights: q.nights });
  return bal === null ? undefined : peso(bal);
}
/** s78: the stay card's own payment terms for a booked guest who names another timing (payTiming). Facts from the flow.
 *  s138: always the same terms (full stay amount, then the security deposit a day before check-in); nothing is agreed on arrival. */
export function payTermsReply(flow: Flow, name: string | null, lang: Lang): string {
  const total = flow.deposit ?? flow.total ?? quoteTotal(flow.checkin!, flow.checkout!).total; // the amount the QR carries
  return P.payTermsLine(P.first(flow.name ?? name) || null, lang, { total: peso(total), paid: flow.step === 'receipt_sent' || flow.step === 'confirmed' || !!flow.photo_at, balance: flowBalance(flow) });
}
/** SPEC-31 s2 (REVIEW F2): "paid na po?" once a booking exists. No timing promise: nothing measures the host. */
export function paidClaimReply(flow: Flow, name: string | null, lang: Lang): string {
  // SPEC-33 s2: after a decline the receipt is no longer "with us" - the await_receipt line asks for the screenshot again.
  return P.paidClaimLine(flow.step !== 'receipt_declined' && (flow.step === 'receipt_sent' || !!flow.photo_at), name, flow.ref, lang);
}
/** D-258 (Lloyd 2026-09-26: "when they ask to pay, give them gcash qr"; live 00:56Z "How do I pay?" got a promise of a QR
 *  and the dates ask, the name twice). Code answers before the model: the QR goes with this line, the name once. With no
 *  amount yet it is the site's static QR; the flow sends the amount-set one after submit. */
export const PAY_HOW_RE = /\b(how (?:do|can|should|would) (?:i|we) pay|how to pay|paano (?:po )?(?:mag-?bayad|magbabayad|ang bayad)|pa-?unsa(?:on)? (?:pag-?)?bayad|(?:payment|pay) (?:method|options?)|mode of payment|where (?:do|can) (?:i|we) (?:pay|send (?:the )?payment)|can (?:i|we) pay (?:by|via|with|through|using)|(?:send|give)(?: me| us)? (?:the |your )?(?:gcash|qr))\b/i;
export function payHowReply(flow: Flow | null, name: string | null, lang: Lang, now = new Date()): string {
  if (!flow?.checkin || !flow?.checkout) return P.payHow(name, lang, false);
  const next = prompt(flow, null, false, now).split('\n\n').pop() ?? '';
  return `${P.payHow(name, lang, true)}${next ? `\n\n${next}` : ''}`;
}
/** SPEC-31 s3 (REVIEW F3): a photo with no live upload - never promises the dates are still free. */
export const strayReceiptReply = (name: string | null, lang: Lang) => P.strayReceiptLine(name, lang);

/** Mid-flow: new dates were just given and are open - acknowledge before the next ask (protocol rule 1, live 2026-09-17 10:57). */
export function availabilityAck(flow: Flow, openLine: string): string {
  // D-268: the guest chose these dates from our offer - acknowledge the choice, not announce it as news.
  if (flow.agreed && flow.checkin && flow.checkout) return P.choiceAck(nights(flow.checkin, flow.checkout) === 1 ? dm(flow.checkin) : dmRange(flow.checkin, flow.checkout), flow.lang);
  return P.openAck(openLine, flow.pax, flow.lang);
}
/** The first reply of a flow: a host's welcome that acknowledges what the guest already told us.
 *  `greet` false: the model's own reply already carries the greeting, and the flow's part follows it (SPEC-28 section 2:
 *  "Hi Ben, thank you for reaching out" came twice in one message when a first message asked a question too).
 *  A check-in alone is acknowledged by the checkout ask that always follows (prompt 'checkout'); saying it here too
 *  printed it twice in one message (live 2026-09-23, all three registers). */
export function opener(flow: Flow, name: string | null, answer = '', intro = false, greet = true, seed = ''): string {
  const g = !greet ? '' : answer ? P.greetBlock(name, flow.lang, intro, seed) : P.greeting(name, flow.lang, intro, seed);
  const dates: [string, string] | null = !answer && flow.checkin && flow.checkout ? [dm(flow.checkin), dm(flow.checkout)] : null;
  return P.openerText(g, answer, dates, flow.pax, flow.lang);
}

/** The flow's part under the model's answer (no greeting: the answer carries it). D-311.5 (golden first-two-months-tl, five
 *  paragraphs): with no calendar line the welcome is one short sentence, so it opens the ask's paragraph instead of
 *  standing alone ("We'd be delighted to have you. Kailan po..."). */
export function flowLead(flow: Flow, name: string | null, line: string, now = new Date()): string {
  return `${opener(flow, name, line, false, false).trim()}${line ? '\n\n' : ' '}${prompt(flow, name, false, now)}`;
}

/** SPEC-14 (D-184): the details are taken progressively - only the first missing item is ever asked for. */
export function nextAsk(flow: Flow): string {
  const missing = !flow.name ? 'name' : !flow.phone ? 'phone' : !flow.email ? 'email' : null;
  return missing ? P.nextDetail(missing, flow.name ?? '', flow.lang, owesFullName(flow)) : '';
}
/** A stored partial name, with another detail still to ask for, owes one full-name request beside that ask. */
const owesFullName = (f: Flow) => !!f.name && !f.full_name_asked && !isCompleteName(f.name) && (!f.phone || !f.email);
/** The question for the current slot, in the Cassy voice: calm, gracious, precise; guide rather than command. */
export function prompt(flow: Flow, name: string | null, resume = false, now = new Date()): string {
  const first = P.first(name);
  const L = flow.lang;
  switch (flow.step) {
    case 'dates': return flow.checkout && !flow.checkin ? P.checkinAsk(dm(flow.checkout), L) : P.datesAsk(first, exampleDates(now), L);
    case 'checkout': return P.nightsAsk(dm(flow.checkin!), flow.checkin === manilaToday(now), L);
    case 'pax': return P.partyAsk(L);
    // The same one-yes question as the price path and the reserved line; the welcome sits above it in the first reply.
    case 'offer': return isLongFlow(flow) ? rateLine(flow, now) : `${rateLine(flow, now)}\n\n${P.holdOffer(nights(flow.checkin!, flow.checkout!) === 1, L, false)}`;
    case 'contact': {
      if (flow.name || flow.phone || flow.email) return nextAsk(flow);
      return P.detailsAsk(first, L);
    }
    // SPEC-39 3.6b: the card is shown once the hold exists, with the payment (stayPayMessage). Before it - only after a submit
    // that failed - the card alone, and the guest's next reply sends the request again.
    case 'confirm': return flow.ref ? stayPayMessage(flow, name, now, resume) : P.stayCard(cardFacts(flow, name, resume, now), L);
    case 'await_receipt': return stayPayMessage(flow, name, now, resume);
    default: return '';
  }
}
const holdUntil = (iso: string | null | undefined) => iso ? new Date(iso).toLocaleString('en-PH', { timeZone: 'Asia/Manila', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', hour12: true }).replace(', ', ' at ') : null;
function cardFacts(flow: Flow, name: string | null, resume: boolean, now: Date): P.CardFacts {
  const q = quoteTotal(flow.checkin!, flow.checkout!);
  return {
    resume, who: flow.name ?? name ?? null, range: dmRange(flow.checkin!, flow.checkout!), nights: q.nights, pax: flow.pax, children: flow.children,
    phone: flow.phone, email: flow.email, total: peso(flow.total ?? q.total),
    promos: ownPrices(q.q).map((p) => ({ ...p, rate: peso(p.rate) })), ...(flow.off ? { off: { label: flow.off.label, amount: peso(flow.off.amount) } } : {}),
    ref: flow.ref, hold: !!flow.hold, until: holdUntil(flow.hold_expires_at), rel: flow.hold_expires_at ? relDay(flow.hold_expires_at, now, flow.lang) : '',
  };
}
/** SPEC-39 3.6b (D-300.3): the stay card with the hold and the reference, then the payment paragraph and the receipt line in
 *  the guest's tone - ONE message; the amount-set QR is the image of the same turn. Facts sealed here, words persona.ts's. */
export function stayPayMessage(flow: Flow, name: string | null, now = new Date(), resume = false): string {
  const q = quoteTotal(flow.checkin!, flow.checkout!), total = flow.total ?? q.total;
  const nudge = P.payNudge({
    total: peso(flow.deposit ?? total), dates: dmRange(flow.checkin!, flow.checkout!), balance: flowBalance(flow),
    name: P.first(flow.name ?? name), party: P.partyName(flow.pax, flow.lang, flow.children ?? 0),
  }, flow.tone ?? 'warm', flow.lang);
  return thinPo(`${P.stayCard(cardFacts(flow, name, resume, now), flow.lang)}\n\n${nudge}`, flow.lang === 'bis' ? 0 : 2);
}
/** The card a correction after the hold shows again. */
export const correctionCard = (flow: Flow, name: string | null, now = new Date(), lang = flow.lang): string => P.stayCard(cardFacts(flow, name, true, now), lang);
/** After the receipt only the full name is still read from a message: the labelled rule, no question. The card drops the
 *  hold line, which would still speak of a payment to come. */
export function nameAfterReceipt(flow: Flow, text: string, now = new Date(), name: string | null = null): Step {
  const full = text.includes('?') ? null : fullNameFor(flow.name, text);
  if (!full) return { flow, reply: null, action: 'passthrough' };
  const f: Flow = { ...flow, name: full, updated_at: now.toISOString() };
  return { flow: f, reply: correctionCard(f, name, now).replace(/\n\u23f3[^\n]*/u, ''), action: 'correct' };
}
/** The reply to the turn that sends the request: the payment message, and under a partial name one line asking for the full
 *  one (owner 2026-11-29). A labelled full name is saved on the pending request (nameAfterReceipt, await_receipt);
 *  any other is not, so the line promises no update. */
export function submitMessage(flow: Flow, name: string | null, now = new Date()): string {
  const m = stayPayMessage(flow, name, now);
  if (isCompleteName(flow.name)) return m;
  const tail = / 🌿$/u.test(m) ? ' 🌿' : ''; // the one leaf stays at the close (D-269)
  // a line of the closing paragraph, so the message keeps its four paragraphs
  return `${m.slice(0, m.length - tail.length)}\n${P.fullNameAfter(flow.lang)}${tail}`;
}
/** SPEC-39 3.6b: the guest's tone, no model call. Gentle when anything in the thread hesitates (a first-timer, trust, the
 *  price) or Jev read trust or negotiation; brisk when the booking turns are short and plain (median four words or fewer, no
 *  greeting, "po" or emoji); else warm - always warm for Taglish unless gentle. `intents`: Jev's sure intents this thread. */
export function toneOf(threadTexts: string[], flowTexts: string[], intents: string[], lang: Lang | undefined): P.Tone {
  if (threadTexts.some((t) => HESITATE_RE.test(t) || TRUST_RE.test(t)) || intents.some((i) => i === 'trust' || i === 'negotiation')) return 'gentle';
  if (lang === 'tl' || !flowTexts.length) return 'warm';
  const words = flowTexts.map((t) => t.split(/\s+/).filter(Boolean).length).sort((a, b) => a - b);
  const median = words[Math.floor((words.length - 1) / 2)];
  const plain = flowTexts.every((t) => !/\b(hi|hello|good (?:morning|afternoon|evening)|kumusta|maayong|po|opo)\b/i.test(t) && !/\p{Extended_Pictographic}/u.test(t));
  return median <= 4 && plain ? 'brisk' : 'warm';
}

export type Step = { flow: Flow; reply: string | null; action: 'ask' | 'submit' | 'cancelled' | 'passthrough' | 'correct' | 'change' | 'long_stay' };

/** D-222: a new flow reads the calendar when the guest asked about availability OR gave both dates. Before, "book Oct
 *  10 to 12 for 2" was quoted, took name, phone and e-mail, and failed only at submit ("reserved just moments ago"). */
export function needsCalendarCheck(flow: Flow): boolean {
  return flow.asked === 'availability' || Boolean(flow.checkin && flow.checkout);
}

/** Start a flow from the first message; prefills dates and guests when they are in the text. */
/** SPEC-28 section 2: the sentences of a first message that ask something other than availability ("is there wifi?"),
 *  joined; '' when there are none. A bare "?" does not count ("Oct 26 open? Oct 27?"). index.ts hands only these to
 *  the model, because the calendar has already answered the dates (golden 2026-09-25: told not to, the model still
 *  said "yes, those dates are open" above the calendar's own line). */
export function otherQuestions(text: string): string {
  return (text.match(/[^?.!\n]+[?.!]?/g) ?? []).filter((s) => !AVAIL_RE.test(s) && (QUESTION_WORD_RE.test(s) || AMENITY_RE.test(s))).map((s) => s.trim()).join(' ');
}
/** "until / till / up to / hanggang / through" directly before the message's date. */
const untilOnly = (text: string) => /\b(?:until|till|up ?to|hanggang|through)\s+(?:the\s+)?(?:\d|(?:jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\.?\s*\d)/i.test(text);
export function start(text: string, now = new Date()): Flow {
  const at = now.toISOString();
  const first = settleLang(undefined, detectLang(text), 0);
  const flow: Flow = { step: 'dates', started_at: at, updated_at: at, lang: first.lang, bis_turns: first.bisTurns };
  const d = datesOf(text, now); // s74 G1: "5 days from Dec 25" is Dec 25 to 30
  const today = at.slice(0, 10);
  // SPEC-39 4.2 (live 2026-10-04): "until Nov 30" with no earlier date names the CHECK-OUT; the check-in is asked next.
  const until = d.length === 1 && d[0] >= today && untilOnly(text);
  if (until) flow.checkout = d[0];
  else if (d[0] && d[0] >= today) { flow.checkin = d[0]; flow.step = 'checkout'; }
  if (flow.checkin && d[1] && d[1] > flow.checkin) { flow.checkout = d[1]; flow.step = 'pax'; }
  const p = /\b(\d|one|two|three|four|isa|dalawa|tatlo|apat|duha|tulo|upat)\s*(?:po|pa|ba|po\s+ba)?\s*(adults?|pax|persons?|people|guests?|tao|tawo|kami|mi|ka|kabuok)\b/i.test(text) || /\b(?:for|para sa|kaming)\s+(\d|one|two|three|four|isa|dalawa|tatlo|apat)\b(?!\s*(?:nights?|days?|gabi|araw))/i.test(text) || TRAILING_PAX_RE.test(text) ? parsePax(text) : null;
  if (p && flow.step === 'pax' && !overCapacity(text, p)) { flow.pax = p; flow.children = kidsIn(text) || undefined; flow.step = 'offer'; } // D-222: over capacity stays at the guest ask, which states the limit
  // What did the guest actually ask? index.ts answers availability from the calendar (code) or hands
  // any other question to the model before the flow's own ask (protocol rule 1). A check-out alone makes no calendar
  // claim: the greeting and the check-in ask answer it (SPEC-39 risk 5).
  flow.asked = until ? null : AVAIL_RE.test(text) && flow.checkin ? 'availability' : ASK_RE.test(text) && !/\b(can|could|pwede|possible)\b[^?]*\b(book|reserve)\b/i.test(text) ? 'question' : null;
  // SPEC-28 section 2: a sentence other than the availability one that asks something ("is Oct 26 to 28 open? is there
  // wifi?"). Judged per sentence, because the availability question's own "?" would otherwise count.
  if (flow.asked === 'availability') flow.question = otherQuestions(text) !== '';
  return flow;
}

/** Apply the guest's answer to the current slot. A question ("?") passes through to the model. */
/** `name`: the thread's name, for the details ask and the lines after the QR (SPEC-39 3.6, 3.6b). */
export function answer(flow: Flow, text: string, now = new Date(), name: string | null = null): Step {
  const s = answerStep(flow, text, now, name);
  // s138 (D-429): a stay of 28+ nights never reaches the offer, the details or the hold: the host arranges it.
  return s.action === 'ask' && ['offer', 'contact', 'confirm'].includes(s.flow.step) ? longStay(s.flow) ?? s : s;
}
function answerStep(flow: Flow, text: string, now = new Date(), name: string | null = null): Step {
  const f: Flow = { ...flow, updated_at: now.toISOString() };
  // Mirror the guest: a Tagalog/Bisaya turn switches the register to Taglish; a plain-English turn switches it back
  // (numbers, dates, "skip", "deposit" and the like carry no language and keep the current one).
  { const words = text.replace(/\S+@\S+|https?:\/\/\S+|\+?\d[\d\s-]{5,}\d/g, ' ').replace(/\b(skip|deposit|full|yes|ok|okay|cancel|stop|sige|opo|oo|po)\b/gi, ' ').match(/[a-z]{3,}/gi) ?? [];
    const d = detectLang(text);
    // SPEC-14 (live read 2026-09-18): at the details step a name is data, not language. "ben munez" read as two
    // English words and flipped a Taglish chat to English for the rest of the booking, card included.
    const nm = f.step === 'contact' ? parseName(text) : null;
    const nameOnly = !!nm && words.length <= nm.split(' ').length;
    if (d !== 'en') { const s = settleLang(f.lang, d, f.bis_turns ?? 0); f.lang = s.lang; f.bis_turns = s.bisTurns; }
    else if (words.length >= 2 && !nameOnly) { f.lang = 'en'; f.bis_turns = 0; } }
  const L = f.lang;
  const today = f.updated_at.slice(0, 10);
  if (CANCEL_RE.test(text) && f.step !== 'await_receipt') return { flow: { ...f, step: 'cancelled' }, reply: P.cancelReply(L), action: 'cancelled' };
  const ask = (reply?: string): Step => ({ flow: f, reply: reply ?? null, action: 'ask' });
  const worded = (r: string) => { if (f.step === 'contact' && owesFullName(f)) f.full_name_asked = true; return r; }; // the ask just built carried it
  const askNext = (): Step => ask(worded(nextAsk(f)));
  const retry = (what: P.RetryWhat): Step => text.includes('?') ? { flow: f, reply: null, action: 'passthrough' } : ask(worded(P.retryLine(what, prompt(f, null), L)));
  switch (f.step) {
    case 'dates': {
      const d = datesOf(text, now);
      // The nearest window was offered as a question: a whole-message yes takes it, a no closes gently (isChatYes, not
      // OFFER_YES_RE - "ok let me think" must not book). index.ts re-reads the calendar because the dates changed.
      if (!d[0] && f.alt && isChatYes(text)) { f.checkin = f.alt.start; f.checkout = f.alt.end; f.alt = undefined; f.agreed = true; f.step = f.pax ? 'offer' : 'pax'; return ask(); }
      // Live 2026-09-28 (Suzanne, "How much?" after the Oct 2 offer got the model quoting Oct 30 from a two-day-old
      // message): a price question about the offered window is answered by code, then the offer is made again.
      if (!d[0] && f.alt && PRICE_RE.test(text)) {
        const one = f.alt.nights === 1 && !f.alt.open_ended;
        f.quoted = true;
        return ask(`${rateLine({ ...f, checkin: f.alt.start, checkout: f.alt.end }, now)}\n\n${P.holdOffer(one, L)}`);
      }
      if (!d[0] && f.alt && offerNo(text)) return { flow: { ...f, step: 'cancelled', alt: undefined }, reply: P.cancelReply(L), action: 'cancelled' };
      f.alt = undefined;
      if (!d[0]) return retry('dates');
      if (d[0] < today) return ask(P.pastDate(L));
      f.checkin = d[0];
      if (d[1] && d[1] > d[0]) { f.checkout = d[1]; f.step = f.pax ? 'offer' : 'pax'; }
      else if (f.checkout && f.checkout > d[0]) f.step = f.pax ? 'offer' : 'pax'; // SPEC-39 4.2: the check-out came first ("until Nov 30")
      else { f.checkout = undefined; f.step = 'checkout'; }
      return ask();
    }
    case 'checkout': {
      const sp = stayFromPhrase(text, now); // s74 G1: "5 days from Dec 25" answers the nights ask
      if (sp) { f.checkin = sp.checkin; f.checkout = sp.checkout; f.step = f.pax ? 'offer' : 'pax'; return ask(); }
      const d = parseDates(text, now);
      const n = d[0] ? null : nightsIn(text);
      if (n) { f.checkout = addDay(f.checkin!, n); f.step = f.pax ? 'offer' : 'pax'; return ask(); }
      if (!d[0]) return retry('checkout');
      // Live 2026-09-26 (Suzanne): "So is it available today?" at this step got "Check-out would need to fall after Sep 26".
      // The check-in date again, asked about or "only", is one night; index.ts then answers it from the calendar.
      if (d[0] === f.checkin && (AVAIL_RE.test(text) || /\b(only|just|lang|ra)\b/i.test(text))) { f.checkout = addDay(f.checkin!); f.step = f.pax ? 'offer' : 'pax'; return ask(); }
      if (d[0] <= f.checkin!) return ask(P.earliestCheckout(dm(f.checkin!), dm(addDay(f.checkin!)), L));
      f.checkout = d[0]; f.step = f.pax ? 'offer' : 'pax'; return ask();
    }
    case 'pax': {
      // s78 G11 (Angel replay turn 4, "di na po available ang 11??" read as a party of 11): an availability question with no guest
      // word is a question about a date, not the count - the model answers it from AVAILABILITY and the party ask follows.
      if (AVAIL_WORD_RE.test(text) && !PAX_WORD_RE.test(text)) return { flow: f, reply: null, action: 'passthrough' };
      const p = parsePax(text);
      if (!p) return retry('guests');
      if (overCapacity(text, p)) return ask(P.overCapacityLine(p, L));
      f.pax = p; f.children = kidsIn(text) || undefined;
      // The guest already agreed to these dates (flow.agreed): the price and the details ask in one message.
      if (f.agreed) {
        f.step = 'contact';
        const lead = f.quoted // the price was just given: welcome them instead of quoting it twice (live probe 2026-09-28)
          ? P.partyWelcome(f.pax, L, f.children ?? 0)
          : rateLine(f, now);
        return ask(`${lead}\n\n${P.detailsAsk('', L, false)}`);
      }
      f.step = 'offer';
      // SPEC-39 4.4: a family is welcomed as one before the price ("Your family of three, then, ...").
      return f.children ? ask(`${P.partyWelcome(f.pax, L, f.children)}\n\n${prompt(f, null, false, now)}`) : ask();
    }
    case 'offer': {
      if (offerNo(text)) return { flow: { ...f, step: 'cancelled' }, reply: P.cancelReply(L), action: 'cancelled' };
      // SPEC-39 3.6: the yes may carry a thank-you or a good night - returned before the details ask.
      if (OFFER_YES_RE.test(text)) { f.step = 'contact'; return ask(f.name || f.phone || f.email ? undefined : P.detailsAsk(P.first(name), L, true, P.echoOf(text))); }
      // s79 (probe 2026-10-08: "2 nights lng po ang pwde mabook :(" after Oct 19 to 22 was offered got the 3-night price again): a
      // shorter count with no dates is the same check-in for that many nights - acknowledged, priced and offered (a subset of an open stay).
      const n = parseDates(text, now)[0] ? null : nightsIn(text);
      if (n && n < nights(f.checkin!, f.checkout!)) {
        f.checkout = addDay(f.checkin!, n);
        return ask(`${P.choiceAck(n === 1 ? dm(f.checkin!) : dmRange(f.checkin!, f.checkout), L)} ${prompt(f, null, false, now)}`);
      }
      return { flow: f, reply: null, action: 'passthrough' }; // anything else: the model answers and the offer is asked again
    }
    case 'contact': {
      if (text.includes('?')) return { flow: f, reply: null, action: 'passthrough' };
      // A correction arriving here is a correction, not a name. "actually make it <dates>" was read as
      // the guest's NAME ("Actually Make It To") and the flow carried on with the OLD dates - a booking
      // error, not a wording one (probe-matrix confirm-correction, 2026-09-18). Same rule the confirm
      // step below already applies: at this step dates win over parseName.
      const dc = parseDates(text, now);
      if (dc[0] && dc[0] >= today) {
        f.checkin = dc[0];
        if (dc[1] && dc[1] > dc[0]) f.checkout = dc[1];
        else if (f.checkout! <= dc[0]) { f.step = 'checkout'; return ask(); }
        return askNext();
      }
      const ph = parsePhone(text), em = parseEmail(text), nm = parseName(text);
      if (ph) f.phone = ph;
      if (em) f.email = em;
      f.name = f.name ? fullNameFor(f.name, text) ?? f.name : firstName(nm, text);
      if (!ph && !em && !nm) return retry('details');
      if (!f.name || !f.phone || !f.email) return askNext();
      // SPEC-39 3.6b (D-300.3): the details are complete - the hold opens now, and the card, the payment and the amount-set
      // QR go out as one turn. s138: the full stay amount, whatever the days to check-in.
      f.step = 'confirm'; f.pay_full = true;
      return { flow: f, reply: null, action: 'submit' };
    }
    case 'confirm': {
      // SPEC-39 3.6b: only reached when a submit did not go through (the details step submits). A question passes
      // through; corrections ride along ("full na lang, 3 guests" keeps the 3); anything else sends the request again.
      const d = parseDates(text, now), p = PAX_WORD_RE.test(text) ? parsePax(text) : null, ph = parsePhone(text), e = parseEmail(text);
      if (text.includes('?') && !(d[0] && d[0] >= today) && !p && !ph && !e) return { flow: f, reply: null, action: 'passthrough' };
      if (d[0] && d[0] >= today) { f.checkin = d[0]; if (d[1] && d[1] > d[0]) f.checkout = d[1]; else if (f.checkout! <= d[0]) { f.step = 'checkout'; return ask(); } }
      if (p && !overCapacity(text, p)) { f.pax = p; f.children = kidsIn(text) || undefined; }
      if (ph) f.phone = ph;
      if (e) f.email = e;
      f.pay_full = true;
      return { flow: f, reply: null, action: 'submit' };
    }
    case 'await_receipt': {
      // SPEC-39 3.6b (D-300.3): the hold and the QR are out. "yes" or "ok" needs nothing more (s138: the QR already carries the
      // full stay amount, so there is no fee or full choice); a correction re-shows the card with no new QR (the total does not move with the count); new dates
      // go to the host (SPEC-31 s1). Anything else - a question - is the model's, under the pay-hold hint.
      // A change of dates only when the guest asks for one: written dates that differ from the held stay AND a change word.
      // "Can we check in at 2pm on Oct 20?", "I'll send the payment on Oct 8", "pay the balance on Oct 19?" are not changes.
      const d = parseDates(text.replace(/\b(today|tonight|ngayon|karon|tomorrow|tmrw|bukas|ugma)\b/gi, ' '), now);
      // One date is new only when it is neither held date, and never beside "hold" ("adjust the hold until Oct 19"); a range is
      // new when either end moves.
      const newDates = !!d[0] && d[0] >= today && (d[1] ? d[0] !== f.checkin || d[1] !== f.checkout : d[0] !== f.checkin && d[0] !== f.checkout && !/\bhold\b/i.test(text));
      // "na lang" moves the stay only with a date RANGE ("Oct 21 to 23 na lang po"); with one date it is usually the payment day,
      // as is any single date beside a payment word ("Pwede Oct 10 na lang bayad instead?").
      const verb = CHANGE_RE.test(text), asks = verb || (d.length === 2 && /\b(na ?lang|nalang)\b/i.test(text));
      const payDay = PAY_DAY_RE.test(text); // a payment word beside a date: "Oct 19 na lang bayad ko, Oct 20 check-in pa rin"
      // A change word with a date RANGE is a change even beside a payment word ("move to Oct 25 to 27 and I'll pay the balance").
      if (newDates && asks && ((verb && !!d[1]) || !payDay)) return { flow: f, reply: null, action: 'change' };
      if (text.includes('?')) return { flow: f, reply: null, action: 'passthrough' };
      const who = P.first(f.name ?? name);
      const p = PAX_WORD_RE.test(text) ? parsePax(text) : null, ph = parsePhone(text), e = parseEmail(text);
      const full = fullNameFor(f.name, text); // the answer to the full-name line under the payment message
      if (full) f.name = full;
      if (full || (p && !overCapacity(text, p)) || ph || e) {
        if (p && !overCapacity(text, p)) { f.pax = p; f.children = kidsIn(text) || undefined; }
        if (ph) f.phone = ph;
        if (e) f.email = e;
        return { flow: f, reply: correctionCard(f, name, now, L), action: 'correct' };
      }
      if (YES_RE.test(text)) return ask(P.qrAckLine(who, peso(f.deposit ?? f.total ?? 0), L));
      return { flow: f, reply: null, action: 'passthrough' };
    }
    default: return { flow: f, reply: null, action: 'passthrough' };
  }
}

// ponytail: one QR (GCash) in Messenger; UnionBank/InstaPay stays on the site page linked below.
/** "bukas" / "tomorrow", "ngayong araw" / "today", else the weekday - Manila calendar days between now and the hold end. */
function relDay(iso: string, now: Date, lang: Lang | undefined): string {
  const day = (d: Date) => d.toLocaleDateString('en-CA', { timeZone: 'Asia/Manila' });
  const diff = Math.round((Date.parse(day(new Date(iso))) - Date.parse(day(now))) / 86_400_000);
  if (diff === 0 || diff === 1) return P.relDayWord(diff, lang);
  return new Date(iso).toLocaleDateString('en-PH', { timeZone: 'Asia/Manila', weekday: 'long' });
}
/** SPEC-10 control 6 and D-168/D-169: the payment message's facts, sealed here; its words are persona.ts's (APPROVED). */
export function paymentReply(flow: Flow, name: string | null, _siteUrl: string, now = new Date()): string {
  const until = holdUntil(flow.hold_expires_at);
  return P.paymentMessage({
    name: P.first(name),
    dates: dmRange(flow.checkin!, flow.checkout!), // SPEC-14: "Oct 20 to 22", "Sep 30 to Oct 2"
    ref: flow.ref, until, rel: flow.hold_expires_at ? relDay(flow.hold_expires_at, now, flow.lang) : '',
    hold: !!flow.hold,
    due: peso(flow.deposit ?? flow.total!), // s138: the amount due to confirm (equals the stay for every new flow; a flow from before the deploy keeps its stored 50% fee, the same figure the QR carries)
  }, flow.lang);
}
