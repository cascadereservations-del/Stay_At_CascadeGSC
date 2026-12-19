// entry-unlock v1 (2026-12-18): the Staff app's front door button. POST { action, ... } with the caller's own session (verify_jwt = true).
//   mine      -> { ok, buttons: [{ entry_key, label }], owner }            any signed-in staff member; laundry and disabled accounts get no button
//   unlock    { entry_key, request_id, pin } -> { ok, opened, code[, open_url] } the button; PIN (or password) checked again on every press.
//             With the link adapter the answer is code link_page + open_url (that key's eKey page), handed only to this signed-in key holder,
//             and in_app (the page's host lets the Staff app show it in a frame, judged from the host's root page headers only).
//   overview  -> { ok, paused, adapter, grants, log, keys }               the settings owner only; keys = Set / Not set + host, never a link
//   pause / resume { pin on resume }                                      the settings owner only
//   staff     { on, pin on switching on } -> { ok, staff_on }             owner or admin (entry_set_staff_v1): staff door access on or off
//   (2026-12-19: keys come by role default unless the owner set one; mine also answers staff_on and can_switch.)
//   inspect   { key, pin } -> { ok, page }                                the settings owner only; the page's shape, never its link (adapters.ts)
// Order for unlock: session + role (requireStaffAccess, read_operations) -> gate (entry_unlock_gate_v1: grant, pause, limits; writes 'pending')
// -> PIN -> key set? -> adapter -> finish the log line -> alert the owner (push + Telegram). There are no hours: a button works at any time,
// and only while that person is signed in (the session is checked on every press). An expected refusal is 200 { ok: false, error }.
// Logs carry codes only, never a PIN, a link, a token or a name.
import { staffAuthResponse } from '../_shared/staff-auth.ts';
import { type Adapter, type AdapterKind, KEY_RE, type KeyName, type PageShape } from './adapters.ts';

export const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
export const STAFF_DOMAIN = 'staff.cascade.invalid';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const ENTRY = /^[a-z_]{2,40}$/;

export type Rpc = (fn: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: unknown }>;
export type Alert = { title: string; body: string };
export interface Deps {
  /** Session + active staff role; throws StaffAuthError otherwise. */
  authorize(req: Request): Promise<{ userId: string }>;
  /** The caller's sign-in email (service role). null when it can't be read. */
  emailOf(userId: string): Promise<string | null>;
  /** Signs in once with these credentials in a separate client and signs that one session out again. */
  checkSecret(email: string, secret: string): Promise<'ok' | 'wrong' | 'error'>;
  rpc: Rpc;
  adapter(kind: AdapterKind): Adapter;
  /** Key names from the TTLOCK_UNLOCK_* secret names. */
  keyNames(): KeyName[];
  secrets(): unknown;
  inspect(key: KeyName): Promise<PageShape | { error: string }>;
  /** May the key page be shown inside the app? Asks the host's root page only (adapters.pageFrameable). Never throws. */
  frameable(link: string): Promise<boolean>;
  /** Push to every phone of that user, then Telegram to the owner's chat. Never throws. */
  alert(ownerUserId: string | null, a: Alert): Promise<void>;
  now(): Date;
  log(line: string): void;
}

export function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { ...CORS, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
}
const no = (error: string, extra: Record<string, unknown> = {}) => json({ ok: false, error, ...extra });

/** The password a PIN account signs in with is the app's fixed prefix + 4 digits (staff-users signinKindFor); others type their password. */
export function secretFor(email: string, pin: unknown): string | null {
  if (typeof pin !== 'string') return null;
  if (email.toLowerCase().endsWith(`@${STAFF_DOMAIN}`)) return /^[0-9]{4}$/.test(pin) ? `8888${pin}` : null;
  return pin.length >= 1 && pin.length <= 200 ? pin : null;
}

export function manilaTime(d: Date): string {
  return d.toLocaleTimeString('en-PH', { timeZone: 'Asia/Manila', hour: 'numeric', minute: '2-digit', hour12: true });
}

type Gate = { ok: boolean; reason?: string; key_name?: KeyName; adapter?: AdapterKind; owner_user_id?: string | null; name?: string };

async function rpcObj<T>(deps: Deps, fn: string, args: Record<string, unknown>): Promise<T | null> {
  const { data, error } = await deps.rpc(fn, args);
  if (error || !data || typeof data !== 'object') { deps.log(JSON.stringify({ fn: 'entry_unlock_rpc_failed', rpc: fn })); return null; }
  return data as T;
}

