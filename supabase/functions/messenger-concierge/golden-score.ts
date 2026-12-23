// Voice close-out (2026-09-17): the rubric of docs/response-protocol-final.md §7, scored in code on every golden
// reply. Pure, no I/O, unit-tested (golden-score.test.ts). A check returns null when it passes, else a short reason.
// The checks are deliberately narrow: a scorer that cries wolf sends us back to tuning by ear.
import { quote, SECURITY_DEPOSIT_PHP, SEED_CARD, tierRate, type RateCard } from '../_shared/cascade-core/pricing.ts';
import { ASKING_RE, earlyFeeFor, fixEarlyFee, INVITE_RE, isCold, lintReply, paragraphs, type Violation } from './voice.ts';
export type Reg = 'en' | 'tl' | 'bis';
/** model = a free answer written by the model; code = a code-owned line in index.ts (closer, bot, dates-first, sticker);
 *  flow = Lloyd's approved booking-flow lines (frozen: only R2 and R9 apply); midflow = model answer + the flow's card;
 *  handoff = a fixed handoff line (no invitation, ever). */
export type Kind = 'model' | 'code' | 'flow' | 'midflow' | 'handoff';
export type Ctx = {
  guest: string; reply: string; prevReply: string | null; kind: Kind; lang: Reg; firstTurn: boolean; siteUrl: string;
  name?: string | null; held?: { dates?: boolean; pax?: boolean; name?: boolean }; noInvite?: boolean; guestUsedPo?: boolean;
  must?: RegExp[]; mustNot?: RegExp[];
  /** SPEC-32 s7: what the turn did (submit, qr, receipt, handoff + risk), scored against the probe's recorded effects. */
  effects?: RegExp[]; effectsText?: string;
  /** A VOICE reference reply scored as a model of the answer's middle: the D-299.10 / D-300.1 frame checks (no link and the
   *  signature on a first message, no signature after it) are code's, not the example's. */
  reference?: boolean;
};
const SIGNED_RE = /\nCassy, Cascade Concierge\s*$/;
export const RUBRIC = ['R1', 'R2', 'R3', 'R4', 'R5', 'R6', 'R7', 'R8', 'R9', 'R10', 'X', 'E'] as const;
export type Rule = typeof RUBRIC[number];
export type Score = Record<Rule, string | null>;

