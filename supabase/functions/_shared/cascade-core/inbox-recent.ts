// inbox-recent (Cassy inbox, 2026-11-30): Honey's limited "five recent guests" read, shared by staff-inbox-recent and guest-reply-draft so the
// limited draft takes its turns from the SAME read (never over HTTP, never by name or id the caller picks). Contract: PLAN.md "Revision 2".
//
// The data comes from the service-role RPC s_inbox_recent_raw_v1(p_property_id) (lane L1: supabase/migrations/20261220000000_cassy_inbox.sql). The shape this
// module reads (anything else is dropped, never guessed):
//   { ok: true, today: 'YYYY-MM-DD', stays: [ {                 // already ordered and capped at 5 GUESTS by SQL
//       stay_key, source, bucket: 1 (in-house) | 2 (arriving) | 3 (left), first_name, checkin_date, checkout_date, has_booking: true,
//       threads: [ { channel: 'messenger'|'guide'|'airbnb', thread_ref (messenger psid | guide thread uuid | airbnb reservation uuid),
//                    last_host_at, last_guest_at, open_handoffs, has_booking,
//                    turns: [ { id, role, from: 'guest'|'host', text, at } ] } ] } ] }   // <= 8 turns, oldest first; Messenger bot turns arrive as from 'host'
// Each stay's threads are flattened to one row per thread (a guest has up to 3), stay = bucket 1 'staying' / 2 'arriving' / 3 'left'. Everything leaving here
// is masked (e-mails, links, numbers of 7+ digits, money), cut to 500 chars a turn and 6 turns a row; the thread_key is opaque ('m:' + sha256(psid)
// truncated, 'g:' + thread id, 'a:' + reservation id). At most 5 guests (stays), first five in SQL order. Airbnb rows carry guest turns only.
import { maskMoney } from '../ops-money.ts';
import { redactForLog } from '../redaction.ts';
import { hideOtherNameTokens, scrubLines } from './guest-scrub.ts';
import { replyNeed, type InTurn, type Need, type NeedReason } from './reply-need.ts';

export const INBOX_PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
export const MAX_STAYS = 5;
export const MAX_TURNS = 6;
export const MAX_TURN_CHARS = 500;

export type RecentChannel = 'messenger' | 'guide' | 'airbnb';
export type RecentTurn = { id: string; from: 'guest' | 'host'; text: string; at: string };
export type RecentRow = {
  thread_key: string; channel: RecentChannel; first_name: string; stay: 'staying' | 'arriving' | 'left';
  checkin_date: string | null; checkout_date: string | null; need: Need; reason: NeedReason; last_at: string | null; turns: RecentTurn[];
  /** Ids of the guest turns still waiting for an answer (used by the draft; not part of the staff-inbox-recent response). */
  open: string[];
  /** The raw psid / guide thread id / reservation id. Server-side only (the full-access draft resolves a booking from it); never in a response. */
  ref: string;
};

const LINK = /\b(?:https?:\/\/|www\.)\S+/gi;
const EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g;
const LONG_NUMBER = /\+?\d(?:[\s().-]?\d){6,}/g;
const DATE_SHAPED = /^(?:\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4})$/;

/** E-mails, links, numbers of 7+ digits (dates kept), access codes and money, hidden. The one masker for guest text that leaves for a limited reader or into storage. */
export function maskGuestText(text: unknown): string {
  // Our own markers first (so the text reads the same everywhere); redactForLog then catches what is left (door / Wi-Fi codes, PINs, street addresses, tokens).
  const t = String(text ?? '')
    .replace(EMAIL, '[email hidden]')
    .replace(LINK, '[link hidden]')
    .replace(LONG_NUMBER, (m) => (m.replace(/\D/g, '').length >= 7 && !DATE_SHAPED.test(m.trim()) ? '[number hidden]' : m));
  return maskMoney(redactForLog(t, 'guest'));
}

export async function sha256Hex(s: string): Promise<string> {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s));
  return Array.from(new Uint8Array(d), (b) => b.toString(16).padStart(2, '0')).join('');
}

/** 'm:' + sha256(psid)[0..24], 'g:' + guide thread id, 'a:' + airbnb reservation id. */
export async function threadKey(channel: RecentChannel, id: string): Promise<string> {
  if (channel === 'messenger') return 'm:' + (await sha256Hex(id)).slice(0, 24);
  return (channel === 'guide' ? 'g:' : 'a:') + id;
}

