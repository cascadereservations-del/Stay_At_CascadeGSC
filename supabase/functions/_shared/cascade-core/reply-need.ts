// reply-need (Cassy inbox, 2026-11-30): the ONE rule for "does this chat need a reply?". Pure: no I/O, no clock, no model. This is the only copy:
// the Messenger concierge (host hold), the telegram-cassy draft, staff-inbox-recent and guest-reply-draft all call it. Contract:
// docs/cassy-inbox-20261130/PLAN.md "Revision 2" (Fable H1, H5).
//
// A turn is `{id, from: 'guest' | 'host', text, at}`; the caller maps our own bot lines to 'host'. Order of the checks:
//   1. an open hand-off outranks everything (a bot line is not the person the guest is waiting for)  -> urgent / reply, reason open_handoff
//   2. the last turn is ours, or `lastHostAt` is not older than the newest guest turn                 -> none, host_last
//   3. every line of the newest guest run is tested ON ITS OWN:
//        wait / sige / later only (with thanks, emoji, stickers)  -> none, will_write_again
//        thanks / ok / welcome / emoji / sticker only             -> ack  (thanks, or sticker when all are stickers)
//        any attachment marker ([photo] [voice] [file])           -> reply, attachment (urgent when a text line is a risk)
//        anything else                                            -> reply, question (urgent, reason risk, when the risk classifier says so)
//   `open` = the ids of the guest turns still waiting for an answer (every turn of the run that is not a pure closer).
import { classify } from '../../messenger-concierge/policy.ts';

export type Need = 'none' | 'ack' | 'reply' | 'urgent';
export type InTurn = { id: string; from: 'guest' | 'host'; text: string; at: string };
export type NeedReason = 'host_last' | 'will_write_again' | 'thanks' | 'sticker' | 'open_handoff' | 'question' | 'attachment' | 'risk';
export type NeedOpts = { lastHostAt?: string | null; openHandoffs?: number; hasBooking?: boolean };
export type NeedOut = { need: Need; reason: NeedReason; open: string[] };
export type LineKind = 'thanks' | 'closer' | 'wait' | 'emoji' | 'sticker' | 'attachment' | 'text';

// The two closer patterns the concierge used (index.ts THANKS_RE / CLOSER_ONLY_RE) moved here unchanged; the new words are in THANKS_WORD below.
const THANKS_STRICT = /^\s*(ok(ay)?|sige|noted|got it|great|nice)?( po)?[,.! ]*(thank(s| you)( so much| very much)?|salamat( po)?( ulit)?|maraming salamat( po)?|ty|tysm)[,.! ]*(po|talaga)?(?:,?\s*(?:and\s+)?(?:god bless|ingat|take care|good ?night)(?: po)?)?[,.! ]*$/i;
const CLOSER_STRICT = /^\s*(?:(?:ok(?:ay)?|sige|noted|got it|alright|copy|bye|good ?bye|ingat|see you|talk (?:to you )?later|ttyl|good night|goodnight|(?:you'?re |your |ur )?(?:most )?welcome(?: (?:te|ate|day|dong|ma'?am|maam|sir|kaayo))?(?:[,.! ]+(?:ya|yah|yeah))?)(?: po)?(?: na)?[,.! ]*){1,3}$/i;
// The loose fallback accepts a thanks line only when NOTHING is left after the thanks words, closer words, punctuation and emoji are stripped, or what is left is one of
// these short courtesy phrases. "thanks, wala pang tubig" / "thank you, the aircon is not working" leave words behind, so they are text (a reply, a risk check).
const LOOSE_ALLOW = /\b(?:we made it|we arrived safely|balik po kami|babalik po kami|ingat|god bless|safe na kami)\b/gi;
const LOOSE_FILLER = /\b(?:ok(?:ay)?|sige|noted|got it|great|nice|alright|copy|bye|good ?bye|good ?night|goodnight|take care|welcome|po|na|talaga|so much|very much|a lot|ulit|again|and|you|kaayo|gyud|jud|te|ate|sir|ma.?am)\b/gi;
const THANKS_WORD = /\b(?:thank(?:s| you| u| yo)|thx|tnx|tysm|ty|salamat|maraming salamat|daghang salamat|salamat kaayo)\b/i;
// A line that thanks but also asks, sends or wants something is NOT a closer ("thanks, is there parking?", "thank you, will send IDs").
const THANKS_WORD_G = new RegExp(THANKS_WORD.source, 'gi');
const NOT_A_CLOSER = /\b(?:please|pls|plz|pwede|puede|paki|can|could|would|need|want|ask|how|what|when|where|which|who|why|is there|are there|do you|does|magkano|ilan|asa|unsa|naa|unsay|kanus-?a|saan|kailan|paano|bakit|available|send|sending|sent|ids?|pin|wi-?fi|password|code|extend|late|early|reserve|reservation|fee|price|rate|ba)\b/i;
const WAIT = /^(?:(?:ok(?:ay)?|sige|sure|yes|opo|po)\b[,. ]*)*(?:wait|hold on|hang on|later|mamaya|saglit|sandali|one (?:moment|sec(?:ond)?|min(?:ute)?)|just a (?:moment|sec|minute)|give me a (?:moment|sec|minute)|will (?:let you know|message (?:you )?(?:again|later)|get back to you|update you|reply (?:later|again))|balikan (?:ko|ka|namin))(?:\s+(?:lang|po|lng|ha|ya|kayo|ako|muna|na))*[.!, ]*$/i;
const BARE_SIGE = /^sige(?: po)?[.! ]*$/i;
const MARKER = /^\[(photo|voice|sticker|file|attachment)\]$/i;
const EMOJI_G = /[\p{Extended_Pictographic}\p{Emoji_Modifier}‍️⃣]/gu;
const EMOTICON = /^(?:[:;=]-?[)(dDpP3]|<3|\^_?\^|[.!,\s])+$/;