async function verify(deps: Deps, userId: string, pin: unknown): Promise<'ok' | 'wrong' | 'error'> {
  const email = await deps.emailOf(userId);
  if (!email) return 'error';
  const secret = secretFor(email, pin);
  if (!secret) return 'wrong';
  return deps.checkSecret(email, secret);
}

export async function handle(req: Request, deps: Deps): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (req.method !== 'POST') return json({ ok: false, error: 'method_not_allowed' }, 405);
  const body = await req.json().catch(() => null) as Record<string, unknown> | null;
  if (!body || typeof body !== 'object' || Array.isArray(body)) return json({ ok: false, error: 'bad_request' }, 400);
  let userId: string;
  try { ({ userId } = await deps.authorize(req)); } catch (e) {
    const r = staffAuthResponse(e, CORS);
    if (r) return r;
    deps.log(JSON.stringify({ fn: 'entry_unlock_auth_failed', error: e instanceof Error ? e.name : typeof e }));
    return json({ ok: false, error: 'staff_access_denied' }, 403);
  }

  switch (body.action) {
    case 'mine': {
      const d = await rpcObj<{ buttons: unknown[]; owner: boolean; paused: boolean; owner_name?: string | null; staff_on?: boolean; can_switch?: boolean }>(deps, 'entry_my_buttons_v1', { p_user_id: userId });
      return d ? json({ ok: true, buttons: d.buttons ?? [], owner: !!d.owner, paused: !!d.paused, owner_name: typeof d.owner_name === 'string' ? d.owner_name : null,
                        staff_on: d.staff_on !== false, can_switch: !!d.can_switch }) : no('unavailable');
    }
    case 'overview': {
      const d = await rpcObj<Record<string, unknown>>(deps, 'entry_owner_overview_v1', { p_actor: userId });
      if (!d) return no('unavailable');
      if (d.ok !== true) return no(String(d.reason ?? 'not_owner'));
      return json({ ...d, keys: deps.secrets() });
    }
    case 'pause':
    case 'resume': {
      if (body.action === 'resume') {
        const v = await verify(deps, userId, body.pin);
        if (v !== 'ok') return no(v === 'wrong' ? 'wrong_pin' : 'pin_check_failed');
      }
      const d = await rpcObj<{ ok: boolean; reason?: string }>(deps, 'entry_set_paused_v1', { p_actor: userId, p_paused: body.action === 'pause' });
      if (!d) return no('unavailable');
      return d.ok ? json({ ok: true, paused: body.action === 'pause' }) : no(d.reason ?? 'not_owner');
    }
    case 'staff': {
      // Owner or admin switches staff door access. Off needs no PIN (the safe way); back on asks for the PIN, like resume.
      if (typeof body.on !== 'boolean') return json({ ok: false, error: 'bad_request' }, 400);
      if (body.on) {
        const v = await verify(deps, userId, body.pin);
        if (v !== 'ok') return no(v === 'wrong' ? 'wrong_pin' : 'pin_check_failed');
      }
      const d = await rpcObj<{ ok: boolean; reason?: string; staff_on?: boolean }>(deps, 'entry_set_staff_v1', { p_actor: userId, p_on: body.on });
      if (!d) return no('unavailable');
      return d.ok ? json({ ok: true, staff_on: body.on }) : no(d.reason ?? 'not_manager');
    }
    case 'inspect': {
      if (typeof body.key !== 'string' || !deps.keyNames().includes(body.key)) return json({ ok: false, error: 'bad_key' }, 400);
      const own = await rpcObj<{ ok: boolean; reason?: string }>(deps, 'entry_owner_overview_v1', { p_actor: userId });
      if (!own) return no('unavailable');
      if (!own.ok) return no(own.reason ?? 'not_owner');
      const v = await verify(deps, userId, body.pin);
      if (v !== 'ok') return no(v === 'wrong' ? 'wrong_pin' : 'pin_check_failed');
      const page = await deps.inspect(body.key);
      return 'error' in page ? no(page.error) : json({ ok: true, page });
    }
    case 'grant':
      return grant(body, userId, deps);
    case 'unlock':
      return unlock(body, userId, deps);
    default:
      return json({ ok: false, error: 'bad_action' }, 400);
  }
}