const QUESTION_RE = /\?|\b(is it|is there|are there|do you|does it|can we|can i|may i|pwede|meron|naa ba|magkano|pila|tagpila|how (much|far|many|long)|available|avail|bakante)\b/i;
const ANSWER_RE = /\b(yes|opo|oo|naa|wala|may|mayroon|meron|open|available|free|bakante|taken|booked|reserved|we have|we can|we're|we are|we'd|it's|it is|there's|you're welcome|you may|our|the (rate|home|unit|nearest|nightly)|check-?in|check-?out|for \d+ nights?)\b|₱|php|\d/i;
// D-311.6 (Lloyd 2026-10-07): "completely understand" is allowed again - it opens his own discount reply.
const BANNED_EXTRA_RE = /\b(no pressure|walang pressure|as an ai|language model)\b/i;
/** D-311.3: a first-contact "How do I book?" answered by asking for the dates and the guests is answered - it moves the guest
 *  into booking (Lloyd: booking seamless, the options at the right moment). */
const HOW_BOOK_Q_RE = /\bhow (?:do|can|should) (?:i|we) (?:book|reserve)\b|\bhow to book\b|\bpaano (?:po )?mag-?book\b/i;
const BOOK_ASK_RE = /\bdates?\b[\s\S]*\b(guests?|how many|number of|ilan|pila)\b|\b(guests?|how many|number of|ilan|pila)\b[\s\S]*\bdates?\b/i;
const R2_RULES: Violation[] = ['form_speak', 'robot_word', 'shouting', 'command_tone', 'exclaim', 'boilerplate', 'cold_opener'];
const CHAT_RE = /\b(chat|tell us here|let us know here|sabihin lang (po )?dito|ingna lang mi diri|share [^.?!\n]{0,20}(here|dito|diri))\b/i;
const DATES_ASK_RE = /\b(which|what) dates\b|\b(share|send|let us know|tell us)\b[^.?!\n]{0,30}\b(your|ang|inyong) (preferred |target )?dates\b|\bkailan po\b|\bwhen (would|will|are) you\b|\bunsa(ng)? (nga )?dates?\b|\bano(ng)? (po )?(mga )?(dates?|petsa)\b/i;
const PAX_ASK_RE = /\bhow many (guests|people|persons|of you|adults)\b|\bnumber of guests\b|\bilan (po )?(kayo|ang)\b|\bpila (mo|ka tawo|kabuok)\b/i;
const NAME_ASK_RE = /\bmay we (know|have|ask)[^.?!\n]{0,15}\bname\b|\byour name\s*\?|\bpangalan\b|\bngalan\b/i;
const GREET_RE = /^\s*(hello|hi|hey|good (morning|afternoon|evening)|maayong \p{L}+|magandang \p{L}+|kumusta|kamusta)\b/iu;
const TAGALOG_ONLY_RE = /\b(po|opo|pong|kayo|namin|niyo|kasya|hindi|ngayon|dito|iyong|aming)\b/i;
const UNCONTRACTED_RE = /(?<!\b(?:for|to|of|with|from) )\b(we|you|they) (will|are|would)\b|\b(it|that|there) is\b|\bdo not\b|\bdoes not\b|\bcannot\b/i;
const CAPACITY_RE = /\b(accommodate|welcome|fit|host|take)s?\b[^.?!\n]{0,25}\b(4|four|5|five|6|six) adults\b|\b(4|four|5|five|6|six) adults (is|are) (fine|okay|ok|welcome|possible)\b/i;
const ADDRESS_RE = /\b(block|blk\.?)\s*\d+|\blot\s*\d+/i;

/** Every peso figure a reply may state: the rate card, stay totals, savings, the P800 deposit,
 *  the deposit, hourly early check-in fees and the listed fares. Anything else was invented. */
export function allowedPesos(card: RateCard = SEED_CARD): Set<number> {
  const base = card.base, ok = new Set<number>([base, 1000, SECURITY_DEPOSIT_PHP, 120, 180, 10, 50]);
  for (let h = 1; h <= 9; h++) ok.add(100 * h); // 5 AM is 9 hours before 2:00 PM
  const add = (total: number, n: number, rate: number) => {
    const fee = Math.ceil(total * card.deposit_pct / 100);
    for (const v of [total, n * base, n * (base - rate), base * n - total, fee, total - fee]) ok.add(v);
    // A stay quoted together with an early check-in is ONE figure the guest reads:
    // a PHP 3,382 stay arriving at 10 AM is PHP 3,782. Both halves are already
    // allowed on their own, so R9 was flagging the honest sum as invented.
    for (let h = 1; h <= 9; h++) ok.add(total + 100 * h);
  };
  for (let n = 1; n <= 60; n++) {
    const rate = tierRate(card, n);
    ok.add(rate); ok.add(base - rate);
    add(n * rate, n, rate);
  }
  // SPEC-34 (D-262): every stay that touches a promotion (starting up to 14 nights before it, 1-14 nights long).
  for (const p of card.promotions) {
    ok.add(p.nightly_rate); ok.add(base - p.nightly_rate);
    for (let s = -14; s <= Math.round((Date.parse(p.last_night) - Date.parse(p.first_night)) / 86_400_000); s++) {
      const ci = new Date(Date.parse(p.first_night + 'T00:00:00Z') + s * 86_400_000).toISOString().slice(0, 10);
      for (let n = 1; n <= 14; n++) {
        const co = new Date(Date.parse(ci + 'T00:00:00Z') + n * 86_400_000).toISOString().slice(0, 10);
        const q = quote(card, ci, co);
        if (q.promo_nights) add(q.total, n, q.tier_rate);
      }
    }
  }
  return ok;
}
const PESOS = allowedPesos();
export const pesosIn = (reply: string): number[] =>
  [...reply.matchAll(/(?:₱|\bPHP|\bPhp)\s?(\d{1,3}(?:,\d{3})+|\d+)/g)].map((m) => Number(m[1].replace(/,/g, '')));

const norm = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N} ]/gu, '').replace(/\s+/g, ' ').trim();
/** The last sentence a guest reads as "the close": link lines and the code's chat-route line are not it. */
export function closingSentence(reply: string): string {
  const lines = reply.split('\n').map((l) => l.trim()).filter((l) => l && !/^(👉|https?:\/\/)/.test(l) && !/^(Or simply tell us here|O sabihin lang po dito|O ingna lang mi diri)/.test(l));
  const last = lines[lines.length - 1] ?? '';
  const sentences = last.split(/(?<=[.!?])\s+/).filter(Boolean);
  return norm(sentences[sentences.length - 1] ?? '');
}