/** The first name of a stay's guest. "SURNAME, Given" (an Airbnb-style name) takes the part after the comma; an empty result is "Guest". */
export const firstNameOf = (v: unknown): string => {
  const raw = String(v ?? '').trim();
  const given = raw.includes(',') ? raw.split(',').slice(1).join(' ').trim() : raw;
  const w = given.split(/\s+/)[0] ?? '';
  return w.replace(/[^\p{L}'’.-]/gu, '').slice(0, 30) || 'Guest';
};
/** A turn id that survives the SQL window moving (the RPC's own ids count turns from the start of the trimmed history): the time of the turn plus a short hash of its raw text. The text is never in the id. */
async function stableTurnId(at: string, text: string): Promise<string> {
  const ms = Date.parse(at);
  return `${Number.isFinite(ms) ? ms.toString(36) : '0'}-${(await sha256Hex(text)).slice(0, 6)}`;
}
const dayOf = (v: unknown): string | null => (typeof v === 'string' && /^\d{4}-\d{2}-\d{2}/.test(v) ? v.slice(0, 10) : null);
const manilaToday = (now: Date) => new Date(now.getTime() + 8 * 3_600_000).toISOString().slice(0, 10);
const BUCKET_STAY = { 1: 'staying', 2: 'arriving', 3: 'left' } as const;
function stayOf(bucket: unknown, ci: string | null, co: string | null, now: Date): RecentRow['stay'] {
  if (bucket === 1 || bucket === 2 || bucket === 3) return BUCKET_STAY[bucket];
  const t = manilaToday(now); // no bucket (only the single-thread full-access draft path): derived from the dates
  return ci && ci > t ? 'arriving' : co && co <= t ? 'left' : 'staying';
}

// deno-lint-ignore no-explicit-any
type Raw = any;

/** A limited reader's copy of one turn (every channel, both sides): lines that carry a phone number or a name list are replaced, the rest masked, and any other word of the stay's guest name hidden. */
function maskTurn(text: string, stay: Raw, first: string): string {
  return hideOtherNameTokens(scrubLines(text, maskGuestText), stay?.first_name, first);
}

/** One thread of one stay -> the masked, bounded row (null when it has no usable ref or channel). `need` is computed from the UNMASKED turns, then the text is masked. */
export async function buildRow(th: Raw, stay: Raw, now: Date, o: { mask?: boolean } = {}): Promise<RecentRow | null> {
  const mask = o.mask !== false; // false only for the full-access draft (owner/admin), which may see the thread as it is
  const channel = th?.channel;
  if (channel !== 'messenger' && channel !== 'guide' && channel !== 'airbnb') return null;
  const id = typeof th.thread_ref === 'string' ? th.thread_ref.trim() : '';
  if (!id) return null;
  const src: Raw[] = Array.isArray(th.turns) ? th.turns.slice(-8) : [];
  const seen = new Map<string, number>();
  let turns: InTurn[] = [];
  for (const t of src) {
    const text = String(t?.text ?? ''), at = String(t?.at ?? '');
    const base = await stableTurnId(at, text); // from the RAW text, before any masking
    const k = (seen.get(base) ?? 0) + 1; seen.set(base, k);
    turns.push({ id: k > 1 ? `${base}-${k}` : base, from: t?.from === 'guest' ? 'guest' as const : 'host' as const, text, at });
  }
  if (channel === 'airbnb') turns = turns.filter((t) => t.from === 'guest'); // Airbnb e-mails carry guest turns only: no host state is known
  let n = replyNeed(turns, { lastHostAt: channel === 'airbnb' ? null : th.last_host_at ?? null, openHandoffs: channel === 'airbnb' ? 0 : Number(th.open_handoffs) || 0, hasBooking: th.has_booking === true });
  if (channel === 'airbnb') n = n.need === 'ack' || n.need === 'none' ? { need: 'ack', reason: n.reason === 'sticker' ? 'sticker' : 'thanks', open: [] } : { need: 'reply', reason: 'question', open: n.open }; // the app words it "Guest wrote"
  const first = firstNameOf(stay?.first_name);
  const out: RecentTurn[] = turns.filter((t) => t.text.trim()).slice(-MAX_TURNS).map((t) => ({ id: t.id, from: t.from, text: (mask ? maskTurn(t.text, stay, first) : t.text).slice(0, MAX_TURN_CHARS), at: t.at }));
  const ci = dayOf(stay?.checkin_date), co = dayOf(stay?.checkout_date);
  return {
    thread_key: await threadKey(channel, id), channel, first_name: first, stay: stayOf(stay?.bucket, ci, co, now),
    checkin_date: ci, checkout_date: co, need: n.need, reason: n.reason, last_at: out.at(-1)?.at ?? null, turns: out, open: n.open.filter((x) => out.some((t) => t.id === x)), ref: id,
  };
}

/** The rows of a raw RPC payload { ok:true, stays:[{ bucket, threads }] }: the first 5 stays (guests) in SQL order, one row per usable thread. A bad stay or thread is dropped. */
export async function buildRows(raw: unknown, now: Date): Promise<RecentRow[]> {
  // deno-lint-ignore no-explicit-any
  const r = raw as any;
  const stays: Raw[] = r && typeof r === 'object' && r.ok === true && Array.isArray(r.stays) ? r.stays.slice(0, MAX_STAYS) : [];
  const rows: RecentRow[] = [];
  for (const stay of stays) {
    if (!stay || typeof stay !== 'object' || (stay.bucket !== 1 && stay.bucket !== 2 && stay.bucket !== 3) || !Array.isArray(stay.threads)) continue;
    for (const th of stay.threads) {
      const row = await buildRow(th, stay, now).catch(() => null);
      if (row) rows.push(row);
    }
  }
  return rows;
}

export interface RpcDb { rpc(fn: string, args: Record<string, unknown>): PromiseLike<{ data: unknown; error: { message?: string } | null }> }

/** Service-role read of the five-recent rule, built into masked rows. Throws on an RPC error (a failed read is a 5xx, never "no guests"). */
export async function loadRecentRows(db: RpcDb, now: Date = new Date(), propertyId = INBOX_PROPERTY_ID): Promise<RecentRow[]> {
  const { data, error } = await db.rpc('s_inbox_recent_raw_v1', { p_property_id: propertyId });
  if (error) throw new Error('inbox_recent_read_failed');
  return buildRows(data, now);
}

/** The public shape of a row (no `open`, no raw `ref`). */
export const publicRow = ({ open: _open, ref: _ref, ...rest }: RecentRow) => rest;
