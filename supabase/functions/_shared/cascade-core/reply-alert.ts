// D-472 (contract section 1-3): when a person answers a waiting guest, two phones and the OPS chat are told, so nobody adds a second reply
// without reading the first. The rule and every word live here; the three senders (Page inbox echo, Telegram card send, Staff app host-reply)
// and notify-staff-inbox import this one file. Pure: no env, no I/O. Shared by two bundles (messenger-concierge, host-reply), so it imports only other shared files.
import { maskMoney } from '../ops-money.ts';
import { withHeader } from './format.ts';

export type AlertKind = 'guest_answered' | 'reply_twice';
export const ALERT_KINDS: readonly AlertKind[] = ['guest_answered', 'reply_twice'];
/** Bubbles sent one after another by one person are one reply: 20 s or less is nothing. */
export const REPLY_TWICE_MIN_MS = 20_000;
/** After 10 minutes a second reply is a new conversation turn, not a double answer. */
export const REPLY_TWICE_MAX_MS = 10 * 60_000;
export const QUOTE_CHARS = 60;

export type AlertTurn = { role?: string; text?: string; at?: string };
export type AlertState = {
  /** concierge_threads.last_host_at read BEFORE this reply is recorded. null = never answered by a person; undefined = the read failed or the column is missing (nothing fires). */
  prevHostAt: string | null | undefined;
  /** The thread history as stored; undefined or not an array = nothing fires. */
  history: AlertTurn[] | null | undefined;
  nowMs: number;
};
export type AlertDecision = { kind: AlertKind; guestAt: number };

const ms = (iso: unknown): number => (typeof iso === 'string' ? Date.parse(iso) : NaN);

/** Contract section 1. Returns the alert to fire, or null for nothing. Never throws. */
export function alertDecision(psid: string, s: AlertState): AlertDecision | null {
  try {
    if (!psid || String(psid).startsWith('probe:')) return null;
    if (s.prevHostAt === undefined || !Array.isArray(s.history) || !Number.isFinite(s.nowMs)) return null;
    const history = s.history;
    const last = history[history.length - 1];
    if (!last) return null;
    let guestTurn: AlertTurn | undefined;
    for (let i = history.length - 1; i >= 0; i--) if (history[i]?.role === 'guest') { guestTurn = history[i]; break; }
    if (!guestTurn) return null;
    const guestAt = ms(guestTurn.at);
    if (!Number.isFinite(guestAt)) return null;
    let prev: number | null = null;
    if (s.prevHostAt !== null) { prev = ms(s.prevHostAt); if (!Number.isFinite(prev)) return null; }
    if (last.role === 'guest' && (prev === null || prev < guestAt)) return { kind: 'guest_answered', guestAt };
    if (prev !== null && prev >= guestAt) {
      const gap = s.nowMs - prev;
      if (gap > REPLY_TWICE_MIN_MS && gap <= REPLY_TWICE_MAX_MS) return { kind: 'reply_twice', guestAt };
    }
    return null;
  } catch { return null; }
}

// ---- Phone push (section 2): lock screen text carries no name, contact, message text or amount. ----
export const ALERT_PUSH: Record<AlertKind, { title: string; body: string }> = {
  guest_answered: { title: '💬 A guest has been answered', body: 'Please read the reply before adding another.' },
  reply_twice: { title: '⚖️ Two replies were sent', body: 'Please check that both say the same thing.' },
};
/** One push per waiting guest message. */
export const alertClaimKey = (kind: AlertKind, psid: string, guestAt: number): string => `${kind}:${psid}:${guestAt}`;
/** The request body for notify-staff-inbox: exactly kind, psid, guest_at (no name, no text). Both senders build it here. */
export const alertPushBody = (kind: AlertKind, psid: string, guestAt: number): { kind: AlertKind; psid: string; guest_at: number } => ({ kind, psid, guest_at: guestAt });
/** The guest_at the push body carries: epoch ms, an integer in a sane range (2000 to 2100). */
export const validGuestAt = (v: unknown): v is number => typeof v === 'number' && Number.isInteger(v) && v >= 946_684_800_000 && v <= 4_102_444_800_000;

// ---- Telegram (section 3) ----
/** Manila time, h:mm am/pm. */
export function manilaClock(nowMs: number): string {
  const d = new Date(nowMs + 8 * 3_600_000);
  const h = d.getUTCHours(), m = d.getUTCMinutes();
  return `${h % 12 || 12}:${String(m).padStart(2, '0')} ${h < 12 ? 'am' : 'pm'}`;
}
export const firstName = (name: string | null | undefined): string => String(name ?? '').trim().split(/\s+/)[0] || 'a guest';
/** The first 60 characters of the reply, masked first (so a cut never leaves half an amount), with an ellipsis only when cut. '' when there is no text. */
export function quoteLine(text: string | null | undefined): string {
  const t = maskMoney(String(text ?? '')).replace(/\s+/g, ' ').trim();
  if (!t) return '';
  return `“${t.length > QUOTE_CHARS ? `${t.slice(0, QUOTE_CHARS)}…` : t}”`;
}
export type AlertSource = { page: true } | { page?: false; staff: string };
/** The whole OPS card text (header and body), every part through maskMoney like its neighbours. */
export function alertTelegramText(kind: AlertKind, o: { nowMs: number; guestName?: string | null; text?: string | null; source: AlertSource }): string {
  const at = manilaClock(o.nowMs);
  if (kind === 'reply_twice') return maskMoney(withHeader('guest', '', `⚖️ A second reply, ${at}\n${ALERT_PUSH.reply_twice.body}`));
  const from = o.source.page ? 'From the Page inbox' : `From ${String(o.source.staff ?? '').trim() || 'Cascade host'}`;
  const q = quoteLine(o.text);
  return maskMoney(withHeader('guest', '', [`💬 Replied to ${firstName(o.guestName)}, ${at}`, from, ...(q ? [q] : [])].join('\n')));
}
