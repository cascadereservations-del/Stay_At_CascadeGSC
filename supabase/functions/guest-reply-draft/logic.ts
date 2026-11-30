// guest-reply-draft (s76): the admin dashboard and the staff app send a guest's message (text or a chat screenshot) and get Cassy's
// draft replies back. Drafting is telegram-cassy/draft.ts, not a copy: the wiring below is telegram-cassy's draft() for a screenshot
// (transcribeChat -> splitThread -> draftGuestReply with the thread behind it) and for pasted text. Nothing is ever sent to a guest.
// Cassy inbox (2026-11-30): a thread can be named by `thread_key` (opaque, from staff-inbox-recent): the turns then come from the caller's own five-recent
// read, never from the request body, and the draft answers only the turns still waiting. `psid` (full access only) names any Messenger thread.
// Owner Airbnb tab (3.4.68): for full access an 'a:<reservation uuid>' key names any stored Airbnb stay (inbox-airbnb-owner.ts), still never from the request body.
// s82: every active staff role may draft; owner/admin get the full draft (booking context, rates), everyone else a context-free one (R_draft.ts). All I/O comes in through Deps so the rules are tested without a network.
import { bearerToken, StaffAuthError } from '../_shared/staff-auth.ts';
import { draftPlatform, splitThread, type Line, type Platform, type Transcript } from '../telegram-cassy/draft.ts';
import { replyNeed, type Need, type NeedReason } from '../_shared/cascade-core/reply-need.ts';
import type { Access, DraftOut, Option } from './R_draft.ts';
import type { ReadResult } from './R_transcribe.ts';

export const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
export const MAX_TEXT = 4000;
export const MAX_IMAGE_BYTES = 4_000_000;
const MAX_B64 = Math.ceil(MAX_IMAGE_BYTES / 3) * 4; // longest base64 string whose decoded size can still fit
const MIMES = ['image/jpeg', 'image/png', 'image/webp'];

export interface Deps {
  /** The caller's session -> an active staff member (`access` absent = 'limited', fail closed), or the HTTP status to refuse with. */
  authenticate(token: string): Promise<{ ok: true; access?: Access } | { ok: false; status: number; error: string }>;
  /** { header, options } (R_draft.draftOptions). `guestId` (full access only) is the guest of the thread's own booking: the only source of booking context. */
  draft(guestText: string, guestName: string | null, thread: { before?: Line[]; platform?: Platform; guestId?: string | null; threadMode?: boolean }, access: Access): Promise<DraftOut>;
  /** The turns of one thread. Limited access: only a row of the caller's own five-recent read, and only when the caller holds read_guest_inbox_limited; null = not allowed
   *  (also: unknown key, or the read failed). Full access: the same read, any Messenger thread by psid, or any stored Airbnb stay by its 'a:' key (that read throws
   *  when it fails). Absent = every thread request is refused. */
  readThread?(a: { token: string; key?: string; psid?: string; access: Access }): Promise<ThreadRead | null>;
  /** log_cassy_draft_v1 with the caller's own token. A failure never breaks the draft. */
  logDraft?(a: { token: string; channel: string; need: string; label: string; waitSeconds: number | null }): Promise<void>;
  /** The screenshot reader. pass 2 = the stronger prompt; `malformed` = the model's JSON could not be read. */
  transcribe(bytes: Uint8Array, mime: string, pass?: 1 | 2): Promise<ReadResult>;
  now(): number;
  log(line: string): void;
  logError(line: string): void;
}

export type ThreadTurn = { id: string; from: 'guest' | 'host'; text: string; at: string };
export type ThreadRead = { channel: 'messenger' | 'guide' | 'airbnb'; first_name: string | null; turns: ThreadTurn[]; open: string[]; need: Need; reason: NeedReason; guest_id?: string | null; last_at: string | null };
const MAX_ANSWER_IDS = 8;

export function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
}
/** The header card is written for Telegram: the apps have no long-press and no "cassy reply" command, so those lines and phrases go. */
export function appHeader(header: string): string {
  return header.split('\n').filter((l) => !/\bcassy (?:reply|draft)\b/i.test(l)).join('\n')
    .replace(/\s*Long-press an option to copy it\.?/i, '').trim();
}
const fail = (error: string, status: number) => json({ ok: false, error }, status);

function decodeBase64(b64: string): Uint8Array | null {
  try {
    const bin = atob(b64);
    return Uint8Array.from(bin, (c) => c.charCodeAt(0));
  } catch { return null; }
}

const hasGuest = (t: Transcript) => t.messages.some((m) => m.from === 'guest' && m.text.trim());
const NOTE_HOST_LAST = "The last message in the screenshot is yours; this answers the guest's last message.";

