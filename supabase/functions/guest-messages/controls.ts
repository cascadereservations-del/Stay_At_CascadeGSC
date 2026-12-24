// guest-messages controls (Staff 3.4.70, CONTRACT 1.3 / 2 / 3). Pure: no env, no I/O except the rpc function a caller hands in.
// The owner's settings (SQL due_guest_messages_v2) decide WHICH message is due, in which mode (auto | remind) and whose text
// (builtin | template); this file turns that row into text and a send/no-send verdict. The server decides and sends, the app only sets.
import { atCheckinLine, day, depositOf, firstName, legacyOf, peso, type Channel, type Fields } from './templates.ts';
import { SITE_URL } from '../_shared/cascade-core/facts.ts';
import { nightsBetween } from '../_shared/cascade-core/pricing.ts';

export type Mode = 'auto' | 'remind';
export type TextSource = 'builtin' | 'template';
export type Due = { booking_id: string; message_key: string; mode: Mode; text_source: TextSource; template_id: string | null };
export type Tpl = { id: string; title: string; body_airbnb: string | null; body_messenger: string | null; stage: string | null; archived_at: string | null };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** One row of v2 (or v1) as the sender uses it. Anything unknown reads as the safe default: auto, built-in text (v1 had no other kind).
 *  Confirmation is ALWAYS the built-in text whatever the row says (CONTRACT 2): its flow step and payment lines are code, not copy. */
export function normalizeDue(r: Record<string, unknown>): Due {
  const key = String(r.message_key ?? '');
  const mode: Mode = r.mode === 'remind' ? 'remind' : 'auto';
  const forced = key === 'confirmation';
  const source: TextSource = !forced && (r.text_source === 'template' || key.startsWith('tpl:')) ? 'template' : 'builtin';
  const tid = typeof r.template_id === 'string' && r.template_id ? r.template_id : null;
  return { booking_id: String(r.booking_id), message_key: key, mode, text_source: source, template_id: source === 'template' ? tid : null };
}

/** Old SQL (v2 not deployed yet): PostgREST says PGRST202, Postgres says 42883 / "function ... does not exist". */
export function isMissingRpc(e: { code?: string; message?: string } | null | undefined): boolean {
  if (!e) return false;
  return e.code === 'PGRST202' || e.code === '42883' || /function .* does not exist|could not find the function/i.test(String(e.message ?? ''));
}

type Rpc = (name: string, args?: Record<string, unknown>) => PromiseLike<{ data: unknown; error: { code?: string; message?: string } | null }>;
/** v2 when the SQL has it, else v1 with every row read as auto + built-in, so the deploy order cannot stop the hourly send. */
export async function fetchDue(rpc: Rpc, nowIso: string): Promise<{ rpc: 'v2' | 'v1'; rows: Due[] }> {
  const v2 = await rpc('due_guest_messages_v2', { p_now: nowIso });
  if (!v2.error) return { rpc: 'v2', rows: ((v2.data ?? []) as Array<Record<string, unknown>>).map(normalizeDue) };
  if (!isMissingRpc(v2.error)) throw new Error('due_guest_messages_v2: ' + String(v2.error.message));
  const v1 = await rpc('due_guest_messages_v1');
  if (v1.error) throw new Error('due_guest_messages_v1: ' + String(v1.error.message));
  return { rpc: 'v1', rows: ((v1.data ?? []) as Array<Record<string, unknown>>).map((r) => normalizeDue({ booking_id: r.booking_id, message_key: r.message_key })) };
}

/** The reply_templates id behind a row: the tpl: key itself, else the row's template_id. null when the id is not a uuid. */
export function templateIdOf(d: Due): string | null {
  const raw = d.message_key.startsWith('tpl:') ? d.message_key.slice(4) : d.text_source === 'template' ? d.template_id : null;
  return raw && UUID.test(raw) ? raw.toLowerCase() : null;
}