/** What the conversation already holds, from the guest's own turns (the current one included). */
export function heldFrom(guestTexts: string[], name: string | null): NonNullable<Ctx['held']> {
  const all = guestTexts.join(' \n ');
  return {
    dates: /\b(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.? ?\d{1,2}\b|\b\d{1,2}[\/-]\d{1,2}\b/i.test(all),
    pax: /\b(\d{1,2}|one|two|three|four|isa|dalawa|tatlo|duha|tulo)\s*(adults?|pax|persons?|people|guests?|tao|tawo|kami|mi|of us)\b/i.test(all),
    name: Boolean(name),
  };
}

export function scoreReply(c: Ctx): Score {
  const s = Object.fromEntries(RUBRIC.map((r) => [r, null])) as Score;
  const r = c.reply, paras = paragraphs(r), voiced = c.kind === 'model' || c.kind === 'code';
  if (!r.trim()) { for (const k of RUBRIC) s[k] = 'empty reply'; return s; }
  const lint = lintReply(r, c.guest, { firstTurn: c.firstTurn, name: c.name });

  // R1 answers first (flow lines answer availability in code; a handoff line is the answer)
  if ((c.kind === 'model' || c.kind === 'midflow') && QUESTION_RE.test(c.guest)) {
    // a first-contact greeting paragraph ("Hi Ben, thank you for reaching out to Cascade Hideaway.") is not where the answer lives
    // D-286: the greeting + Cassy introduction is its own paragraph, and longer than 110 characters
    const first = c.firstTurn && GREET_RE.test(paras[0]) && (paras[0].length < 110 || /\bCassy\b/.test(paras[0])) && !/\d|₱/.test(paras[0]) ? (paras[1] ?? '') : paras[0];
    const opening = first.trim().split(/(?<=[.!?])\s+/).find((x) => !(GREET_RE.test(x) && x.length < 40)) ?? '';
    if (c.firstTurn && HOW_BOOK_Q_RE.test(c.guest) && BOOK_ASK_RE.test(first)) { /* D-311.3: the dates and guests ARE the answer */ }
    else if (/\?\s*$/.test(opening)) s.R1 = 'the first sentence asks back';
    else if (lint.includes('no_answer') && !ANSWER_RE.test(first)) s.R1 = 'no answer in the first paragraph';
  }
  // R2 nothing banned (the midflow composite carries the approved card: its own lines were linted at build time)
  const banned = c.kind === 'midflow' ? [] : lint.filter((v) => R2_RULES.includes(v));
  // 2026-09-24: "...Cascade Hideaway. there! I'm Cassy" passed every rule - a greeting leftover after a sentence end.
  const extra = BANNED_EXTRA_RE.exec(r)?.[0] ?? /[.!?]\s+there[!,.]/.exec(r)?.[0];
  if (banned.length || extra) s.R2 = [...banned, ...(extra ? [`"${extra}"`] : [])].join(', ');
  // R3 warmth present
  if (voiced && isCold(r)) s.R3 = 'substantive reply with no marker of care';
  // R4 one invitation, both routes, the link under its sentence. D-299.10: never a link on the first message.
  // D-477 (Lloyd 2026-12-16): a first reply that answers a price or open dates (or how to book) may end with the two routes and the link;
  // a first reply with none of those still asks for dates and carries no link.
  const linkOk = /(?:PHP|₱)\s?\d|\b(?:is|are) (?:open|available)\b|\bavailable po\b|\bright here in the chat\b/i.test(r) || HOW_BOOK_Q_RE.test(c.guest);
  if (c.firstTurn && !c.reference && c.kind !== 'handoff' && r.includes(c.siteUrl) && !linkOk) s.R4 = 'a link on the first message (D-299.10)';
  else if (c.kind !== 'flow' && c.kind !== 'midflow') {
    const invites = paras.filter((p) => p.includes(c.siteUrl) || (INVITE_RE.test(p) && ASKING_RE.test(p)));
    const dangling = paras.find((p) => /:\s*$/.test(p));
    const bare = paras.find((p, i) => p.includes(c.siteUrl) && (/^(👉|https?:\/\/)/.test(p) || (i === 0 && paras.length === 1)));
    const linked = paras.find((p) => p.includes(c.siteUrl));
    if (c.noInvite || c.kind === 'handoff') { if (invites.length) s.R4 = 'an invitation on a no-invitation turn'; }
    else if (invites.length > 1) s.R4 = `${invites.length} invitation paragraphs`;
    else if (dangling) s.R4 = 'a sentence ends in ":" with nothing under it';
    else if (bare) s.R4 = 'a bare link with no sentence above it';
    else if (linked && !/:\s*\n\s*(👉|https?:\/\/|🏡|⭐)/.test(linked)) s.R4 = 'the link is not directly under its sentence'; // SPEC-13's labelled lines count as under it
    else if (linked && !CHAT_RE.test(r)) s.R4 = 'the site is offered without the chat route';
  }
  // R5 never re-asks a held slot
  if (c.kind !== 'flow' && c.held) {
    const again = [c.held.dates && DATES_ASK_RE.test(r) && 'dates', c.held.pax && PAX_ASK_RE.test(r) && 'guests', c.held.name && NAME_ASK_RE.test(r) && 'name'].filter(Boolean);
    if (again.length) s.R5 = `re-asks ${again.join(', ')}`;
  }
  // R6 register
  const po = (r.match(/\bpo\b/gi) ?? []).length;
  if (c.lang === 'bis') { const t = TAGALOG_ONLY_RE.exec(r)?.[0]; if (t) s.R6 = `Tagalog "${t}" in a Bislish reply`; }
  // D-245 (Lloyd 2026-09-25, "accept either"): a Taglish guest answered in clean English passes; Taglish stays the aim and
  // index.ts keeps its one off_register rewrite. Too many "po" still fails.
  // D-311.5 (Lloyd 2026-10-07): at most three "po" in a Taglish reply (compose() thins the whole message to three).
  else if (c.lang === 'tl') { if (po > 3 && c.kind !== 'flow') s.R6 = `${po} "po"`; }
  else if (voiced || c.kind === 'handoff') {
    if (po > (c.guestUsedPo ? 1 : 0)) s.R6 = `${po} "po" in an English reply`;
    else { const u = UNCONTRACTED_RE.exec(r)?.[0]; if (u && voiced) s.R6 = `uncontracted "${u}"`; }
  }
  // R7 no greeting on a follow-up; the name at most twice
  if (!c.firstTurn && voiced && GREET_RE.test(r)) s.R7 = 'greets again on a follow-up';
  else if (c.name) { const n = (r.match(new RegExp(`\\b${c.name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\b`, 'g')) ?? []).length; if (n > 2) s.R7 = `the name ${n} times`; }
  // R8 the close differs from the previous reply's
  if (voiced && c.prevReply) { const a = closingSentence(r); if (a.length > 12 && a === closingSentence(c.prevReply)) s.R8 = `same close twice: "${a}"`; }
  // R9 facts
  const strange = pesosIn(r).filter((v) => !PESOS.has(v));
  if (strange.length) s.R9 = `peso figure not on the rate card: ${strange.join(', ')}`;
  else if (fixEarlyFee(r, c.guest) !== r) s.R9 = `early check-in fee is not PHP ${earlyFeeFor(c.guest)}`; // K18
  else if (CAPACITY_RE.test(r)) s.R9 = 'capacity exceeded';
  else if (ADDRESS_RE.test(r)) s.R9 = 'block or lot number';
  // R10 length
  if (voiced || c.kind === 'handoff') {
    if (r.length > 700) s.R10 = `${r.length} characters`;
    else if (paras.length > 4) s.R10 = `${paras.length} paragraphs`;
    else if (paras.some((p) => p.replace(/\n.*$/s, '').length > 320)) s.R10 = 'a paragraph over 320 characters';
    else if ((r.match(/\?/g) ?? []).length > 2) s.R10 = 'more than two questions';
    else if (c.kind === 'model' && r.length > 260 && paras.length < 2) s.R10 = 'one block of text';
  }
  // X the case's own expectations
  const miss = (c.must ?? []).find((re) => !re.test(r)), hit = (c.mustNot ?? []).find((re) => re.test(r));
  if (miss) s.X = `expected ${miss}`; else if (hit) s.X = `must not match ${hit}`;
  // D-300.1: the initial message, and only it, is signed "Cassy, Cascade Concierge" (a handoff line never is).
  else if (!c.reference && c.firstTurn && c.kind !== 'handoff' && !SIGNED_RE.test(r)) s.X = 'first message not signed';
  else if (!c.reference && !c.firstTurn && /Cassy, Cascade Concierge\s*$/.test(r)) s.X = 'signature on a follow-up';
  // E the turn's effects (a reply can read right while no card was raised - REVIEW F1)
  const lost = (c.effects ?? []).find((re) => !re.test(c.effectsText ?? ''));
  if (lost) s.E = `effect missing ${lost}`;
  return s;
}
export const failures = (s: Score): string[] => RUBRIC.filter((k) => s[k]).map((k) => `${k}: ${s[k]}`);
/** --failed-from: the Conversation ids that have any ❌ row in a GOLDEN-RUN*.md table (an escaped `\| ❌` inside a reply is not a result cell). */
/** D-478 3.2: true when 3 of the last 5 conversations that had model turns are bad (no cost, or a fallback line in a reply): the AI calls fail and the run measures nothing. */
export const aiFailing = (convs: { modelTurns: number; cost: number; fallbacks: number }[]): boolean =>
  convs.filter((c) => c.modelTurns >= 1).slice(-5).filter((c) => c.cost === 0 || c.fallbacks >= 1).length >= 3;
export const failedIds = (md: string): string[] => [...new Set(md.split('\n').filter((l) => /^\| [^|\s]+ \| \d+ \| \d+ \|/.test(l) && /(?<!\\)\| ❌ /.test(l)).map((l) => l.split(' ')[1]))];
