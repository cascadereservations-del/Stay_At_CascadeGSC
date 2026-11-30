// inbox-recent (Cassy inbox, 2026-11-30): Honey's limited "five recent guests" read, shared by staff-inbox-recent and guest-reply-draft so the
// limited draft takes its turns from the SAME read (never over HTTP, never by name or id the caller picks). Contract: PLAN.md "Revision 2".
//
// The data comes from the service-role RPC s_inbox_recent_raw_v1(p_property_id) (lane L1). The shape this module reads (L1 owns it; anything
// else is dropped, never guessed): a jsonb array, or { rows: [...] }, of
//   { channel: 'messenger'|'guide'|'airbnb', psid? (messenger), thread_id? (guide), reservation_id? (airbnb), first_name? | guest_name?,
//     stay?: 'staying'|'arriving'|'left', checkin_date, checkout_date, last_at?, last_host_at?, open_handoffs?, has_booking?,
//     turns: [{ id?, from: 'guest'|'host'|'bot', text, at }] }   // <= 8 turns, oldest first
// Everything leaving here is masked (e-mails, links, numbers of 7+ digits, money), cut to 500 chars a turn and 6 turns a row; the thread_key is
// opaque ('m:' + sha256(psid) truncated, 'g:' + thread id, 'a:' + reservation id). At most 5 rows. Airbnb rows carry guest turns only.
import { maskMoney } from '../ops-money.ts';
import { redactForLog } from '../redaction.ts';
import { replyNeed, type InTurn, type Need, type NeedReason } from './reply-need.ts';

export const INBOX_PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
export const MAX_ROWS = 5;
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

const firstNameOf = (v: unknown): string => {
  const w = String(v ?? '').trim().split(/\s+/)[0] ?? '';
  return w.replace(/[^\p{L}'’.-]/gu, '').slice(0, 30) || 'Guest';
};
const dayOf = (v: unknown): string | null => (typeof v === 'string' && /^\d{4}-\d{2}-\d{2}/.test(v) ? v.slice(0, 10) : null);
const manilaToday = (now: Date) => new Date(now.getTime() + 8 * 3_600_000).toISOString().slice(0, 10);
function stayOf(raw: unknown, ci: string | null, co: string | null, now: Date): RecentRow['stay'] {
  if (raw === 'staying' || raw === 'arriving' || raw === 'left') return raw;
  const t = manilaToday(now);
  return ci && ci > t ? 'arriving' : co && co <= t ? 'left' : 'staying';
}

// deno-lint-ignore no-explicit-any
type Raw = any;

/** One raw row -> the masked, bounded row (null when it has no usable id or channel). `need` is computed from the UNMASKED turns, then the text is masked. */
export async function buildRow(r: Raw, now: Date, o: { mask?: boolean } = {}): Promise<RecentRow | null> {
  const mask = o.mask !== false; // false only for the full-access draft (owner/admin), which may see the thread as it is
  const channel = r?.channel;
  if (channel !== 'messenger' && channel !== 'guide' && channel !== 'airbnb') return null;
  const id = String(channel === 'messenger' ? r.psid ?? '' : channel === 'guide' ? r.thread_id ?? '' : r.reservation_id ?? '').trim();
  if (!id) return null;
  const src: Raw[] = Array.isArray(r.turns) ? r.turns.slice(-8) : [];
  let turns: InTurn[] = src.map((t, i) => ({ id: String(t?.id ?? `t${i}`), from: t?.from === 'guest' ? 'guest' as const : 'host' as const, text: String(t?.text ?? ''), at: String(t?.at ?? '') }));
  if (channel === 'airbnb') turns = turns.filter((t) => t.from === 'guest'); // Airbnb e-mails carry guest turns only: no host state is known
  let n = replyNeed(turns, { lastHostAt: channel === 'airbnb' ? null : r.last_host_at ?? null, openHandoffs: channel === 'airbnb' ? 0 : Number(r.open_handoffs) || 0, hasBooking: r.has_booking === true });
  if (channel === 'airbnb') n = n.need === 'ack' || n.need === 'none' ? { need: 'ack', reason: n.reason === 'sticker' ? 'sticker' : 'thanks', open: [] } : { need: 'reply', reason: 'question', open: n.open }; // the app words it "Guest wrote"
  const out: RecentTurn[] = turns.filter((t) => t.text.trim()).slice(-MAX_TURNS).map((t) => ({ id: t.id, from: t.from, text: (mask ? maskGuestText(t.text) : t.text).slice(0, MAX_TURN_CHARS), at: t.at }));
  const ci = dayOf(r.checkin_date), co = dayOf(r.checkout_date);
  return {
    thread_key: await threadKey(channel, id), channel, first_name: firstNameOf(r.first_name ?? r.guest_name), stay: stayOf(r.stay, ci, co, now),
    checkin_date: ci, checkout_date: co, need: n.need, reason: n.reason, last_at: typeof r.last_at === 'string' ? r.last_at : (out.at(-1)?.at ?? null), turns: out, open: n.open.filter((x) => out.some((t) => t.id === x)), ref: id,
  };
}

/** The rows of a raw RPC payload: an array or { rows }. At most 5; a bad row is dropped. */
export async function buildRows(raw: unknown, now: Date): Promise<RecentRow[]> {
  // deno-lint-ignore no-explicit-any
  const list = Array.isArray(raw) ? raw : Array.isArray((raw as any)?.rows) ? (raw as any).rows : [];
  const rows: RecentRow[] = [];
  for (const r of list) {
    if (rows.length >= MAX_ROWS) break;
    const row = await buildRow(r, now).catch(() => null);
    if (row) rows.push(row);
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