// Same spelling as Staff Templates (lib.js COMMON_LINKS). maps_link is the turn-by-turn directions link: the pin link is already written
// in the template text above {maps_link}, so printing it again repeated the same link (2026-12-01).
const ADDRESS = 'Block 47 Lot 39, Bria Homes, Conel Road, Barangay San Isidro, General Santos City';
const MAPS = 'https://www.google.com/maps/dir/?api=1&destination=6.1545469,125.1852321&travelmode=driving';
const GUIDE = 'https://tinyurl.com/WelcomeToCascade';
const money = (v: unknown) => v === null || v === undefined || v === '' || !Number.isFinite(Number(v)) ? null : peso(Number(v));

/** The closed placeholder list the app's template editor allows (migration 20261220 s_reply_template_unknown_placeholder_v1), each
 *  filled from the same booking fields and constants the built-in messages use. null = this booking cannot fill it (never '' or 0). */
export function placeholderValues(f: Fields): Record<string, string | null> {
  const bal = legacyOf(f), total = money(f.total_amount), paid = money(f.deposit_amount);
  const n = f.checkin_date && f.checkout_date ? nightsBetween(f.checkin_date, f.checkout_date) : NaN;
  return {
    first_name: firstName(f.guest_name),
    checkin_date: f.checkin_date ? day(f.checkin_date) : null,
    checkout_date: f.checkout_date ? day(f.checkout_date) : null,
    nights: Number.isFinite(n) && n > 0 ? String(n) : null,
    guests: f.pax === null || f.pax === undefined ? null : String(f.pax),
    checkin_time: '2:00 PM', checkout_time: '12:00 noon',
    total, paid,
    // ₱0 only when the stay is proven paid in full (audit S-R1-1): a zero deposit or a new long stay is not a zero balance, so it stays unfilled.
    balance: bal !== null ? peso(bal) : Number(f.total_amount) > 0 && Number(f.deposit_amount) >= Number(f.total_amount) ? peso(0) : null,
    balance_line: atCheckinLine(f),
    deposit: peso(depositOf(f)),
    booking_link: SITE_URL, guide_link: GUIDE, address: ADDRESS, maps_link: MAPS,
    // Phone only: the template text already names the person ("Ms. Honey Grace {onground_contact}").
    onground_contact: f.onground_phone ? String(f.onground_phone).trim() || null : null,
    // House details (app_settings wifi_ssid, wifi_password; the caller reads them). Blank = null, so a text that uses them is only a card.
    wifi_name: f.wifi_name && String(f.wifi_name).trim() ? String(f.wifi_name).trim() : null,
    wifi_password: f.wifi_password && String(f.wifi_password).trim() ? String(f.wifi_password).trim() : null,
    // Typed per message by staff, never known to this sender: a text that uses them is only ever a card.
    outage_date: null, outage_times: null,
  };
}

/** door_pin is never in a guest send, even if a value were known: the host types it by hand (door_code rule, D-174). The Wi-Fi password is a house
 *  detail the owner keeps in House details, so it fills like any other (2026-12-01). */
const SLOT = /\{\{?\s*([A-Za-z0-9_]+)\s*\}\}?/g;

/** Fill {name} (single or double braces, any case). Unfilled and secret slots stay literal in `text`; they are listed so the caller refuses. */
export function fillPlaceholders(body: string, f: Fields): { text: string; unfilled: string[]; secret: string[] } {
  const vals = placeholderValues(f), unfilled: string[] = [], secret: string[] = [];
  const text = body.replace(SLOT, (m, name: string) => {
    const k = name.toLowerCase();
    if (k === 'door_pin') { if (!secret.includes(k)) secret.push(k); return m; }
    const v = Object.hasOwn(vals, k) ? vals[k] : null;
    if (v === null || v === undefined || v === '') { if (!unfilled.includes(k)) unfilled.push(k); return m; }
    return v;
  });
  return { text, unfilled, secret };
}

export type TplTexts = {
  /** null = this template has no text for the channel (Messenger '' , or no Airbnb text for e-mail). */
  messenger: string | null; email: string | null; card: string;
  /** Why no guest send, or null when the template may be sent. */
  problem: string | null; stage: string | null; title: string | null; hasSecret: boolean;
  /** The Ops card gets Show as text only (no Revise, so no model rewrites it): the text holds {door_pin} or {wifi_password}. */
  showOnly: boolean;
};
const WIFI_PW = /\{\{?\s*wifi_password\s*\}\}?/i;
const NOT_FOUND = 'the template was not found';

