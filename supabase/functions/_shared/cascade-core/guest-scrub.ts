// guest-scrub (Cassy inbox, 2026-11-30): the ONE place that finds a guest's phone number and a list of names in guest text, and scrubs the lines that carry them.
// Moved out of airbnb-email-sync/message.ts (findPhone, findNames, fold, maskedBody's line scrub) so the Airbnb store and every staff-inbox read use the same rule.
// message.ts re-exports findPhone / findNames / fold unchanged. Pure; no I/O.
import { cleanName, normalizePhone } from '../../telegram-expense/guest.ts';

const MAX_NAMES = 6;
const PHONE = /(?<![\d+])(?:\+?63|0)[\s-]?9\d{2}[\s-]?\d{3}[\s-]?\d{4}(?!\d)/g;
const PHONE_CUE = /\b(?:contact|cp|cell|mobile|phone|number|no\.?|viber|whatsapp|whats\s?app|call|text|reach)\b[^\n\d+]{0,25}$/i;
const PAY_CUE = /\b(?:gcash|maya|account|acct)\b/i; // a payment account number is not the guest's contact, unless a contact cue sits beside it
const HOST_PHONES = new Set(['09560115744']); // the property's payment number (the one ops-money.ts hides): a guest quoting it is not giving theirs

/** The guest's Philippine mobile as 09XXXXXXXXX. Two different numbers: only one with a "my number" style cue before it counts, else none. */
export function findPhone(text: string): string | null {
  const found: Array<{ n: string; cued: boolean }> = [];
  for (const m of text.matchAll(PHONE)) {
    const n = normalizePhone(m[0]);
    if (!n || HOST_PHONES.has(n)) continue;
    const before = text.slice(Math.max(0, (m.index ?? 0) - 40), m.index ?? 0), cued = PHONE_CUE.test(before);
    if (PAY_CUE.test(before) && !cued) continue;
    found.push({ n, cued });
  }
  const distinct = [...new Set(found.map((f) => f.n))];
  if (distinct.length <= 1) return distinct[0] ?? null;
  const cued = [...new Set(found.filter((f) => f.cued).map((f) => f.n))];
  return cued.length === 1 ? cued[0] : null;
}

// A name list needs a cue: "companions: ...", "kasama ko si ...", "guests are ...", or two or more numbered / bulleted lines that each look like a name.
const CUE = /\b(?:companions?|kasama(?:ng|n)?(?:\s+(?:ko|namin))?|kasamahan|names?(?:\s+of\s+(?:my\s+|the\s+)?(?:guests?|companions?|kasama))?|(?:other\s+)?guests?\s+(?:are|will\s+be|po\s+ay)|with\s+me(?:\s+(?:are|is))?|bisita)\b[\s:,-]*(?:(?:are|is|ay|si|sina|na\s+sina|ni)\b[\s:,-]*)?(.*)$/i;
const SPLIT = /\s*(?:,|;|&|\/|\+|\band\b|\bat\b|\bsi\b|\bsina\b|\bni\b)\s*/i;
const BULLET = /^\s*(?:\d{1,2}[.)]|[-•*])\s*(.+)$/;
const STOP = new Set(['and', 'at', 'the', 'my', 'our', 'we', 'us', 'is', 'are', 'will', 'be', 'wife', 'husband', 'kids', 'kid', 'son', 'daughter', 'friends', 'friend', 'family', 'mom', 'dad', 'mother', 'father', 'adults', 'adult', 'children', 'child', 'baby', 'guests', 'guest', 'total', 'pax', 'persons', 'people', 'check', 'in', 'out', 'arrive', 'arrival', 'around', 'time', 'am', 'pm', 'her', 'his', 'their', 'sister', 'brother', 'cousin', 'partner', 'asawa', 'anak', 'lola', 'lolo', 'tita', 'tito', 'kuya', 'ate', 'ako', 'kami', 'sila', 'po', 'opo', 'thank', 'thanks', 'you', 'hello', 'hi', 'to', 'of', 'for', 'with', 'also', 'may', 'ang', 'ng', 'mga']);

/** One person's name or null: 2-4 words of letters (. ' - allowed), none a stop word, via the same cleaner the /guest reader uses. */
function asName(s: string): string | null {
  const t = s.replace(/\([^)]*\)/g, ' ').replace(/\s+/g, ' ').trim().replace(/[.!?:]+$/, '');
  if (!/^[\p{L}][\p{L}.'-]*(?: [\p{L}][\p{L}.'-]*){1,3}$/u.test(t)) return null;
  const words = t.toLowerCase().split(' ');
  if (words.some((w) => STOP.has(w.replace(/[.]/g, ''))) || words.filter((w) => w.replace(/[.]/g, '').length >= 2).length < 2) return null;
  return cleanName(t);
}

export function findNames(text: string): string[] {
  const names: string[] = [];
  const add = (chunk: string) => { for (const p of chunk.replace(/\([^)]*\)/g, ' ').split(SPLIT)) { const n = asName(p); if (n) names.push(n); } };
  const lines = text.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const cue = CUE.exec(lines[i]);
    if (cue) {
      if (cue[1].trim()) add(cue[1].split(/[!?]|(?<=\p{L}{2})\.(?:\s|$)/u)[0]); // the list ends where the sentence does ("D." initials stay)
      else for (let j = i + 1; j < lines.length; j++) { const b = BULLET.exec(lines[j]) ?? (lines[j].trim() && j === i + 1 ? [lines[j], lines[j]] : null); if (!b) break; add(b[1]); }
    }
  }
  if (!names.length) { // no header cue: two or more bullet lines that are all names
    const run = lines.map((l) => BULLET.exec(l)?.[1]).filter((x): x is string => !!x).map(asName);
    if (run.length >= 2 && run.every(Boolean)) names.push(...(run as string[]));
  }
  return [...new Set(names)].slice(0, MAX_NAMES);
}


export const fold = (s: unknown) => String(s ?? '').normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().trim();
const escRe = (x: string) => x.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

export const DETAILS_REMOVED = '[details removed]';

/** Line scrub: every line that carries a phone number, a name list, or a name found anywhere in the text (or in `extraNames`) becomes "[details removed]"; the other lines go through `mask`
 *  (e-mails, links, long numbers, money). Blank lines stay blank. `mask` is passed in (inbox-recent's maskGuestText) so this file has no import cycle. */
export function scrubLines(text: string, mask: (line: string) => string, extraNames: string[] = []): string {
  const names = [...findNames(text), ...extraNames].map(fold);
  return text.split(/\r?\n/).map((l) => {
    if (!l.trim()) return '';
    return findPhone(l) !== null || findNames(l).length > 0 || names.some((n) => n && fold(l).includes(n)) ? DETAILS_REMOVED : mask(l);
  }).join('\n');
}

/** Replace every word of the stay's guest name except the first name (the surname, a middle name, the parts of "SURNAME, Given") with "[name hidden]". Case and accents are ignored. */
export function hideOtherNameTokens(text: string, fullName: unknown, firstName: string): string {
  const keep = fold(firstName);
  const toks = [...new Set(String(fullName ?? '').split(/[\s,]+/).map((w) => w.replace(/[^\p{L}'’-]/gu, '')).filter((w) => w.length >= 2 && fold(w) !== keep))];
  let out = text;
  for (const w of toks) {
    for (const form of new Set([w, fold(w)])) out = out.replace(new RegExp(`(?<![\\p{L}])${escRe(form)}(?![\\p{L}])`, 'giu'), '[name hidden]');
  }
  return out;
}