/** Owner gives a registered staff account a key (or takes it away with key null). Owner PIN or password every time. */
async function grant(body: Record<string, unknown>, userId: string, deps: Deps): Promise<Response> {
  const target = body.user_id, key = body.key;
  if (typeof target !== 'string' || !UUID.test(target) || (key !== null && (typeof key !== 'string' || !KEY_RE.test(key)))) return json({ ok: false, error: 'bad_request' }, 400);
  if (key !== null && !deps.keyNames().includes(key)) return json({ ok: false, error: 'bad_key' }, 400);
  const own = await rpcObj<{ ok: boolean; reason?: string; door?: { entry_key?: string } | null }>(deps, 'entry_owner_overview_v1', { p_actor: userId });
  if (!own) return no('unavailable');
  if (!own.ok) return no(own.reason ?? 'not_owner');
  const door = own.door?.entry_key;
  if (typeof door !== 'string' || !ENTRY.test(door)) return no('no_door');
  const v = await verify(deps, userId, body.pin);
  if (v !== 'ok') return no(v === 'wrong' ? 'wrong_pin' : 'pin_check_failed');
  const d = await rpcObj<{ ok: boolean; reason?: string; key_name?: string | null }>(deps, 'entry_set_grant_v1', { p_actor: userId, p_user_id: target.toLowerCase(), p_entry_key: door, p_key_name: key });
  if (!d) return no('unavailable');
  return d.ok ? json({ ok: true, user_id: target.toLowerCase(), key: d.key_name ?? null }) : no(d.reason ?? 'refused');
}

async function unlock(body: Record<string, unknown>, userId: string, deps: Deps): Promise<Response> {
  const entryKey = body.entry_key, requestId = body.request_id;
  if (typeof entryKey !== 'string' || !ENTRY.test(entryKey) || typeof requestId !== 'string' || !UUID.test(requestId)) return json({ ok: false, error: 'bad_request' }, 400);
  const rid = requestId.toLowerCase();
  const g = await rpcObj<Gate>(deps, 'entry_unlock_gate_v1', { p_user_id: userId, p_entry_key: entryKey, p_request_id: rid });
  if (!g) return no('unavailable');
  if (!g.ok || !g.key_name) return no(g.reason ?? 'refused');
  const who = g.name || 'Someone';
  const finish = (result: string, reason?: string) => rpcObj<{ ok: boolean; wrong_15m?: number }>(deps, 'entry_unlock_finish_v1', { p_request_id: rid, p_result: result, p_reason: reason ?? null });

  const v = await verify(deps, userId, body.pin);
  if (v === 'wrong') {
    const f = await finish('wrong_pin');
    const wrong = f?.wrong_15m ?? 0;
    if (wrong >= 3) await deps.alert(g.owner_user_id ?? null, { title: 'Front door locked for 15 min', body: `3 wrong PINs on the door button by ${who}, ${manilaTime(deps.now())}.` });
    return no(wrong >= 3 ? 'locked' : 'wrong_pin', { tries_left: Math.max(0, 3 - wrong) });
  }
  if (v === 'error') { await finish('not_opened', 'pin_check_failed'); return no('pin_check_failed'); }

  const adapter = deps.adapter(g.adapter === 'ttlock_api' ? 'ttlock_api' : 'link');
  if (!adapter.ready(g.key_name)) {
    await finish('no_key', 'key_not_set');
    await deps.alert(g.owner_user_id ?? null, { title: 'Front door not opened', body: `${who} pressed the door button, but the door key is not set up. ${manilaTime(deps.now())}.` });
    return no('no_key');
  }
  let r: { opened: boolean; code: string; url?: string };
  try { r = await adapter.unlock(g.key_name); } catch { r = { opened: false, code: 'adapter_failed' }; }
  if (r.code === 'link_page') {
    // The eKey page link goes to this phone only, in this answer. The log and the alert carry the code, never the link.
    if (typeof r.url !== 'string' || !/^https:\/\//.test(r.url)) r = { opened: false, code: 'key_not_a_link' };
    else {
      await finish('opened', 'link_page');
      await deps.alert(g.owner_user_id ?? null, { title: 'Front door page opened', body: `${who} opened the door page from the Staff app, ${manilaTime(deps.now())}.` });
      const inApp = await deps.frameable(r.url).catch(() => false);
      return json({ ok: true, opened: false, code: 'link_page', open_url: r.url, in_app: inApp === true });
    }
  }
  const code = /^[a-z_0-9]{2,40}$/.test(r.code) ? r.code : 'adapter_failed';
  await finish(r.opened ? 'opened' : 'not_opened', code);
  await deps.alert(g.owner_user_id ?? null, r.opened
    ? { title: 'Front door opened', body: `Opened by ${who} from the Staff app, ${manilaTime(deps.now())}.` }
    : { title: 'Front door not opened', body: `${who} pressed the door button, but the door did not open. ${manilaTime(deps.now())}.` });
  return json({ ok: true, opened: r.opened, code });
}