/** Contract 2: Messenger = body_messenger, null follows the Airbnb text, '' = no Messenger version; e-mail = the Airbnb text.
 *  The card shows the Airbnb text (what the host copies into an Airbnb chat), else the Messenger text. A missing row is a problem, an
 *  archived one is a problem but its text still reaches the card. Placeholders are checked over every version that exists. */
export function templateTexts(t: Tpl | null, f: Fields): TplTexts {
  if (!t) return { messenger: null, email: null, card: '', problem: NOT_FOUND, stage: null, title: null, hasSecret: false, showOnly: false };
  const air = t.body_airbnb && t.body_airbnb.trim() ? t.body_airbnb : null;
  const mBody = t.body_messenger === null || t.body_messenger === undefined ? air : t.body_messenger.trim() ? t.body_messenger : null;
  const a = air === null ? null : fillPlaceholders(air, f), m = mBody === null ? null : mBody === air ? a : fillPlaceholders(mBody, f);
  const tt = t.title ? fillPlaceholders(t.title, f) : null; // the title is the e-mail subject: filled and checked like the bodies (audit S-R1-2)
  const unfilled = [...new Set([...(tt?.unfilled ?? []), ...(a?.unfilled ?? []), ...(m?.unfilled ?? [])])];
  const secret = [...new Set([...(tt?.secret ?? []), ...(a?.secret ?? []), ...(m?.secret ?? [])])];
  const problem = secret.length ? `the text holds {${secret[0]}}, which is never sent automatically`
    : t.archived_at ? 'the template is archived'
    : !a && !m ? 'the template has no text'
    : unfilled.length ? `{${unfilled[0]}} cannot be filled for this booking`
    : null;
  return { messenger: m?.text ?? null, email: a?.text ?? null, card: a?.text ?? m?.text ?? '', problem, stage: t.stage ?? null, title: tt ? tt.text : t.title, hasSecret: secret.length > 0,
    showOnly: secret.length > 0 || [t.title, air, mBody].some((x) => !!x && WIFI_PW.test(x)) };
}

/** Which channel a template message may use once the guest-side rule (channelFor) has said where it would go. Never widens: card only
 *  when there is a problem, no e-mail address, or no text for the channel. A Messenger '' falls to e-mail, else card. */
export function channelForTemplate(planned: { channel: Channel; humanAgent: boolean }, tx: TplTexts, hasEmail: boolean): { channel: Channel; humanAgent: boolean } {
  const card = { channel: 'card_only' as const, humanAgent: false };
  if (tx.problem) return card;
  const mail = hasEmail && tx.email !== null;
  if (planned.channel === 'messenger') return tx.messenger !== null ? planned : mail ? { channel: 'email', humanAgent: false } : card;
  if (planned.channel === 'email') return mail ? planned : card;
  return card;
}

/** The text for the channel that was finally used. */
export const templateText = (tx: TplTexts, channel: Channel): string =>
  (channel === 'messenger' ? tx.messenger : channel === 'email' ? tx.email : tx.card) ?? tx.card;

/** The complaint hold covers after_departure and every template whose stage is 'checked_out' (CONTRACT 2). */
export const needsComplaintCheck = (key: string, tx: TplTexts | null): boolean => key === 'after_departure' || (!!tx && tx.stage === 'checked_out');

/** Template e-mail subject: the template title (CONTRACT 2); built-in keys keep SUBJECT. */
export const templateSubject = (key: string, tx: TplTexts | null, builtin: string): string => key.startsWith('tpl:') ? (tx?.title || 'A message from Cascade Hideaway') : builtin;

/** The OPS card's outcome line for a reminder (mode remind): the host sends it, the sender never does. */
export const remindOutcome = (tx: TplTexts | null, complaint = false): string => `🔔 Reminder: please send this to the guest${tx?.problem ? ` (${tx.problem})` : ''}${complaint ? ' (open complaint: write personally instead)' : ''}`;
