// Concierge communication protocol, the part code can check (session 28, 2026-09-17).
// Source: docs/concierge-communication-protocol.md. Three moves in every reply, in this order:
//   1. ANSWER   - if the guest asked something, the first sentences answer it (never skipped by a flow)
//   2. ACKNOWLEDGE - the person before the fact: name, "po", what they told us
//   3. ADVANCE  - one ask at most, and the guest is never left without a next step
// lintReply() is run over every canned prompt in voice.test.ts (fails the build) and over every
// outgoing reply at runtime (warn-only log `voice_lint`, so live drift is visible without blocking).

import { AMENITY_RE, SEE_RE, TRUST_RE } from './booking.ts';
import { SIGNATURE } from './persona.ts'; // read inside functions only (persona.ts imports this file)
import { AIRBNB_URL, SITE_URL } from '../_shared/cascade-core/facts.ts';
import { EARLY_FEE_PHP, SECURITY_DEPOSIT_PHP } from '../_shared/cascade-core/pricing.ts';

export type Violation = 'no_answer' | 'form_speak' | 'two_asks' | 'too_long' | 'cold_opener' | 'robot_word' | 'shouting' | 'too_dense' | 'command_tone' | 'exclaim' | 'boilerplate';

const QUESTION_RE = /\?|\b(is it|are there|do you|does it|can we|can i|may i|pwede|meron|may (?:\w+ )?ba|magkano|how (much|far|many|long)|available|avail|bakante)\b/i;
const FORM_RE = /^\s*(your|enter|provide|input|type)\s+(mobile|number|phone|e-?mail|name|date)/i;
const ROBOT_RE = /\b(as an ai|language model|bot|automated|process(ing)? (your )?(booking|request)|ticket|form)\b/i;
const COLD_RE = /^\s*(what|which|when|how many|your)\b[^.!]*\?\s*$/i;
// Cassy persona (D-167): guide, never command; no exaggerated enthusiasm.
const COMMAND_RE = /(^|\n|[.!?]\s+)(send|reply|tap|enter|pay|scan|upload|click)\s+(me|us|the|your|a|an|₱|\d|it|here|now|deposit|full)\b/i;
const EXCLAIM_RE = /\b(wonderful|amazing|awesome|lovely|fantastic|great news|good news|napakagandang|lubos (po )?kaming nagagalak|ikinagagalak)\b|!{2,}/i;
// D-168 section 22: corporate / translated filler a real host would never type.
const BOILERPLATE_RE = /\b(rest assured|please be advised|kindly|absolutely|certainly|great question|happy to help|discreetly|at your earliest convenience|do not hesitate|utmost (pleasure|satisfaction)|valued (customer|guest)|esteemed guest|highly value your patronage|any inconvenience this may have caused|nagagalak|settle in without a second thought|so you can stay connected|ipabatid|pahingi|pakibigay|pasayloa kami sa dakong)\b/i;

