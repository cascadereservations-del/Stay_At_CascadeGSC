// Guest chat parsers (record booking phase 2, lane B). parsePhone and parseEmail moved here unchanged from
// messenger-concierge/booking.ts (which re-exports them), so guest-facebook-enrich can use them without bundling the whole
// concierge. parseBirthday and parseCity are new. Owner rules (Lloyd 2026-11-29): only what the guest TYPED or SHARED in the chat is
// read; an ADDRESS is never returned (a city candidate holding any address word, digit or street marker is dropped whole).
// Nothing here logs; callers never log what was parsed (counts and outcome codes only).

export function parsePhone(text: string): string | null {
  const digits = text.replace(/[^\d+]/g, '');
  const m = /(?:\+?63|0)(9\d{9})/.exec(digits);
  return m ? '0' + m[1] : null;
}

export function parseEmail(text: string): string | null {
  const m = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/.exec(text);
  return m ? m[0].toLowerCase() : null;
}

import { isAmbiguousPlace, isKnownPlace, isProvince } from './ph-places.ts';

// ---- birthday ---------------------------------------------------------------------------------------------------------------------------------------

// The guest's OWN birthday only: a first-person phrase ("my birthday/bday", "I was born", "DOB", "date of birth"). A bare "birthday" or
// "born" is someone else's or a trip ("birthday trip", "my son was born").
const BDAY_KW = /\b(?:my\s+(?:birth\s*day|b-?day|birth\s*date|birthdate|kaarawan)|(?:birth\s*day|b-?day|kaarawan)\s+ko|i\s*(?:was|'?m|am)\s+born|i\s+was\s+born|date of birth|dob)\b/gi;
const OTHER_PERSON = /\b(?:wife|husband|asawa|son|daughter|anak|mama|papa|mom|mommy|mother|nanay|dad|daddy|father|tatay|kid|kids|child|children|baby|sister|brother|friend|girlfriend|boyfriend|partner|fianc[ée]e?|his|her|their|your|ate|kuya)(?:'?s)?\b/i;
const MONTHS: Record<string, number> = {
  jan: 1, january: 1, feb: 2, february: 2, mar: 3, march: 3, apr: 4, april: 4, may: 5, jun: 6, june: 6, jul: 7, july: 7,
  aug: 8, august: 8, sep: 9, sept: 9, september: 9, oct: 10, october: 10, nov: 11, november: 11, dec: 12, december: 12,
};
const MONTH_RE = '(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)';

function isoDate(y: number, m: number, d: number, today: string): string | null {
  const ny = +today.slice(0, 4);
  if (y > ny - 16 || y < ny - 100 || m < 1 || m > 12 || d < 1 || d > 31) return null;
  const dt = new Date(Date.UTC(y, m - 1, d));
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== m - 1 || dt.getUTCDate() !== d) return null; // 31 Feb and the like
  const iso = `${y}-${String(m).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
  return iso > today ? null : iso; // never a future date
}

/** The guest's own birthday ("my birthday is March 5, 1990", "I was born on 1990-03-05", "DOB: 05 Mar 1990"). A full year is required, and
 *  the age must be 16 to 100. A bare "birthday" or "born", or a possessive about someone else before the keyword ("my wife's birthday",
 *  "wife DOB", "my son was born"), returns null. A numeric date whose day and month could be swapped (05/03/1990) is ambiguous: null. */
export function parseBirthday(text: string, now = new Date()): string | null {
  const today = now.toISOString().slice(0, 10);
  BDAY_KW.lastIndex = 0;
  let kw: RegExpExecArray | null;
  while ((kw = BDAY_KW.exec(text))) {
    const before = text.slice(Math.max(0, kw.index - 40), kw.index).split(/[.!?;\n]/).pop() ?? '';
    if (OTHER_PERSON.test(before)) continue;
    const v = dateNear(text.slice(kw.index, kw.index + kw[0].length + 70), today);
    if (v) return v;
  }
  return null;
}

function dateNear(win: string, today: string): string | null {
  let m: RegExpExecArray | null;
  if ((m = /\b(\d{4})-(\d{1,2})-(\d{1,2})\b/.exec(win))) return isoDate(+m[1], +m[2], +m[3], today);
  if ((m = new RegExp(`\\b${MONTH_RE}\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?,?\\s+(\\d{4})\\b`, 'i').exec(win))) return isoDate(+m[3], MONTHS[m[1].toLowerCase()], +m[2], today);
  if ((m = new RegExp(`\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?${MONTH_RE}\\.?,?\\s+(\\d{4})\\b`, 'i').exec(win))) return isoDate(+m[3], MONTHS[m[2].toLowerCase()], +m[1], today);
  if ((m = /\b(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})\b/.exec(win))) {
    const a = +m[1], b = +m[2], y = +m[3];
    if (a > 12 && b <= 12) return isoDate(y, b, a, today);
    if (b > 12 && a <= 12) return isoDate(y, a, b, today);
    if (a === b && a <= 12) return isoDate(y, a, b, today);
    return null; // 05/03/1990: day-first or month-first, so not guessed
  }
  return null;
}

// ---- city -------------------------------------------------------------------------------------------------------------------------------------------

const ADDRESS_WORD = /^(?:st\.?|street|ave\.?|avenue|blk\.?|block|lot|brgy\.?|barangay|purok|subd\.?|subdivision|village|road|rd\.?|drive|dr\.?|unit|bldg\.?|building|phase|zone|sitio|compound|hotel|resort|condo|condominium|airport|apartment|apt\.?|floor|flr|room|rm|highway|hwy|lane|ln|boulevard|blvd|extension|ext|homes?|heights|residen(?:ce|ces|cia)|towers?|estates?|villas?|gardens?|parks?|hills|ville|place|court|townhomes?|town ?house|st)$/i;
const CITY_STOP = /^(?:and|for|po|pero|but|because|since|kasi|we|i|kami|ako|on|at|in|to|next|this|last|the|a|an|my|our|with|so|then|when|if|or|will|would|can|could|want|wanted|planning|plan|coming|visiting|looking|need|needs|please|pls|thanks|thank|kasama|mag|magbook|book|booking|stay|staying|arrive|arriving|arrival|nights?|days?|guests?|adults?|pax|monday|tuesday|wednesday|thursday|friday|saturday|sunday|jan|january|feb|february|mar|march|apr|april|may|jun|june|jul|july|aug|august|sep|sept|september|oct|october|nov|november|dec|december)$/i;
const NOT_A_PLACE = /^(?:the|a|an|my|our|work|home|abroad|here|there|us|uk|usa|overseas|outside|far|nearby|town|city|province|where|which|your|you|them|him|her|it|that|this)$/i;
// "I'm from Davao", "we are from Manila", "based in Cebu", "I live in Quezon City, Metro Manila", "taga-Davao", "city: Iloilo"
const CITY_TRIGGER = /(?:\b(?:i'?m|i am|we'?re|we are|am|are)\s+(?:originally\s+)?from\s+|\b(?:based|residing|living|live|lives|reside|resides)\s+in\s+|\btaga[- ]?|\b(?:home\s*)?city\s*(?:is|:|=|-)\s*|\bnagmula\s+(?:sa|kami sa)\s+)/gi;

function titleCase(w: string): string {
  if (/^(?:de|del|of|la|y)$/i.test(w)) return w.toLowerCase();
  return w.split(/(?<=[-'])/).map((p) => p.charAt(0).toUpperCase() + p.slice(1).toLowerCase()).join('');
}

/** Reads the first city the guest named after a place trigger. Up to 4 words, one optional ", Province" of up to 3 words. An address
 *  (any street, block, lot, barangay, building word, or a digit) is never returned, and a candidate that holds one is dropped whole. */
export function parseCity(text: string): string | null {
  CITY_TRIGGER.lastIndex = 0;
  let t: RegExpExecArray | null;
  while ((t = CITY_TRIGGER.exec(text))) {
    const rest = text.slice(t.index + t[0].length);
    const words: string[] = [];
    let comma = 0, i = 0, broke = false;
    const re = /\s*(,)?\s*([\p{L}][\p{L}'.-]*)|\s*([^\s\p{L}])/gu;
    let w: RegExpExecArray | null;
    let pos = 0;
    while ((w = re.exec(rest)) && w.index === pos && i < 8) {
      pos = re.lastIndex;
      if (w[3] !== undefined) { broke = true; break; } // digit, symbol or other punctuation ends the place (an address digit makes the check below fail)
      const word = w[2].replace(/[.']+$/, '');
      if (w[1]) { if (comma || !words.length) break; comma = words.length; }
      if (!word || CITY_STOP.test(word)) break;
      if (words.length - comma >= (comma ? 3 : 4)) break;
      words.push(word);
      i++;
    }
    if (broke) {
      const nxt = rest.slice(pos).trimStart();
      if (/^\d/.test(nxt) || /^[#@]/.test(nxt)) continue; // a digit right after the place: an address, not a city
    }
    if (!words.length) continue;
    if (NOT_A_PLACE.test(words[0]) || words.some((x) => ADDRESS_WORD.test(x))) continue;
    // Only a known city, municipality, province or well-known foreign city is returned (the longest known run from the start); anything
    // else (a village, condo, estate) is dropped whole. An optional ", Province" is kept only when it too is known.
    const head = comma ? words.slice(0, comma) : words, tail = comma ? words.slice(comma) : [];
    let k = head.length;
    while (k > 0 && !isKnownPlace(head.slice(0, k).join(' '))) k--;
    if (!k && comma) {
      // The head is no known place (a barangay, or an ambiguous barangay/municipality name): a known city or province after the comma is kept
      // alone ("Bagumbayan, Quezon City" gives "Quezon City"); an ambiguous head stays only when a province follows ("San Jose, Occidental Mindoro").
      let tp = tail.length;
      while (tp > 0 && !isKnownPlace(tail.slice(0, tp).join(' '))) tp--;
      if (!tp) continue;
      const tailOut = tail.slice(0, tp).map(titleCase).join(' ');
      const keepHead = isAmbiguousPlace(head.join(' ')) && isProvince(tail.slice(0, tp).join(' ')) && !/^city$/i.test(tail[tp - 1]); // "Quezon City" is the city, not the Quezon province
      const o = keepHead ? `${head.map(titleCase).join(' ')}, ${tailOut}` : tailOut;
      if (o.length >= 2 && o.length <= 60 && !/\d/.test(o)) return o;
      continue;
    }
    if (!k && isAmbiguousPlace(head.join(' ')) && /^city$/i.test(words[words.length - 1] ?? '')) {
      const o = words.map(titleCase).join(' '); // "San Jose City": the city is named outright
      if (o.length <= 60 && !/\d/.test(o)) return o;
    }
    if (!k) continue;
    let pv = k === head.length ? tail.length : 0;
    while (pv > 0 && !isKnownPlace(tail.slice(0, pv).join(' '))) pv--;
    const out = [head.slice(0, k).map(titleCase).join(' '), ...(pv ? [tail.slice(0, pv).map(titleCase).join(' ')] : [])].join(', ');
    if (out.length >= 2 && out.length <= 60 && !/\d/.test(out)) return out;
  }
  return null;
}

// ---- one pass over a thread --------------------------------------------------------------------------------------------------------------------------

export type ChatFacts = { phone?: string; email?: string; birthday?: string; city?: string };

/** Phone, e-mail, birthday and city from what the GUEST typed: the booking flow's own slots first (typed at the contact step), then the
 *  guest's messages newest first. Bot and host lines are never passed in. */
export function chatFacts(guestTexts: string[], flow?: { phone?: string | null; email?: string | null } | null, now = new Date()): ChatFacts {
  const out: ChatFacts = {};
  const phone = flow?.phone ? parsePhone(String(flow.phone)) : null;
  if (phone) out.phone = phone;
  const email = flow?.email ? parseEmail(String(flow.email)) : null;
  if (email) out.email = email;
  for (let i = guestTexts.length - 1; i >= 0; i--) {
    const t = String(guestTexts[i] ?? '');
    if (!t) continue;
    if (!out.phone) { const v = parsePhone(t); if (v) out.phone = v; }
    if (!out.email) { const v = parseEmail(t); if (v) out.email = v; }
    if (!out.birthday) { const v = parseBirthday(t, now); if (v) out.birthday = v; }
    if (!out.city) { const v = parseCity(t); if (v) out.city = v; }
    if (out.phone && out.email && out.birthday && out.city) break;
  }
  return out;
}