/** One read, one retry when the model's JSON was unreadable, then ONE stronger second pass when there is still no guest message. */
async function readScreenshot(deps: Deps, bytes: Uint8Array, mime: string): Promise<ReadResult> {
  let t = await deps.transcribe(bytes, mime, 1);
  if (t.malformed) t = await deps.transcribe(bytes, mime, 1);
  if (!hasGuest(t)) { const t2 = await deps.transcribe(bytes, mime, 2).catch(() => t); if (hasGuest(t2)) t = t2; }
  return t;
}

export async function handleGuestReplyDraft(req: Request, deps: Deps): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (req.method !== 'POST') return fail('method_not_allowed', 405);

  let token: string;
  try { token = bearerToken(req); } catch (e) {
    if (e instanceof StaffAuthError) return fail(e.code, e.status);
    throw e;
  }
  const who = await deps.authenticate(token);
  if (!who.ok) return fail(who.error, who.status);
  const access: Access = who.access === 'full' ? 'full' : 'limited';

  const t0 = deps.now();
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return fail('bad_json', 400); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) return fail('bad_json', 400);

  const key = typeof body.thread_key === 'string' ? body.thread_key.trim() : '', psid = typeof body.psid === 'string' ? body.psid.trim() : '';
  if ((body.thread_key != null && (typeof body.thread_key !== 'string' || !key || key.length > 80)) || (body.psid != null && (typeof body.psid !== 'string' || !psid || psid.length > 200))) return fail('bad_json', 400);
  let answerIds: string[] | null = null;
  if (body.answer_ids != null) {
    if (!Array.isArray(body.answer_ids) || body.answer_ids.length > MAX_ANSWER_IDS || body.answer_ids.some((x) => typeof x !== 'string' || !x || x.length > 80)) return fail('bad_json', 400);
    answerIds = body.answer_ids as string[];
  }
  const threadMode = !!(key || psid); // a key or psid names the thread: text and image are not needed and, with a key, are ignored
  const hasText = !threadMode && body.text != null, hasImage = !threadMode && body.image != null;
  if (hasText && hasImage) return fail('both', 400);
  if (!threadMode && !hasText && !hasImage) return fail('empty', 400);
  if (body.platform != null && body.platform !== 'messenger' && body.platform !== 'airbnb') return fail('bad_json', 400);
  if (body.guest_name != null && typeof body.guest_name !== 'string') return fail('bad_json', 400);
  const label = body.platform as Platform | undefined;
  const nameIn = typeof body.guest_name === 'string' ? body.guest_name.trim().slice(0, 80) || null : null;

  let text = '';
  let bytes: Uint8Array | null = null, mime = '';
  if (hasText) {
    if (typeof body.text !== 'string') return fail('bad_json', 400);
    text = body.text.trim();
    // A bare "airbnb:" marker carries no guest message either.
    if (!draftPlatform(text, label).text.trim()) return fail('empty', 400);
    if (text.length > MAX_TEXT) return fail('too_long', 400);
  } else if (hasImage) {
    const im = body.image as Record<string, unknown>;
    if (typeof im !== 'object' || Array.isArray(im) || typeof im.base64 !== 'string' || typeof im.mime !== 'string' || !MIMES.includes(im.mime)) return fail('bad_image', 400);
    // A data: URL prefix and any whitespace are what a browser FileReader hands over; neither counts toward the size or the decode.
    const raw = im.base64.replace(/^\s*data:[^;,]*;base64,/i, '').replace(/\s+/g, '');
    if (raw.length > MAX_B64) return fail('image_too_large', 413);
    bytes = decodeBase64(raw);
    if (!bytes || !bytes.length) return fail('bad_image', 400);
    if (bytes.length > MAX_IMAGE_BYTES) return fail('image_too_large', 413);
    mime = im.mime;
  }

  const input = threadMode ? 'thread' : hasText ? 'text' : 'image';
  const role = access === 'full' ? 'owner_or_admin' : 'staff_limited';
  try {
    let guestText = text, guestName = nameIn; // no "guest: Name" caption parsing: the page sends guest_name
    let thread: { before?: Line[]; platform?: Platform; guestId?: string | null; threadMode?: boolean } = label ? { platform: label } : {};
    let hostLast = false;
    let need: Need = 'reply', waitSeconds: number | null = null;
    let answers: string[] = [], threadKey: string | null = null, channel: string | null = null, threadReason: NeedReason | null = null;
    if (threadMode) {
      // Limited access can only name a thread of its own five-recent read; a psid is full access only.
      if (psid && access !== 'full') return fail('thread_not_allowed', 403);
      const read = deps.readThread ? await deps.readThread({ token, key: key || undefined, psid: psid || undefined, access }) : null;
      if (!read) return fail('thread_not_allowed', 403);
      threadKey = key || null; channel = read.channel; need = read.need; threadReason = read.reason;
      const guests = read.turns.filter((t) => t.from === 'guest' && t.text.trim());
      if (answerIds && !answerIds.every((id) => guests.some((t) => t.id === id))) return fail('bad_answer_ids', 400);
      const forced = !!answerIds && answerIds.length > 0;
      if ((need === 'none' || need === 'ack') && !forced) {
        // Nothing is waiting for a reply (or only a thank-you): no model call and no options. "Draft anyway" sends answer_ids.
        deps.log(JSON.stringify({ fn: 'guest_reply_draft', role, input, platform: channel, replies: 0, ms: deps.now() - t0 }));
        return json({ ok: true, thread_key: threadKey, guest_name: read.first_name, platform: channel, need, reason: threadReason, already_answered: need === 'none', answers: [], guest_text: '', header: '', replies: [], options: [] });
      }
      let ids = forced ? answerIds! : read.open;
      if (!ids.length) { // nothing flagged open (e.g. a forced draft on an old thread): answer the guest turns after the last host turn
        const lastHost = read.turns.map((t) => t.from).lastIndexOf('host');
        ids = read.turns.slice(lastHost + 1).filter((t) => t.from === 'guest' && t.text.trim()).map((t) => t.id);
      }
      const picked = read.turns.filter((t) => ids.includes(t.id) && t.from === 'guest' && t.text.trim());
      if (!picked.length) return fail('no_guest_message', 422);
      answers = picked.map((t) => t.id);
      guestText = picked.map((t) => t.text).join('\n');
      guestName = nameIn ?? read.first_name;
      thread = { before: read.turns.filter((t) => !answers.includes(t.id) && t.text.trim()).map((t) => ({ from: t.from, text: t.text })), platform: label ?? (read.channel === 'messenger' ? 'messenger' : 'airbnb'), threadMode: true, ...(access === 'full' && read.guest_id ? { guestId: read.guest_id } : {}) };
      const at = Date.parse(read.last_at ?? '');
      waitSeconds = Number.isFinite(at) ? Math.max(0, Math.round((deps.now() - at) / 1000)) : null;
    } else if (bytes) {
      // D-269: the whole visible thread, so the draft answers the newest guest messages with the conversation behind them.
      const t = await readScreenshot(deps, bytes, mime);
      const s = splitThread(t.messages, { answerLast: true }); // the host spoke last: answer the guest's last message, and say so
      hostLast = s.hostLast;
      if (!s.latest) return fail('no_guest_message', 422);
      need = s.need; guestText = s.latest; guestName = nameIn ?? t.guest_name; thread = { before: s.before, platform: label ?? t.platform };
    } else {
      need = replyNeed([{ id: 'p', from: 'guest', text: draftPlatform(text, label).text, at: '' }]).need;
    }
    const src = draftPlatform(guestText, thread.platform);
    if (!src.text.trim()) return fail(bytes ? 'no_guest_message' : 'empty', bytes ? 422 : 400);
    const out = await deps.draft(guestText, guestName, thread, access);
    const header = out?.header;
    const options: Option[] = (out?.options ?? []).filter((o) => o && typeof o.text === 'string' && o.text.trim()).slice(0, 3);
    if (typeof header !== 'string' || !options.length) throw new Error('no_replies');
    deps.log(JSON.stringify({ fn: 'guest_reply_draft', role, input, platform: src.platform, replies: options.length, ms: deps.now() - t0 }));
    // The cost log is best effort: a failure here never costs the host her draft.
    // log_cassy_draft_v1 knows messenger / guide / airbnb only: a channel 'other' (an unclear paste or screenshot) skips the call instead of drawing a 22023 error.
    const logChannel = channel ?? src.platform;
    if (logChannel === 'messenger' || logChannel === 'guide' || logChannel === 'airbnb') {
      try { await deps.logDraft?.({ token, channel: logChannel, need, label: options[0].label, waitSeconds }); } catch { /* never breaks the draft */ }
    }
    const head = appHeader(header) + (hostLast ? `\n${NOTE_HOST_LAST}` : '');
    const extra = threadMode ? { thread_key: threadKey, need, reason: threadReason, already_answered: false, answers } : {};
    return json({ ok: true, guest_name: guestName, platform: src.platform, guest_text: src.text.trim(), header: head, replies: options.map((o) => o.text), options, ...extra });
  } catch (e) {
    // The error class only: a message can quote the guest.
    deps.logError(JSON.stringify({ fn: 'guest_reply_draft_failed', role, input, error: e instanceof Error ? e.name : typeof e, ms: deps.now() - t0 }));
    return fail('draft_failed', 502);
  }
}