// Session 29 (live, "is there parking?" at confirm): the model echoed the stay card from history and rephrased the site
// invite, so the card went out twice with an invite between. When the flow's own ask follows, only the answer is kept.
const FLOW_NOISE_RE = /^(here are your stay details|here's your stay|ito po ang details|mao ni ang details|📅|📞|💰|💳|to secure (your|the) stay|para ma-secure|👉)|https?:\/\/|\b(our|sa) site\b|\bdirect(ly)? book|\bdetails\b[^\n]{0,20}\bstay\b|\bstay details\b|· \d+ nights?\b|^\W{0,4}total ₱|ready whenever you are/i;
export const CLOSER_RE = /\s*[^.!?\n]*\b(any (other|more|further) questions|(iba|uban|ubang|lain|laing)\b[^.!?\n]{0,25}(katanungan|questions?|tanong|pangutana)|mag-atubili)\b[^.!?\n]*[.!?]?/gi;
/** The model's answer without an echoed card, a site invite or an "any other questions" closer. Never returns ''. */
export function answerOnly(reply: string): string {
  const paras = reply.split(/\n\s*\n/);
  const cut = paras.findIndex((p) => FLOW_NOISE_RE.test(p.trim()));
  return (cut < 0 ? paras : paras.slice(0, cut)).join('\n\n').replace(CLOSER_RE, '').trim() || paras[0].trim();
}

/** Protocol 07 section 4: "po" is purposeful, one or two per message. The model's Taglish parking answer carried six
 *  (live, session 29). "po" is an enclitic, so dropping the extras leaves every sentence intact; "opo"/"pong" are untouched. */
export function thinPo(text: string, keep = 2): string {
  let n = 0;
  return text.replace(/ po\b/g, (m) => (++n > keep ? '' : m));
}
/** D-311.5 (golden fu-second-link-en, "Ben, yes po, free parking..."): an English reply carries no "po" ("opo" is "yes");
 *  `keep` 1 for a guest who wrote English with a courtesy "po" (D-245). */
export const noPo = (text: string, keep = 0): string => thinPo(text.replace(/\b([Oo])po\b/g, (_m, o: string) => (o === 'O' ? 'Yes' : 'yes')), keep);
/** Lloyd 2026-12-16 (light Taglish, supersedes D-474's "at most one po"): a Taglish guest reads English with 2-3 "po".
 *  Deterministic and idempotent: "Yes," opening a sentence becomes "Opo," (not counted); then "po" is added in natural slots,
 *  in this order, until the message holds 2: "Thank you", "is open / is available / are available", a question's "?".
 *  Never a URL line, the 👉 line, the signature, a number-only line or a stay-card bullet line. At most 3 in all (thinPo). */
const PO_SKIP_RE = /https?:\/\/|^\s*👉|^\s*Cassy, Cascade Concierge\s*$|^[\s\d.,:₱+()/-]*(?:PHP)?[\s\d.,:₱+()/-]*$|^\s*(?:👤|📅|📞|💰|🏷️|🔐|⏳|•|·|-\s)/u;
export function taglishTouch(text: string): string {
  const lines = text.split('\n');
  const skip = lines.map((l) => PO_SKIP_RE.test(l));
  const each = (fn: (l: string) => string) => lines.forEach((l, i) => { if (!skip[i]) lines[i] = fn(l); });
  each((l) => l.replace(/(^|[.!?]["']?\s+)Yes,/g, '$1Opo,'));
  const have = () => (lines.join('\n').match(/ po\b/g) ?? []).length;
  const before = have();
  const once = (re: RegExp, to: string) => {
    if (have() >= 2) return;
    const i = lines.findIndex((l, k) => !skip[k] && re.test(l));
    if (i >= 0) lines[i] = lines[i].replace(re, to);
  };
  once(/\b(thank you)\b(?! po)/i, '$1 po');
  once(/\b((?:you['\u2019]re|you are) (?:most |very )?welcome|our pleasure|noted with thanks)\b(?! po)/i, '$1 po'); // the closer: "You're most welcome po, Ella."
  once(/\b(is open|is available|are available)\b(?! po)/, '$1 po');
  if (have() < 2) { const i = lines.findIndex((l, k) => !skip[k] && !/(?:PHP|₱)\s?\d/.test(l) && /\?\s*$/.test(l) && !/ po\b/.test(l)); if (i >= 0) lines[i] = lines[i].replace(/\?(\s*)$/, ' po?$1'); }
  return thinPo(lines.join('\n'), Math.max(3, before)); // never thins the po that code-written Tagalog text already had
}
/** Audit 2026-12-16: a first reply whose greeting already thanks the guest ("thank you for reaching out...") must not thank again at the
 *  taken-dates line ("Thank you for thinking of us for Jan 25 to 27."): that sentence goes and the reserved line opens on its fact. */
export const onceThanked = (text: string): string => {
  const [head] = text.split(/\n\s*\n/);
  if (!/thank you for|salamat/i.test(head) || !/cascade hideaway|pag-message/i.test(head)) return text;
  return text.replace(/(\n\s*\n)(?:Thank you for thinking of us for|Salamat po sa pag-consider sa amin para sa|Salamat sa pagpili namo para sa) [^.\n]*\.\s+/, '$1');
};
/** D-311.7 (golden promo-ask-tl, "automated na ring bumababa"): "automated" is a robot word; a Taglish reply says "kusa". Audit of
 *  3bd0e1b (D4): "kusang" only before a verb (nag-/mag-/i- or an -um- form: "kusang bumababa"), else "kusa" ("applies kusa",
 *  "kusa po ang discount", "kusa na ring"); a capital stays a capital. */
export const kusang = (text: string): string =>
  text.replace(/\b(?:automatic(?:ally)?|automated)\b/gi, (m: string, off: number, all: string) => {
    const next = /^\s+([\p{L}-]+)/u.exec(all.slice(off + m.length))?.[1] ?? '';
    const w = /^(?:nag|mag|i-|[a-z]?um)[\p{L}-]/iu.test(next) ? 'kusang' : 'kusa';
    return m[0] === 'A' ? 'K' + w.slice(1) : w;
  });
/** D-311.5 (golden s63-month-tl, "Hi Ben! ..." then "Ben, para sa 30 nights..."): when the greeting paragraph already named the
 *  guest, a paragraph that opens on the name again loses it ("Ben, para sa" -> "Para sa"). */
export function nameOnce(reply: string, name: string | null): string {
  const n = name?.trim().split(/\s+/).find((t) => !/\.$/.test(t) && t.replace(/[^\p{L}]/gu, '').length > 2) ?? name?.trim().split(/\s+/)[0];
  if (!n) return reply;
  const esc = n.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const [head, ...rest] = reply.split(/\n\s*\n/);
  if (!rest.length || !new RegExp(`^\\s*(?:hi|hello|hey|good \\w+|maayong \\p{L}+|magandang \\p{L}+)\\b[^\\n]{0,12}\\b${esc}\\b`, 'iu').test(head)) return reply;
  // A sentence that opens on the name, at a paragraph start or after a full stop ("We'd be delighted to have you. Ben, kailan...").
  const lead = new RegExp(`(^|[.!?]\\s+)(?:(?:sir|ma'?am)\\s+)?${esc}(?:\\s+po)?,\\s*(\\p{L})`, 'giu');
  return [head, ...rest.map((p) => p.replace(lead, (_m, pre: string, c: string) => pre + c.toUpperCase()))].join('\n\n');
}

const CONTRACTIONS: Array<[RegExp, string]> = [
  // Not after a preposition: "window for you would be" became "for you'd be", "how many of you will" became "of you'll" (golden run 2026-09-17).
  [/(?<!\b(?:for|to|of|with|from) )\b(We|we|You|you|I|They|they) would\b/g, "$1'd"], [/(?<!\b(?:for|to|of|with|from) )\b(We|we|You|you|They|they) are\b/g, "$1're"], [/(?<!\b(?:for|to|of|with|from) )\b(We|we|You|you|I|They|they) will\b/g, "$1'll"],
  [/\b(We|we|You|you|I|They|they) have\b(?= (?:been|already|prepared|arranged|noted|set|reserved))/g, "$1've"], [/\b(It|it|That|that|There|there) is\b/g, "$1's"],
  [/\b(D|d)o not\b/g, "$1on't"], [/\b(D|d)oes not\b/g, "$1oesn't"], [/\b(C|c)annot\b/g, "$1an't"], [/\b(I|i)s not\b/g, "$1sn't"],
];
/** Protocol 08: an English answer uses natural contractions (session 30: stiff, uncontracted English read as cold). */
export function contractions(text: string): string {
  let out = text;
  for (const [re, to] of CONTRACTIONS) out = out.replace(re, to);
  return out;
}

// Session 30 (Lloyd: "it would always revert back to blunt transactional responses"): every rule so far REMOVED something,
// and nothing checked that care was present, so a reply could pass every lint and still be cold. This is the positive
// check: a substantive reply shows care somewhere - anticipation, reassurance, an offer of help or a warm close
// (protocol 08 sections 6, 12, 22; 07 and 09 equivalents).
const CARE_RE = /\b(personally|passed it along|expect a reply|glad|look(ing)? forward|welcom(e|ing)|ready for you|prepared|we'?ll (have|take care|keep|check|arrange|let you know)|we'?ve (set|prepared|arranged|included|noted)|take care of|settle in|relax|peace of mind|at your own pace|take (all the|your) time|anytime|whenever you'?re ready|feel free|you'?re welcome to|enjoy|smooth (trip|arrival)|salamat|ihanda|handa|asikuhin|andam|atimanon|ayaw kabalaka|huwag (po )?mag-alala|gladly|makakatipid|makatipid|ihahanda|inaayos|imemessage namin|iche-check|i-share lang|i-send lang|share lang|handa na|asikasuhin|aasikasuhin|amo dayon|i-check namo|excited|delighted)\b|🌿|💚|😊|🙏|✨/i; // SPEC-32 s4 (F11); SPEC-39 (D-297.3): "delighted"
/** True when the reply is not in the register code settled for this turn (golden run 2026-09-17: an English question got
 *  the Taglish reference reply pasted whole; "Hm po per night?" got plain English). Narrow on purpose: two Tagalog markers
 *  in an English reply, any Tagalog-only word in a Bislish one, no Filipino word at all in a substantive Taglish one. */
// SPEC-28: a substantive Taglish reply needs TWO marks. English with one "po" passed as Taglish (live 2026-09-24,
// "magkano po kung 3 nights?"), so nothing measured it; the function words added here are what real Taglish carries.
const TL_MARK_RE = /\b(po|lang|dito|kayo|ninyo|namin|aming|puwede|pwede|salamat|kami|ang|sa|ng|mga|para|kaya|ba)\b/gi;
const TL_WORD_RE = /(?<!\b(?:hi|hello|dear|sir|ma'am|mr\.?|ms\.?|mrs\.?) )\b(?!kung pao\b)(ang|ng|mga|lang|dito|kayo|kayong|ninyo|ninyong|niyo|namin|naming|aming|kami|kaming|puwede|pwede|sa|para|kaya|ba|bahay|buong|bakante|petsa|gabi|presyo|bayad|hindi|wala|walang|kung|din|meron|muna|pong|ilan|kailan|kapag)\b/i;
export function offRegister(reply: string, lang: 'en' | 'tl' | 'bis'): boolean {
  const n = (reply.match(TL_MARK_RE) ?? []).length;
  if (lang === 'en') return TL_WORD_RE.test(reply); // one Tagalog word beyond "po", "Opo", "Salamat" is one too many (Lloyd 2026-12-30)
  if (lang === 'bis') return /\b(po|opo|kayo|namin|niyo|kasya|hindi|ngayon|dito|aming)\b/i.test(reply);
  return reply.length > 120 && n < 2;
}

/** Lloyd 2026-12-15 (live Taglish inquiry: "Inaayos na namin ang unit para ready na ang soft linens at cold aircon bago kayo dumating"):
 *  before a booking exists nothing is being prepared NOW; availability is only a calendar fact. True when a reply says otherwise.
 *  Lloyd 2026-12-15 later ("very transactional"): the future, conditional close ("We'll have everything prepared before you
 *  arrive", "fresh linens will be waiting") is on-brand and passes; only the present or done claim is caught. */
const PREP_RE = /\b(inaayos|inihahanda|hinahanda|inihanda)\b[^.!?\n]{0,40}\b(unit|bahay|room|place)\b|\b(we['’]?re|we are|currently|now)\s+(getting|making|setting|preparing)\s+(the\s+|your\s+)?(unit|home|place|room)\b|\b(unit|place|room|home)\s+is\s+(being\s+)?(prepared|made\s+ready|ready\s+for\s+you)\b/i;
export const claimsPreparation = (reply: string): boolean => PREP_RE.test(reply);
/** The same claim, removed sentence by sentence (the fallback when the one rewrite still carries it). */
export const dropPreparation = (reply: string): string =>
  reply.split(/\n{2,}/).map((p) => p.split(/(?<=[.!?])\s+/).filter((x) => !PREP_RE.test(x)).join(' ')).filter((p) => p.trim()).join('\n\n');

/** True when a model reply is long enough to carry care and carries none. Complaint and safety turns are handed off
 *  before this runs, so it is only used on routine answers. */
export function isCold(reply: string): boolean {
  // The canned site invite and its tagline ("…enjoy our best rates…") are not the model's warmth: judge the rest.
  // Golden run 2026-09-25 (R3): appendLook joins the link lines to the paragraph that held the warmth ("feel free", 🌿),
  // and dropping whole paragraphs with a link dropped the warmth too. Only link lines and site sentences go now.
  // Golden run 2026-09-25 (first-greeting-tl): code's own greeting and Cassy sentence are not the model's warmth either;
  // counted, they pushed a one-line model reply over the length bar.
  const own = reply.split('\n').filter((l) => !/👉|https?:\/\//.test(l))
    // s79 (golden reg-bot-bis after the s78 deploy: "We'd be glad to work out the exact direct total for you ..., so you can enjoy
    // our best rates." went whole, and its "glad" with it): from a model sentence only the tagline clause goes.
    .map((l) => sentencesOf(l).map((s) => s.replace(/,?\s*(?:so (?:that )?you can )?enjoy (?:our|the) best rates?\b/i, '')).filter((s) => !/best rates|on our (direct )?site|sa site namin|sa (aming|among) site/i.test(s)
      && !THANKED_RE.test(s) && !/\bCassy\b/.test(s)).join('')).join('\n')
    // Golden run 2026-09-25 (reg-bot-bis): "...for you. 🌿 Nasa aming site ang photos..." - the care mark shared a sentence
    // with the site, so it went with it. A care emoji anywhere in the reply counts.
    + (reply.match(/🌿|💚|😊|🙏|✨/gu) ?? []).join('');
  return own.trim().length > 140 && !CARE_RE.test(own);
}
/** Lloyd 2026-12-16 (the same tail on 19+ replies): the stock closing clause ("so you can stay connected and settle in without a
 *  second thought") is cut from the model's answer; the sentence keeps its fact. */
export const dropStockTails = (a: string): string =>
  a.replace(/,?[ \t]+(?:and[ \t]+)?so[ \t]+(?:that[ \t]+)?you[ \t]+(?:can[ \t]+)?(?:stay connected|settle in)\b[^.!?\n]*/gi, '').replace(/,?[ \t]+[^,.!?\n]*\bwithout a second thought\b/gi, '');
/** "Happy to help" is on the boilerplate list (R2); the approved first replies say "glad to help" (golden run 2026-09-25). */
export const gladNotHappy = (reply: string) => reply.replace(/\b(be|am|are|we'?re|we'?d be|i'?d be) happy to help\b/gi, (m) => m.replace(/happy/i, (h) => (h[0] === 'H' ? 'Glad' : 'glad')));

type L3 = 'en' | 'tl' | 'bis';
/** A decision moment ("let me think about it"): one sentence with both routes and the link, never a bare link. */
export const decisionInvite = (lang: L3, siteUrl: string) => ({
  en: `When you've decided, just tell us here and we'll arrange the booking in this chat, or you may secure the dates on our site:`,
  tl: `Kapag nakapag-decide po kayo, sabihin lang dito and we'll arrange the booking sa chat, o maaari ninyong i-secure ang dates sa aming site:`,
  bis: `Kung naka-decide na mo, ingna lang mi diri and we'll arrange the booking sa chat, or pwede pud i-secure ang dates sa among site:`,
})[lang] + `\n\n👉 ${siteUrl}`;
// Session 58 live probe: "Salamat po sa pag-reach out sa Cascade Hideaway." was missed, so the greeting went on top of it
// and the guest was thanked twice in one opening.
const THANKED_RE = /thank you for (reaching out|messaging|checking|asking)|so glad you found|welcome to cascade|salamat(?: po)? sa pag-?(?:message|mensahe|reach out|pag-?abot)/i;
/** D-269 (protocol: "one 🌿 at a close"; live 2026-09-27 the model put one mid-message and wrote on after it): a leaf
 *  that closes the message stays (the last one only); a leaf anywhere else goes. */
export function leafAtClose(reply: string): string {
  if (!reply.includes('🌿')) return reply;
  return reply.trimEnd().endsWith('🌿') ? reply.replace(/\s*🌿(?=[\s\S]*🌿)/gu, '') : reply.replace(/[ \t]*🌿/gu, '');
}
/** Golden run 2026-09-25 (first-rate-tl, R10 "5 paragraphs"): greeting, answer, dates ask, invitation and close each
 *  stood alone. Protocol rule 4 caps a reply at four paragraphs (a 👉 link line belongs to the paragraph above it), so
 *  the greeting paragraph joins the next one when the two fit in 320 characters. */
export function fitParagraphs(reply: string, max = 4): string {
  const isLink = (p: string) => /^(👉|https?:\/\/)/.test(p);
  let paras = reply.split(/\n\s*\n/).map((p) => p.trim()).filter(Boolean);
  // Golden 2026-09-25 (turnover-day tl): greeting + answer was 385 characters, so the shortest adjacent text pair that
  // fits in 320 is joined instead - never across a link line, so a link stays directly under its sentence.
  while (paras.filter((p) => !isLink(p)).length > max) {
    let best = -1;
    for (let i = 0; i + 1 < paras.length; i++) {
      if (isLink(paras[i]) || isLink(paras[i + 1])) continue;
      const len = paras[i].length + 1 + paras[i + 1].length;
      if (len <= 320 && (best < 0 || len < paras[best].length + 1 + paras[best + 1].length)) best = i;
    }
    if (best < 0) break;
    paras = [...paras.slice(0, best), `${paras[best]} ${paras[best + 1]}`, ...paras.slice(best + 2)];
  }
  return paras.join('\n\n');
}
/** Golden run 2026-09-25 (reg-bot-bis, R7): "Hi Ben!", "Yes, Ben,", "Salamat, Ben." - the name at most twice. Extra
 *  vocatives go from the end ("Salamat, Ben." -> "Salamat."); the greeting's use is never touched. */
export function capName(reply: string, name: string | null, max = 2): string {
  const first = name?.split(' ')[0];
  if (!first) return reply;
  const esc = first.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  let out = reply;
  const count = () => (out.match(new RegExp(`\\b${esc}\\b`, 'g')) ?? []).length;
  const voc = new RegExp(`,\\s*(?:(?:sir|ma'?am)\\s+)?${esc}(?=\\s*[,.!?])`, 'gi');
  while (count() > max) {
    const all = [...out.matchAll(voc)];
    const last = all[all.length - 1];
    if (!last || last.index === undefined) break;
    out = out.slice(0, last.index) + out.slice(last.index + last[0].length);
  }
  return out;
}
/** Live 2026-09-25 14:47Z: three drafts in a minute came back as malformed JSON ("Expected property name", "Unterminated
 *  string") and each guest got the host-handoff line instead of an answer. Fences are stripped, then the "reply" field is
 *  read on its own (raw newlines allowed). Throws SyntaxError only when no reply can be found. */
// D-286: the concierge contract is {answer, ask, uncertain, guest_name}; an old-shape {reply} is read as the answer.
export function parseDraftJson(raw: string): { answer?: string; ask?: string | null; reply?: string; uncertain?: boolean; guest_name?: unknown } {
  const t = raw.trim().replace(/^```(?:json)?\s*/i, '').replace(/\s*```\s*$/, '');
  try { return JSON.parse(t); } catch { /* read the fields on their own below */ }
  const field = (k: string) => {
    const m = t.match(new RegExp(`["']${k}["']\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"`, 's'));
    return m ? JSON.parse(`"${m[1].replace(/\r?\n/g, '\\n').replace(/\t/g, '\\t')}"`) as string : undefined;
  };
  try {
    const answer = field('answer'), reply = answer === undefined ? field('reply') : undefined;
    if (answer !== undefined || reply !== undefined) {
      const name = t.match(/["']guest_name["']\s*:\s*"([^"\\\n]{1,40})"/)?.[1];
      return { ...(answer !== undefined ? { answer, ask: field('ask') ?? null } : { reply }), uncertain: /["']uncertain["']\s*:\s*true/.test(t), guest_name: name ?? null };
    }
  } catch { /* fall through */ }
  throw new SyntaxError('draft_json_unreadable');
}
/** The chat already holds the guest count: a paragraph that only asks for it again is dropped (live 2026-09-17 18:34,
 *  the model asked despite the hint - D-097, code owns it). Never returns ''. */
const PAX_ASK_RE = /^[^\n]*\b(how many (guests|people|persons|of you)|number of guests|ilan po (kayo|ang)|pila (mo|ka tawo))\b[^\n]*\?\s*$/i;
export function dropPaxAsk(reply: string): string {
  const paras = reply.split(/\n\s*\n/);
  const kept = paras.filter((p) => !PAX_ASK_RE.test(p.trim()));
  if (!kept.length || kept.length === paras.length) return reply;
  // The canned site line opens with "Or…" because it used to follow that question.
  return kept.join('\n\n').replace(/(^|\n\n)Or you may\b/, '$1You may').replace(/(^|\n\n)O maaari rin po\b/, '$1Maaari rin po');
}

/** The chat already holds the guest's name: a sentence that asks for it is dropped (golden run 2, 2026-09-17). Never returns ''. */
const NAME_ASK_RE = /[^.?!\n]*\b(may we (know|have|ask)[^.?!\n]{0,20}\bname|what(?:'s| is) your name|ano(?:ng)? (?:po )?(?:ang )?pangalan|unsa(?:y)? (?:imong|inyong) ngalan)\b[^.?!\n]*\?/gi;
// Golden 2026-09-26 (first-rate-tl): "May we know your name po, and if you have dates in mind, share lang dito..." ends in
// "." so the whole-question rule above missed it. The leading name clause of a compound sentence goes; the rest stays.
const NAME_CLAUSE_RE = /\bmay we (?:know|have|ask for) (?:your|the) (?:first )?name(?: po)?,? and (?:also )?(\S)/giu;
export function dropNameAsk(reply: string): string {
  const out = reply.replace(NAME_ASK_RE, '').replace(NAME_CLAUSE_RE, (_m, c: string) => c.toUpperCase())
    .split(/\n\s*\n/).map((p) => p.trim()).filter(Boolean).join('\n\n');
  return out || reply;
}

/** D-286: an invitation sentence (golden-score R4 counts the same) and a closing sentence - the frame compose() writes, so
 *  cleanAnswer takes them out of the model's answer. */
export const INVITE_RE = /\b(on|sa) (our|aming|among|the) site\b|\bsite namin\b|\barrange (the|your|a|everything|it)\b|\bsecure (your|the|ang) (dates?|stay)\b|\bbook(ing)? (directly|direct) (on|sa|through)\b/i;
export const ASKING_RE = /\b(you (may|can)|we can arrange|feel free|whenever you('re| are| feel)|when you('ve| have)|puwede|pwede|maaari|kapag|kung ready)\b/i;
/** A warm close - also the answer's one sentence of care, so it goes only when compose() closes the message itself. */
export const CLOSE_START_RE = /^\s*(we'?d be (happy|glad|so glad) to (welcome|have) you|we'?d love to (host|welcome|have) you|we look forward to|(we'?re )?looking forward|masaya (po )?naming|we'?ll have everything (ready|prepared)|hope to (see|welcome) you)/i;
/** Never kept: the "we're here" closer beside a next step, and a promise of preparation to a guest with no booking (live 2026-09-30). */
export const ALWAYS_CLOSE_RE = /^\s*(we'?re (always )?here (if|whenever|for)|we'?re one message away)|prepared (for|before) (you |your )?arriv/i;
/** D-286: the model's one question asks for a slot the chat already holds (dates, the count, the name). */
const DATES_ASK_RE = /\b(which|what) dates\b|\bdates (do|would) you\b|\bdates in mind\b|\bpreferred dates\b|\bkailan\b|\bkanus-?a\b|\bcheck-?in and check-?out\b|\bmay dates na\b|\bnaa na (mo|moy) dates\b/i;
/** The line asks the guest for their dates (the model's ask, or the code's next step). */
export const asksDates = (s: string) => DATES_ASK_RE.test(s);
/** A share-your-dates statement ("Kung may dates na kayo in mind, i-share lang dito...", "If you have dates in mind, share
 *  them here...", "Just let us know your preferred dates..."). Golden AFTER #3: the model wrote one beside its own dates ask. */
export const DATES_NUDGE_RE = /\b(share|i-share|sabihin|ingna|let us know|tell us|send)\b[^.?!\n]{0,40}\b(dates?|petsa)\b|\b(if|kung|kapag|when)\b[^.?!\n]{0,30}\bdates?\b[^.?!\n]{0,40}\b(share|i-share|sabihin|ingna|let us know|tell us)\b/i;
export const asksHeld = (ask: string, held: { dates: boolean; pax: boolean; name: boolean }) =>
  (held.dates && DATES_ASK_RE.test(ask)) || (held.pax && PAX_ASK_RE.test(ask.trim())) || (held.name && ask.search(NAME_ASK_RE) >= 0);

// K18 fact guards (D-182). Availability and the early check-in fee reached the model as prompt text only, and the golden
// set caught both wrong: a booked range called open, PHP 400 for a 10 AM arrival. Code owns both facts; no wording added.
// Golden run 6: "Wi-Fi is available ... for your dates" was read as a date claim and the Wi-Fi answer was replaced. A claim
// needs the DATE to be what is open: "Oct 27 to 29 is open", "those dates are available", "available po ang Oct 20",
// "the unit is open from Oct 9".
const MD = String.raw`(?:(?:jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\.? ?\d{1,2}\b|\b\d{1,2}[/-]\d{1,2}\b)`;
const OPEN_CLAIM_RE = new RegExp(String.raw`(?:${MD}|\b(?:those|these|your|the) (?:dates|nights)\b)[^.!?\n]{0,40}\b(?:is|are|ay|remains?)\s+(?:(?:still|currently|now|also|po)\s+)*(?:open|available|bakante|vacant|libre)\b|\b(?:open|available|bakante|vacant|libre)\s+(?:(?:po|pa|na)\s+)*(?:ang|from|on|for|sa)\s+(?:the\s+)?(?:night\s+of\s+)?${MD}|\b(?:home|house|unit|property|place)\s+(?:is|are)\s+(?:(?:still|currently|now|also|po)\s+)*(?:open|available)\s+(?:po\s+)?for\s+(?:your|those|these)\s+(?:dates|nights)\b`, 'i');
const BOOKED_CLAIM_RE = new RegExp(String.raw`${MD}[^.!?\n]*\b(?:reserved|booked|taken)\b|\b(?:reserved|booked|taken)\b[^.!?\n]*${MD}`, 'i');
const NOT_OPEN_RE = /\b(not|isn't|aren't|no longer|hindi|dili)\s+((?:yet|po|pa|na|rin|din|currently)\s+)*(available|open|bakante|libre|vacant)\b/gi;
export const sentencesOf = (line: string): string[] => line.match(/[^.!?\n]+(?:[.!?]+|$)\s*/g) ?? [line];
/** SPEC-31 s4 (F4, F7): a question while the hold is open. The booking is already arranged, so no invitation, no link,
 *  and never "your booking is confirmed" or a promised reminder - that sentence becomes the code's own status line. */
// s79 (probe 2026-10-08, arrival turn on receipt_sent: "the smart lock PIN is ready na"): before the host confirms, the door is
// never ready and the guest is never told to go in - that sentence becomes the receipt status line too.
const PAY_CLAIM_RE = /(is|ay) (now )?confirmed|na-confirm na|we'?ll (send|email) .{0,30}(reminder|receipt)|\b(pin|door code|passcode|smart lock)\b(?![^.!?\n]*\b(once|after|kapag|pagka|before|bago|when)\b)[^.!?\n]{0,50}\b(ready|all set|naka-?set na|active na)\b|\byou (?:can|may) now (?:go in|enter|head in|check in)\b|\byou (?:can|may) (?:go in|enter|head in|check in)\b[^.!?\n]*\bnow\b|\bpwede na(?: po)?(?: kayong| kayo)?\s+(?:pumasok|mag-?check ?in)\b/i;
const PAY_INVITE_RE = /(arrange (the|your) booking|arrange everything|secure (your|the) dates|on our site|sa (aming|among) site|preferred dates|share (your|ang|lang)[^.?!]{0,20}dates|whenever you('re| are| feel) ready|direct bookings (carry|enjoy))/i;
export function payHoldReply(reply: string, statusLine: string, siteUrl: string): string {
  let placed = false;
  const out = reply.split('\n').map((l) => {
    if (l.includes(siteUrl) || /^\s*👉/.test(l)) return '';
    return sentencesOf(l).map((s) => PAY_CLAIM_RE.test(s) ? (placed ? '' : ((placed = true), `${statusLine} `)) : PAY_INVITE_RE.test(s) ? '' : s).join('').trim();
  }).join('\n').replace(/\n{3,}/g, '\n\n').trim();
  return out || statusLine;
}
/** SPEC-32 s1b (D-247, F15): in the chat, payment is GCash; UnionBank / InstaPay only when the guest asked for a bank or
 *  another way to pay. The 26 Sep live reply volunteered it after "how do I pay?". Never returns ''. */
const BANK_RE = /(unionbank|bank transfer|instapay|pesonet)/i;
export function dropBankUnlessAsked(reply: string, guestText: string): string {
  if (!BANK_RE.test(reply) || /(bank|transfer|instapay|pesonet|maya|other (way|option|method)s?|iba pa|lain pa)/i.test(guestText)) return reply;
  const out = reply.split('\n').map((l) => sentencesOf(l).filter((s) => !BANK_RE.test(s)).join('').trim()).join('\n').replace(/\n{3,}/g, '\n\n').trim();
  return out || reply;
}
const openClaim = (s: string) => OPEN_CLAIM_RE.test(s.replace(NOT_OPEN_RE, ''));
const availSentence = (s: string) => openClaim(s) || BOOKED_CLAIM_RE.test(s);
/** The reply tells the guest a date is open or available. */
export function claimsOpen(reply: string): boolean {
  return reply.split('\n').some((l) => sentencesOf(l).some(openClaim));
}
// 2026-12-30 (Irish: "Yes po, the unit is available for upcoming dates", booked until Jan 8): the same claim with no date in it.
// Two levels. Always: the home, the calendar or a time stands DIRECTLY before "is available", or "we have openings / slots".
// Only when the guest asked whether the home is free: also "Yes po, available po!" and "it's available".
const ADV = String.raw`(?:(?:still|currently|now|also|right|always|very much|po|pa|na|rin|din) )*`;
const OPEN_ADJ = String.raw`(?:available|avail|open|free|vacant|bakante|libre)`;
const WHEN = String.raw`(?:dates?|nights?|weekends?|weekdays?|weeks?|month|tonight|tomorrow|january|february|march|april|may|june|july|august|september|october|november|december)`;
const HOME_NOUN = String.raw`(?:unit|home|house|place|property|bahay|calendar|cascade(?: hideaway)?)`;
const HOME_IS_RE = new RegExp(String.raw`(?<!\b(?:in|inside|of|at|near|around|sa|ng) (?:the |our |ang |aming )?)\b(?:${HOME_NOUN}(?: (?:in|at|here in) (?:[a-z]+ ){0,2}(?:city|gensan|santos|conel))?|${WHEN}) ?${ADV}(?:'s|is|are|ay|will be|remains?|stays?|looks?) ${ADV}${OPEN_ADJ}\b`, 'i');
const ROOM_IS_RE = new RegExp(String.raw`\b(?:(?:the|our) (?:room|space)|it|they|we|that|this) ?${ADV}(?:'s|'re|is|are|will be|remains?) ${ADV}(?:available|avail|open|vacant|bakante|libre)\b`, 'i');
const WE_HAVE_RE = new RegExp(String.raw`\b(?:(?:we|there|you) ?${ADV}(?:do )?(?:'s|'ve|is|are|have) ${ADV}(?:(?:some|plenty of|several|a|an|a few|the|got) )*(?:availability|openings?|vacanc(?:y|ies)|slots?|(?:open|available|free) (?:dates?|nights?|slots?|weekends?))|(?:may|meron|mayroon|naa)(?:ng)? ${ADV}(?:bakante|slots?|(?:available|open) (?:${ADV}(?:kami|kita|tayo|dates?|slots?)|(?:po|pa|na)\s*$)))\b`, 'i');
const TAG_ORDER_RE = new RegExp(String.raw`\b${OPEN_ADJ} ${ADV}ang (?:\w+ )?${HOME_NOUN}\b`, 'i');
const BARE_RE = new RegExp(String.raw`^\W*(?:(?:yes|yup|opo|oo|sure|of course|good news|ma'?am|sir) ?\W*)*${ADV}(?:available|open|bakante|libre)(?! ${ADV}ang )(?=\W*$| (?:po|pa|na|kami|for|from|on|this|until|sa|today|now|to book)\b)`, 'i');
const NOT_CLAIM_AFTER_RE = /\b(?:open|available|free)\s*(?:to (?!book)|plan\b|-plan|and airy|and bright|air\b|of\b|from (?:the|our)\b|24|only\b|for up to|here\b|anytime|by request|upon|on request)/i;
const CONDITIONAL_RE = /\b(?:if|once|when|whenever|whether|as long as|provided|subject to|depend(?:s|ing)|kung|kapag|basta|check|checking|confirm|see|let us know|next available)\b/i;
const AMENITY_WORD_RE = /\b(?:wi-?fi|parking|kitchen|aircon|tv|netflix|pool|breakfast|towels?|heater|laundry|washing|check-?(?:in|out)|gcash|payment|crib|promo)\b/i;
const undatedClause = (c: string, asked: boolean): boolean => {
  if (NOT_CLAIM_AFTER_RE.test(c) || AMENITY_WORD_RE.test(c)) return false;
  const m = [HOME_IS_RE, WE_HAVE_RE, TAG_ORDER_RE, ...(asked ? [ROOM_IS_RE, BARE_RE] : [])].map((r) => r.exec(c)).find(Boolean);
  return !!m && !CONDITIONAL_RE.test(c.slice(0, m.index));
};
const undated = (s: string, asked: boolean) => { const c = s.trim().replace(/[’]/g, "'").replace(/\s+/g, ' ').replace(NOT_OPEN_RE, '').replace(/(\d)(?:st|nd|rd|th)\b/gi, '$1'); return !new RegExp(MD, 'i').test(c) && c.split(/[,;:]\s*|\s+(?:and|but|so)\s+/).some((x) => undatedClause(x, asked)); };
/** The reply says the home is free without saying when. `asked`: the guest asked that, so "yes, it's available" means the home. */
export const claimsUndated = (reply: string, asked = true): boolean => reply.split('\n').some((l) => sentencesOf(l).some((s) => undated(s, asked)));
/** Those sentences go; one that also carries another fact ("..., and the unit is available") loses only that clause. May return ''. */
export function dropUndated(reply: string, asked = true): string {
  return reply.split('\n').map((l) => sentencesOf(l).map((s) => {
    if (!undated(s, asked)) return s;
    const keep = s.trim().replace(/[.!?]+$/, '').split(/,\s+(?:and|so|but)\s+|;\s*/).filter((c) => !undated(c, asked) && c.trim().split(/\s+/).length > 3);
    return keep.length ? keep.join(', and ').replace(/^./u, (c) => c.toUpperCase()) + '. ' : '';
  }).join('').trim()).join('\n').replace(/\n{3,}/g, '\n\n').trim();
}
/** D-311.5 (golden first-avail-and-amenity-en: "Yes, Ben, Oct 21 to 23 is open..." from the model, then the flow's own "Oct 21
 *  to 23 is available, and we'd be delighted to welcome you."): when the answer already says the dates are open, the flow's
 *  availability paragraph goes and its ask stays. Only a paragraph naming a date the answer also names, so a different
 *  range is never dropped. */
export function dedupeAvailability(answer: string, flowPart: string): string {
  if (!claimsOpen(answer)) return flowPart;
  const paras = flowPart.split(/\n\s*\n/);
  const i = paras.findIndex((p) => claimsOpen(p));
  const date = i >= 0 ? new RegExp(MD, 'i').exec(paras[i])?.[0] : undefined;
  if (!date || !answer.toLowerCase().includes(date.toLowerCase()) || paras.length < 2) return flowPart;
  return paras.filter((_, k) => k !== i).join('\n\n');
}
/** Golden s75 deploy (first-avail-and-amenity-en): "...Wi-Fi during your stay from Nov 18 to 20." then the flow's "Nov 18 to 20
 *  is available". When the flow part says a range is open, the answer's passing "from/for/on/over <range>" goes, so the guest
 *  reads the dates once. Only that exact range and only after one of those words; any other mention is left alone. */
export function dropPassingRange(answer: string, flowPart: string): string {
  const range = flowPart.split(/\n\s*\n/).map((p) => /^(.{3,40}?)\s+(?:is|are)\s+(?:open|available|free)\b/i.exec(p.trim())?.[1])
    .find((r) => r && new RegExp(MD, 'i').test(r));
  if (!range) return answer;
  const esc = range.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  // Fable s76: a word must precede (never a fronted "For <range>," after a full stop or paragraph break), no newline is
  // crossed, and a range followed by a comma or "and/or/at/<digit>" stays, so the sentence never loses its subject.
  return answer.replace(new RegExp(`(?<=\\w),?[ \\t]+(?:from|for|on|over)[ \\t]+${esc}(?=[ \\t.!?]|$)(?![ \\t]+(?:and|or|at|\\d))`, 'gi'), '');
}
/** Every sentence that states availability for a date gives way to the code's line: the first is replaced, the rest are
 *  dropped (golden run 4: "Oct 7 is already reserved. However, Oct 8 and 9 are open" - Oct 8 was booked too). Never ''. */
export function setAvailability(reply: string, line: string): string {
  const code = /[.!?]$/.test(line) ? line : `${line}.`;
  if (reply.includes(code)) return reply; // golden run 8: the rewrite already carried the line, and a second swap doubled its last sentence
  let placed = false;
  const out = reply.split('\n').map((l) => {
    const ss = sentencesOf(l);
    if (!ss.some(availSentence)) return l;
    return ss.map((s) => (!availSentence(s) ? s : placed ? '' : ((placed = true), `${code} `))).join('').trim();
  }).join('\n').replace(/\n{3,}/g, '\n\n').trim();
  return out || reply;
}

const EARLY_ASK_RE = /\b(early|check[- ]?in|arriv\w*|dating|abot)\b/i;
const AM_RE = /\b(\d{1,2})(?::(\d{2}))?\s*a\.?m\b|\balas[- ]?(\d{1,2})(?::(\d{2}))?\s+(?:ng umaga|sa buntag)\b/i;
/** facts.ts: early check-in is PHP 100 per started hour before 2:00 PM (9 AM = PHP 500), or the owner's own figure. null = the guest named no morning arrival time. */
export function earlyFeeFor(guest: string): number | null {
  const m = EARLY_ASK_RE.test(guest) ? AM_RE.exec(guest) : null;
  if (!m) return null;
  const h = Number(m[1] ?? m[3]), min = Number(m[2] ?? m[4] ?? 0);
  if (h < 5 || h > 11 || min > 59) return null;
  return Math.ceil((840 - (h * 60 + min)) / 60) * EARLY_FEE_PHP;
}
const FEE_SENTENCE_RE = /\b(early|before (12 )?noon|before 2|check[- ]?in|arriv\w*)\b/i;
/** A peso figure in an early check-in sentence that contradicts the computed fee is corrected. The hourly rate itself
 *  ("PHP 100 per hour"), anything above PHP 900 (5 AM, the earliest hour counted) and the PHP 800 deposit in a sentence that names
 *  it are left alone. */
export function fixEarlyFee(reply: string, guest: string): string {
  const fee = earlyFeeFor(guest);
  if (fee === null) return reply;
  return reply.replace(/[^.!?\n]+[.!?]*/g, (s) => !FEE_SENTENCE_RE.test(s) ? s
    : s.replace(/(₱|\bPHP|\bPhp)(\s?)(\d{1,3}(?:,\d{3})+|\d+)(?![^.!?\n]{0,6}\b(?:per|an|a|\/)\s?hour)/g, (all, cur: string, sp: string, num: string) => {
      const v = Number(num.replace(/,/g, ''));
      return v % EARLY_FEE_PHP === 0 && v <= 9 * EARLY_FEE_PHP && v !== fee && !(v === SECURITY_DEPOSIT_PHP && /\bdeposit\b/i.test(s)) ? `${cur}${sp}${fee}` : all;
    }));
}

// Lloyd 2026-09-17: on a day another guest checks out, check-in stays at 2 PM and the 12 noon check-in is never offered.
// Golden run 2026-09-25 (Oct 2, a real Airbnb check-out): "You're welcome to check in from 12:00 noon that day at no extra
// cost." The prompt said "12 noon at the earliest" there, so code owns the fact now, as K18 does for the fee.
const NOON_OFFER_RE = /\b(12(:00)?\s*(noon|nn|pm)|noon|tanghali|free (early )?check[- ]?in)\b/i;
// s79 (probe 2026-10-08 13:43Z, turnover_noon_guard on "may complimentary drinking water na pong nakahanda ... pag-check in": the
// water answer became the 2:00 PM line): "complimentary" / "no extra cost" offer a check-in only beside an early word.
const FREE_EARLY_RE = /\b(complimentary|no extra (cost|charge)|walang (dagdag|bayad))\b[\s\S]*\b(early|earlier|maaga|agahan)\b|\b(early|earlier|maaga|agahan)\b[\s\S]*\b(complimentary|no extra (cost|charge)|walang (dagdag|bayad))\b/i;
const CHECKIN_WORD_RE = /\b(check[- ]?in|arriv\w*|dating|abot)\b/i;
// D-311.2 (golden s74b run 3: "Open din po ang 12:00 noon early check-in at no extra charge dahil wala pong guest na mag-che-check
// out..." slipped through): a check-out word excuses the sentence only when it names no check-in ("Check-out is at 12 noon").
const noonOffer = (s: string) => CHECKIN_WORD_RE.test(s) && (NOON_OFFER_RE.test(s) || FREE_EARLY_RE.test(s)) && !/\b2(:00)?\s*p\.?m\b/i.test(s) && !(/\bcheck[- ]?out\b/i.test(s) && !/\bcheck[- ]?in\b/i.test(s));
/** The reply offers a check-in at or before 12 noon, or a free early one. */
export function offersEarlyCheckin(reply: string): boolean {
  return reply.split('\n').some((l) => sentencesOf(l).some(noonOffer));
}
/** The code's line for a check-in on a turnover day. D-321 (Lloyd 2026-10-08, word for word; replaces D-311.2's "12:00 NN or
 *  1:00 PM", which read as a promise - Angel replay turn 14): check-in from 2:00 PM, earlier only if the unit is ready, and we
 *  message the guest. No earlier time is named. D-311.8: a Bisaya guest gets the English line. `_day` is kept for the callers. */
export const TURNOVER_CHECKIN: Record<'en' | 'tl', string> = {
  en: `Check-in is from 2:00 PM, since we're preparing the unit after our earlier guest checks out. If it's ready a little sooner, we'll gladly message you right away po.`,
  tl: `Check-in po ay from 2:00 PM, kasi inaayos pa namin ang unit after mag-check out ng naunang guest. Kung ready na po siya nang mas maaga, imemessage namin kayo agad po.`,
};
export function turnoverCheckinLine(_day: string, l3: 'en' | 'tl' | 'bis'): string {
  return TURNOVER_CHECKIN[l3 === 'tl' ? 'tl' : 'en'];
}
/** s78: the guest asks to check in early ("we would like to checkin early po", "early checkin, around 8am?"). */
export const asksEarlyCheckin = (text: string): boolean =>
  /\b(early|earlier|maaga|agahan|aga)\b/i.test(text) && /check.?in|arriv|dating|abot|pasok/i.test(text);
/** s78: a sentence about WHEN check-in happens (a time, "earliest", "ready", "maaga") - on a turnover day the fixed line replaces them all. */
const CHECKIN_TIME_RE = /\b\d{1,2}(?::\d{2})?\s*(?:a\.?m|p\.?m|nn|noon)\b|\b(?:noon|tanghali|earliest|earlier|maaga|ready|handa|prepared)\b/i;
/** s79 (golden s78-booked-turnover-tl turn 5: "...we'll gladly message you right away po. If our team finishes a little sooner,
 *  we'll gladly message you right away so you can settle in early."): the model's own "we'll message you if it's ready sooner"
 *  restates the D-321 line's second sentence, so it goes with the check-in-time sentences. */
const READY_PROMISE_RE = /\b(sooner|earlier|early|maaga|ready|finish\w*|tapos)\b[^.!?\n]*\b(message|let you know|inform|notify|update you|imemessage|i-?message|sasabihan)\b|\b(message|let you know|inform|notify|imemessage|i-?message|sasabihan)\b[^.!?\n]*\b(sooner|earlier|ready|maaga)\b/i;
const checkinTime = (s: string) => noonOffer(s) || READY_PROMISE_RE.test(s) || (CHECKIN_WORD_RE.test(s) && CHECKIN_TIME_RE.test(s) && !/\bcheck[- ]?out\b/i.test(s.replace(/\bcheck[- ]?out (?:that|nang|in the) (?:morning|umaga)\b/gi, '')));
/** Incident 2026-10-07: "so you can settle in comfortably as soon as you arrive po" implied any hour on a turnover day. Only a
 *  clause-final, lower-case one goes ("As soon as you arrive, the lock..." opens a sentence and stays). */
const ARRIVE_NOW_RE = /,?\s+(?:as soon as|the moment|right when) (?:you (?:arrive|get here)|dumating kayo|kayo dumating)(?=(?:\s+po)?\s*[.!?,])/g;
/** The turnover notice (persona.ts turnoverNotice) closes the first paragraph that calls the stay open - else the first that names
 *  the check-in day (`day` "Oct 8"; a choice acknowledgement). Nowhere to put it, or 2:00 PM already said (the D-311.2 line): unchanged. */
export function addTurnoverNotice(reply: string, day: string, notice: string): string {
  if (reply.includes(notice) || /\b2(?::00)?\s*p\.?m\b/i.test(reply)) return reply;
  const [mon, d] = day.split(' ');
  const names = new RegExp(String.raw`\b${mon}[a-z]*\.? ?${d}\b`, 'i');
  const paras = reply.replace(ARRIVE_NOW_RE, '').split(/\n\s*\n/);
  let i = paras.findIndex((p) => claimsOpen(p) && names.test(p));
  if (i < 0) i = paras.findIndex((p) => names.test(p));
  if (i < 0) return reply;
  paras[i] = `${paras[i].trimEnd()} ${notice}`;
  return paras.join('\n\n');
}
/** Every sentence about the check-in time gives way to the code's line: the first is replaced, the rest dropped (s78, Angel turn
 *  14: only the noon sentence was swapped, so the model's own "ahead of the standard 2:00 PM" sentence stayed beside the line and
 *  the message said it twice). No such sentence: the line opens the reply as its own paragraph. */
export function setTurnoverCheckin(reply: string, line: string): string {
  // D-321: the line is two sentences, so a line already in the reply is set aside whole and only the text around it is cleaned.
  const parts = reply.split(line);
  let placed = parts.length > 1;
  const clean = (t: string) => t.split('\n').map((l) => {
    const ss = sentencesOf(l);
    if (!ss.some(checkinTime)) return l;
    return ss.map((s) => (!checkinTime(s) ? s : placed ? '' : ((placed = true), `${line} `))).join('');
  }).join('\n');
  const out = parts.map(clean).join(line).split('\n').map((l) => l.replace(/ {2,}/g, ' ').trim()).join('\n').replace(/\n{3,}/g, '\n\n').trim();
  if (!placed) return out ? `${line}\n\n${out}` : line;
  return out || reply;
}
/** s78 (Angel turn 14: the early check-in paragraph printed twice): a paragraph, or a sentence of 30+ characters, said a second
 *  time in one message goes. Whitespace and case are ignored. Never returns ''. */
export function dropRepeats(reply: string): string {
  const norm = (s: string) => s.toLowerCase().replace(/\s+/g, ' ').trim();
  const paras = new Set<string>(), said = new Set<string>();
  const out = reply.split(/\n\s*\n/).map((p) => {
    const k = norm(p);
    if (!k || paras.has(k)) return '';
    paras.add(k);
    return p.split('\n').map((l) => sentencesOf(l).filter((s) => {
      const n = norm(s);
      if (n.length < 30) return true;
      if (said.has(n)) return false;
      said.add(n); return true;
    }).join('').trimEnd()).join('\n').trim();
  }).filter(Boolean).join('\n\n');
  return out || reply;
}

/** Paragraphs with a link line folded into the sentence it belongs to (linkSolo puts blank lines around the link).
 *  SPEC-39 (D-299.10): the closing signature folds into the paragraph above it the same way - it never costs a paragraph. */
export function paragraphs(reply: string): string[] {
  const out: string[] = [];
  for (const p of reply.split(/\n\s*\n/).map((x) => x.trim()).filter(Boolean)) {
    if ((/^(👉|https?:\/\/)/.test(p) || p === SIGNATURE) && out.length) out[out.length - 1] += '\n' + p; else out.push(p);
  }
  return out;
}
/** SPEC-39 3.6b: the stay card, the hold and the payment in one code-written message - the one named exception to 700. */
export const STAY_PAY_CAP = 1060; // measured worst case 948 (tl gentle, a promo line, a long name and e-mail) plus the full-name line under a partial name (at most 90); the approved wording, not padding

/** persona.ts greeting(), alone in its paragraph, every register ("Hi Ben, thank you for reaching out to Cascade Hideaway."). */
const GREET_ONLY_RE = /^(?:hi|hello)\b[^\n]{0,40}?(?:thank you for (?:reaching out to|messaging)|so glad you found|salamat sa pag-message sa) cascade hideaway\.$/i;
/** Rules a canned prompt or a live reply must satisfy. `guestText` enables the ANSWER check. `cap`: STAY_PAY_CAP for the
 *  stay-and-payment message only. */
export function lintReply(reply: string, guestText = '', opts: { firstTurn?: boolean; name?: string | null; cap?: number } = {}): Violation[] {
  const v: Violation[] = [];
  const asks = (reply.match(/\?/g) ?? []).length;
  if (asks > 2) v.push('two_asks');
  if (reply.length > (opts.cap ?? 700)) v.push('too_long');
  // Easy to consume (protocol rule 4): at most four paragraphs, none longer than ~320 characters. D-286: a 👉 link line
  // belongs to the paragraph above it - the same count golden-score uses, so D-285 measures the protocol.
  const paras = paragraphs(reply);
  // SPEC-39 3.6b: a stay card's fact lines (👤 📅 📞 💰 🏷️ 🔐 ⏳) are scanned one per line, not read as prose - like a link line.
  if (paras.length > 4 || paras.some((p) => p.replace(/\n[^\n]*https?:\/\/[^\n]*/g, '').replace(/\n(?:👤|📅|📞|💰|🏷️|🔐|⏳)[^\n]*/gu, '').length > 320)) v.push('too_dense');
  if (FORM_RE.test(reply)) v.push('form_speak');
  if (ROBOT_RE.test(reply)) v.push('robot_word');
  if (/\b[A-Z]{6,}\b/.test(reply.replace(/\b(GCASH|PHP|YES|QR|OK|DEPOSIT|FULL)\b/g, ''))) v.push('shouting');
  if (opts.firstTurn && COLD_RE.test(reply)) v.push('cold_opener');
  if (COMMAND_RE.test(reply)) v.push('command_tone');
  if (EXCLAIM_RE.test(reply)) v.push('exclaim');
  if (BOILERPLATE_RE.test(reply)) v.push('boilerplate');
  // ANSWER: a guest question must be met with an answer before the next ask - a reply that is only
  // a question back to them is the failure Lloyd saw live ("is Oct 3 to 4 available?" -> "Your mobile number po?").
  if (guestText && QUESTION_RE.test(guestText)) {
    // s73 F3: a first reply's greeting is its own paragraph (SPEC-39 3.1); the answer is the paragraph after it.
    const ps = reply.split(/\n\s*\n/).map((p) => p.trim());
    const firstPara = (ps.length > 1 && GREET_ONLY_RE.test(ps[0]) ? ps[1] : ps[0]) ?? '';
    // D-173: a disclosure answers the bot question; without this every "are you a bot?" turn logged a false no_answer.
    // Golden AFTER 2026-09-30: Bislish answers ("Naa, Ben.", "Ang Cascade kay hilom...") read as no answer.
    const answers = /\b(yes|yes po|oo|opo|naa|naay|kay|may|mayroon|meron|open|available|free|bakante|taken|booked|reserved|not open|na-?book|we have|meron|wala|it is|it's|we can|we're|we are|\bi'?m cassy\b|\bako(?: po)? si cassy\b|the (rate|nearest|nightly|unit|home)|₱|php)\b/i.test(firstPara) && !/\?\s*$/.test(firstPara.trim().split(/(?<=[.!?])\s+/)[0] ?? ''); // R2-7: the opening sentence asks back, as golden-score R1 reads it - an answer that closes on the hold question still answers
    if (!answers) v.push('no_answer');
  }
  return v;
}

/** Session 58, the persona gate: the rules beyond lintReply that every fixed guest line is held to (persona.test.ts, and
 *  guest-messages/templates.test.ts). `approved`: Lloyd's word-for-word lines keep their "!" greeting and their "po". */
const URGENCY_RE = /\b(hurry|limited|last chance|act fast|book now|don'?t miss|selling fast|while (it|they) last|only \d+ (left|nights? left))\b/i;
export function toneRules(m: string, lang: L3 = 'en', approved = false): string[] {
  const v: string[] = [];
  if (URGENCY_RE.test(m)) v.push('urgency');
  const leaves = (m.match(/🌿/gu) ?? []).length;
  if (leaves > 1 || (leaves === 1 && !m.trimEnd().endsWith('🌿'))) v.push('leaf_not_at_close');
  if (lang === 'bis' && /\b(po|opo)\b/i.test(m)) v.push('po_in_bislish');
  if (lang === 'tl' && /the two of you/i.test(m)) v.push('two_of_you_in_taglish');
  if (approved) return v;
  if (/!/.test(m.replace(/^(Hi [A-Z]\w*|Hello po|Hello)! /, ''))) v.push('exclamation'); // the approved greeting's "!" may lead
  if ((m.match(/\bpo\b/gi) ?? []).length > 2) v.push('po_over_two');
  return v;
}

// SPEC-13 / D-176: look before you book. A guest deciding on a home they have never seen wants two
// things the chat cannot give - pictures and other guests' words. The direct site has the first,
// the Airbnb listing has the second. The invitation to BOOK stays the direct site; Airbnb is offered
// to READ, which is why the label is "Guest reviews" and never "Book on Airbnb" (facts.ts: no
// steering). Review NUMBERS are never quoted in chat - they go stale.
// The Tagalog and Bisaya amenity words are the same loanwords as the English ones, so the noun list
// carries all three registers. The spec's `may .* ba` / `naa .* ba` catch-alls are deliberately NOT
// here: they matched "may available ba sa Oct 3", which is a dates question, not an amenity one.
// AMENITY_RE, SEE_RE and TRUST_RE are defined in booking.ts (start() and toneOf use them; this file imports booking.ts).
export { AMENITY_RE, SEE_RE, TRUST_RE };

/** '' when nothing should be added. `has` says which link the thread has already shown. SPEC-39 (D-300.2): the site and
 *  reviews block answers a guest who asked to SEE the home (photos, "what is it like"); a Wi-Fi or parking question is a
 *  fact, answered from FACTS with no link. A reviews or trust question gets the reviews line. */
export function lookNudge(text: string, lang: L3, has: { site: boolean; reviews: boolean }): string {
  const see = SEE_RE.test(text), trust = TRUST_RE.test(text);
  if (!see && !trust) return '';
  const reviewsLine = `⭐ Guest reviews: ${AIRBNB_URL}`;
  if (see && !has.site && !has.reviews) {
    // Golden run 2026-09-25 (R10, 733 and 775 characters): code's own lines are most of a first amenity reply, so this
    // sentence was cut from 138 characters to under 100.
    const sentence = { en: `Photos and the full amenities are on our site, and past guests' reviews are on our Airbnb listing.`,
      tl: `Nasa aming site po ang photos at full amenities, at nasa Airbnb listing namin ang reviews ng past guests.`,
      bis: `Naa sa among site ang photos ug full amenities, ug naa sa among Airbnb listing ang reviews sa past guests.` }[lang];
    return `${sentence}\n\n🏡 Amenities and photos: ${SITE_URL}\n${reviewsLine}`;
  }
  if (has.reviews) return '';
  const sentence = { en: `If you'd like to read what past guests have shared, our reviews are on our Airbnb listing.`,
    tl: `If you'd like to read what past guests have shared, nasa aming Airbnb listing po ang reviews.`,
    bis: `If you'd like to read what past guests have shared, naa sa among Airbnb listing ang reviews.` }[lang];
  return `${sentence}\n\n${reviewsLine}`;
}