const looseThanks = (n: string): boolean => {
  const rest = n.replace(THANKS_WORD_G, ' ').replace(LOOSE_ALLOW, ' ').replace(LOOSE_FILLER, ' ').replace(/[^\p{L}\p{N}]+/gu, '');
  return rest === '';
};

/** One line of a guest turn. */
export function lineKind(line: string): LineKind | null {
  const t = line.trim();
  if (!t) return null;
  const m = MARKER.exec(t);
  if (m) return m[1].toLowerCase() === 'sticker' ? 'sticker' : 'attachment'; // [attachment] = an old row: treated as an attachment
  const bare = t.replace(EMOJI_G, ' ').replace(/\s+/g, ' ').trim();
  if (!bare || EMOTICON.test(bare)) return 'emoji';
  const n = bare.toLowerCase();
  if (WAIT.test(n) || BARE_SIGE.test(n)) return 'wait';
  if (THANKS_STRICT.test(n)) return 'thanks';
  if (CLOSER_STRICT.test(n)) return 'closer';
  if (THANKS_WORD.test(n) && !/[?]/.test(n) && !/\d/.test(n) && n.split(' ').length <= 14 && !NOT_A_CLOSER.test(n) && looseThanks(n)) return 'thanks';
  return 'text';
}

/** The kinds of every non-blank line of a text. */
export function lineKinds(text: string): LineKind[] {
  return String(text ?? '').split(/\r?\n/).map(lineKind).filter((k): k is LineKind => k !== null);
}

/** The concierge's closer test: byte-for-byte the two patterns it used before the inbox work (b5ef5bc THANKS_RE / CLOSER_ONLY_RE), tested on the whole text. STRICT only: the loose
 *  thanks fallback and the wait / emoji kinds never make the bot send a closing line. 'thanks' when a thanks pattern matches, 'closer' for ok / sige / welcome / bye only. */
export function closerKind(text: string): 'thanks' | 'closer' | null {
  const t = String(text ?? '');
  if (THANKS_STRICT.test(t)) return 'thanks';
  return CLOSER_STRICT.test(t) ? 'closer' : null;
}

const ts = (s: string) => { const n = Date.parse(s); return Number.isFinite(n) ? n : null; };

/** The guest turns after the last host turn, oldest first. */
export function newestGuestRun(turns: InTurn[]): InTurn[] {
  let i = turns.length - 1;
  while (i >= 0 && turns[i].from !== 'guest') i--;
  if (i < 0) return [];
  let j = i;
  while (j > 0 && turns[j - 1].from === 'guest') j--;
  return turns.slice(j, i + 1);
}

export function replyNeed(turns: InTurn[], o: NeedOpts = {}): NeedOut {
  const fullRun = newestGuestRun(turns);
  const hostAt = o.lastHostAt ? ts(o.lastHostAt) : null;
  // A host reply that left no turn (a Page-inbox reply: last_host_at) answers every guest turn at or before it; only later turns still wait.
  const run = hostAt === null ? fullRun : fullRun.filter((t) => { const a = ts(t.at); return a === null || a > hostAt; });
  const riskOf = (r: InTurn[]) => classify(r.map((t) => t.text).join('\n'), { hasBooking: !!o.hasBooking });
  if ((o.openHandoffs ?? 0) > 0) return { need: riskOf(fullRun) !== 'routine' ? 'urgent' : 'reply', reason: 'open_handoff', open: fullRun.map((t) => t.id) };
  if (!turns.length || turns[turns.length - 1].from === 'host' || !fullRun.length || !run.length) return { need: 'none', reason: 'host_last', open: [] };
  const risk = () => riskOf(run);

  const kinds = run.map((t) => lineKinds(t.text));
  const flat = kinds.flat();
  const textual = (ks: LineKind[]) => ks.some((k) => k === 'text' || k === 'attachment');
  const open = run.filter((_, i) => textual(kinds[i])).map((t) => t.id);
  // Whatever the lines look like, a non-routine risk in the run is never an ack or a "will write again" (a thanks that carries a complaint).
  const risky = () => flat.length > 0 && risk() !== 'routine';
  const nonBlank = run.filter((t) => t.text.trim()).map((t) => t.id);
  if (!flat.length) return { need: 'ack', reason: 'thanks', open: [] }; // blank turns only
  if (flat.includes('attachment')) return { need: risk() !== 'routine' ? 'urgent' : 'reply', reason: risk() !== 'routine' ? 'risk' : 'attachment', open };
  if (flat.includes('text')) return { need: risk() !== 'routine' ? 'urgent' : 'reply', reason: risk() !== 'routine' ? 'risk' : 'question', open };
  if (risky()) return { need: 'urgent', reason: 'risk', open: nonBlank };
  if (flat.includes('wait')) return { need: 'none', reason: 'will_write_again', open: [] };
  return { need: 'ack', reason: flat.every((k) => k === 'sticker') ? 'sticker' : 'thanks', open: [] };
}

/** The marker stored in a thread for a guest turn that carries no text. Distinct kinds, so a sticker is no ID photo (old rows say [attachment]: lineKind reads that as an attachment). */
export function attachmentMarker(attachments: unknown): '[photo]' | '[voice]' | '[sticker]' | '[file]' | '[attachment]' {
  // deno-lint-ignore no-explicit-any
  const list = (Array.isArray(attachments) ? attachments : []) as any[];
  if (!list.length) return '[attachment]';
  if (list.some((a) => a?.payload?.sticker_id)) return '[sticker]';
  if (list.some((a) => a?.type === 'audio')) return '[voice]';
  if (list.some((a) => a?.type === 'image')) return '[photo]';
  return '[file]';
}
