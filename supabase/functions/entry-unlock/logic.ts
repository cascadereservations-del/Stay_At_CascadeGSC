// entry-unlock v1 (2026-12-18): the Staff app's front door button. POST { action, ... } with the caller's own session (verify_jwt = true).
//   mine      -> { ok, buttons: [{ entry_key, label }], owner }            any signed-in staff member; laundry and disabled accounts get no button
//   unlock    { entry_key, request_id } -> { ok, opened, code[, open_url] } the button; one tap, no PIN or password (owner ask 2026-12-21).
//             With the link adapter the answer is code link_page + open_url (that key's eKey page), handed only to this signed-in key holder,
//             and in_app (the page's host lets the Staff app show it in a frame, judged from the host's root page headers only).
//   lock      { entry_key, request_id } -> { ok, locked, opened: false, code[, open_url, backup] } only for a role in entry_settings.api_roles; same gate,
//             pause and log as unlock. A role in api_roles uses the TTLock API for both; when it does not confirm, the answer is link_page with backup: true.
//             mine also answers api (this person's presses go by the API, so the app shows Lock).
//   overview  -> { ok, paused, adapter, grants, log, keys }               the settings owner only; keys = Set / Not set + host, never a link
//   pause / resume                                                        the settings owner only
//   staff     { on } -> { ok, staff_on }                            owner or admin (entry_set_staff_v1): staff door access on or off
//   (2026-12-19: keys come by role default unless the owner set one; mine also answers staff_on and can_switch.)
//   api_check -> { ok, api: { locks, lock: { alias, battery, gateway }, chosen } }   the settings owner only; read-only TTLock API check
//   inspect   { key } -> { ok, page }                                     the settings owner only; the page's shape, never its link (adapters.ts)
// Order for unlock: session + role (requireStaffAccess, read_operations) -> gate (entry_unlock_gate_v1: grant, pause, limits; writes 'pending')
// -> key set? -> adapter -> finish the log line -> alert the owner (push + Telegram). There are no hours: a button works at any time,
// and only while that person is signed in (the session is checked on every press). An expected refusal is 200 { ok: false, error }.
// The signed-in session is the only check of the person: anyone holding a signed-in phone can press. A pin sent by an older app is ignored.
// Logs carry codes only, never a link, a token or a name.
import { staffAuthResponse } from '../_shared/staff-auth.ts';
import { type Adapter, type AdapterKind, type ApiCheck, KEY_RE, type KeyName, type PageShape, type PressAction, type UnlockResult } from './adapters.ts';

export const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const ENTRY = /^[a-z_]{2,40}$/;

export type Rpc = (fn: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: unknown }>;
export type Alert = { title: string; body: string };
export interface Deps {
  /** Session + active staff role; throws StaffAuthError otherwise. */
  authorize(req: Request): Promise<{ userId: string }>;
  rpc: Rpc;
  adapter(kind: AdapterKind): Adapter;
  /** Key names from the TTLOCK_UNLOCK_* secret names. */
  keyNames(): KeyName[];
  secrets(): unknown;
  inspect(key: KeyName): Promise<PageShape | { error: string }>;
  /** Read-only TTLock API check (adapters.apiCheck): sign-in and lock list, never an unlock. */
  apiCheck(): Promise<ApiCheck | { error: string }>;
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

export function manilaTime(d: Date): string {
  return d.toLocaleTimeString('en-PH', { timeZone: 'Asia/Manila', hour: 'numeric', minute: '2-digit', hour12: true });
}

type Gate = { ok: boolean; reason?: string; key_name?: KeyName; adapter?: AdapterKind; owner_user_id?: string | null; name?: string; api?: boolean };

async function rpcObj<T>(deps: Deps, fn: string, args: Record<string, unknown>): Promise<T | null> {
  const { data, error } = await deps.rpc(fn, args);
  if (error || !data || typeof data !== 'object') { deps.log(JSON.stringify({ fn: 'entry_unlock_rpc_failed', rpc: fn })); return null; }
  return data as T;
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
      const d = await rpcObj<{ buttons: unknown[]; owner: boolean; paused: boolean; owner_name?: string | null; staff_on?: boolean; can_switch?: boolean; api?: boolean }>(deps, 'entry_my_buttons_v1', { p_user_id: userId });
      return d ? json({ ok: true, buttons: d.buttons ?? [], owner: !!d.owner, paused: !!d.paused, owner_name: typeof d.owner_name === 'string' ? d.owner_name : null,
                        staff_on: d.staff_on !== false, can_switch: !!d.can_switch, api: d.api === true }) : no('unavailable');
    }
    case 'overview': {
      const d = await rpcObj<Record<string, unknown>>(deps, 'entry_owner_overview_v1', { p_actor: userId });
      if (!d) return no('unavailable');
      if (d.ok !== true) return no(String(d.reason ?? 'not_owner'));
      return json({ ...d, keys: deps.secrets() });
    }
    case 'pause':
    case 'resume': {
      const d = await rpcObj<{ ok: boolean; reason?: string }>(deps, 'entry_set_paused_v1', { p_actor: userId, p_paused: body.action === 'pause' });
      if (!d) return no('unavailable');
      return d.ok ? json({ ok: true, paused: body.action === 'pause' }) : no(d.reason ?? 'not_owner');
    }
    case 'staff': {
      // Owner or admin switches staff door access, one tap both ways (owner ask 2026-12-21: no PIN or password; signing in is the check).
      if (typeof body.on !== 'boolean') return json({ ok: false, error: 'bad_request' }, 400);
      const d = await rpcObj<{ ok: boolean; reason?: string; staff_on?: boolean }>(deps, 'entry_set_staff_v1', { p_actor: userId, p_on: body.on });
      if (!d) return no('unavailable');
      return d.ok ? json({ ok: true, staff_on: body.on }) : no(d.reason ?? 'not_manager');
    }
    case 'inspect': {
      if (typeof body.key !== 'string' || !deps.keyNames().includes(body.key)) return json({ ok: false, error: 'bad_key' }, 400);
      const own = await rpcObj<{ ok: boolean; reason?: string }>(deps, 'entry_owner_overview_v1', { p_actor: userId });
      if (!own) return no('unavailable');
      if (!own.ok) return no(own.reason ?? 'not_owner');
      const page = await deps.inspect(body.key);
      return 'error' in page ? no(page.error) : json({ ok: true, page });
    }
    case 'api_check': {
      // The settings owner only. Signs in to TTLock and reads the lock list; it never unlocks.
      const own = await rpcObj<{ ok: boolean; reason?: string }>(deps, 'entry_owner_overview_v1', { p_actor: userId });
      if (!own) return no('unavailable');
      if (!own.ok) return no(own.reason ?? 'not_owner');
      const c = await deps.apiCheck();
      return 'error' in c ? no(c.error) : json({ ok: true, api: c });
    }
    case 'grant':
      return grant(body, userId, deps);
    case 'unlock':
    case 'lock':
      return press(body.action, body, userId, deps);
    default:
      return json({ ok: false, error: 'bad_action' }, 400);
  }
}

/** Owner gives a registered staff account a key (or takes it away with key null). */
async function grant(body: Record<string, unknown>, userId: string, deps: Deps): Promise<Response> {
  const target = body.user_id, key = body.key;
  if (typeof target !== 'string' || !UUID.test(target) || (key !== null && (typeof key !== 'string' || !KEY_RE.test(key)))) return json({ ok: false, error: 'bad_request' }, 400);
  if (key !== null && !deps.keyNames().includes(key)) return json({ ok: false, error: 'bad_key' }, 400);
  const own = await rpcObj<{ ok: boolean; reason?: string; door?: { entry_key?: string } | null }>(deps, 'entry_owner_overview_v1', { p_actor: userId });
  if (!own) return no('unavailable');
  if (!own.ok) return no(own.reason ?? 'not_owner');
  const door = own.door?.entry_key;
  if (typeof door !== 'string' || !ENTRY.test(door)) return no('no_door');
  const d = await rpcObj<{ ok: boolean; reason?: string; key_name?: string | null }>(deps, 'entry_set_grant_v1', { p_actor: userId, p_user_id: target.toLowerCase(), p_entry_key: door, p_key_name: key });
  if (!d) return no('unavailable');
  return d.ok ? json({ ok: true, user_id: target.toLowerCase(), key: d.key_name ?? null }) : no(d.reason ?? 'refused');
}

const NO_ANSWER = /^(api_unreachable|api_unlock_failed|api_lock_failed|adapter_failed)$/;
const NO_ANSWER_TITLE = 'No answer from the lock. Check the door.';

async function press(action: PressAction, body: Record<string, unknown>, userId: string, deps: Deps): Promise<Response> {
  const lock = action === 'lock';
  const entryKey = body.entry_key, requestId = body.request_id;
  if (typeof entryKey !== 'string' || !ENTRY.test(entryKey) || typeof requestId !== 'string' || !UUID.test(requestId)) return json({ ok: false, error: 'bad_request' }, 400);
  const rid = requestId.toLowerCase();
  // p_action only for lock, so an unlock also works on a database without the 20270216 release
  const g = await rpcObj<Gate>(deps, 'entry_unlock_gate_v1', { p_user_id: userId, p_entry_key: entryKey, p_request_id: rid, ...(lock ? { p_action: 'lock' } : {}) });
  if (!g) return no('unavailable');
  if (!g.ok || !g.key_name) return no(g.reason ?? 'refused');
  if (lock && g.api !== true) return no('no_api');
  const failed = lock ? 'not_locked' : 'not_opened';
  const notDone = lock ? 'Front door not locked' : 'Front door not opened';
  const who = g.name || 'Someone';
  const finish = (result: string, reason?: string) => rpcObj<{ ok: boolean }>(deps, 'entry_unlock_finish_v1', { p_request_id: rid, p_result: result, p_reason: reason ?? null });

  const adapter = deps.adapter(g.api === true || g.adapter === 'ttlock_api' ? 'ttlock_api' : 'link');
  if (!lock && !adapter.ready(g.key_name)) { // Lock uses the API only, no key page
    await finish('no_key', 'key_not_set');
    await deps.alert(g.owner_user_id ?? null, { title: notDone, body: `${who} pressed the door button, but the door key is not set up. ${manilaTime(deps.now())}.` });
    return no('no_key');
  }
  let r: UnlockResult;
  try { r = await adapter[action](g.key_name); } catch { r = { opened: false, code: 'adapter_failed' }; }
  if (r.code === 'link_page') {
    // The eKey page link goes to this phone only, in this answer. The log and the alert carry the code, never the link.
    if (typeof r.url !== 'string' || !/^https:\/\//.test(r.url)) r = { opened: false, code: 'key_not_a_link' };
    else {
      // backup: the lock did not confirm, so the line says not done, with the API's short code
      if (r.backup) await finish(failed, /^[a-z_0-9]{2,40}$/.test(r.why ?? '') ? r.why : 'adapter_failed');
      else await finish('opened', 'link_page');
      await deps.alert(g.owner_user_id ?? null, r.backup
        ? { title: NO_ANSWER_TITLE, body: `${who} got the door page as the backup, ${manilaTime(deps.now())}.` }
        : { title: 'Front door page opened', body: `${who} opened the door page from the Staff app, ${manilaTime(deps.now())}.` });
      const inApp = await deps.frameable(r.url).catch(() => false);
      return json({ ok: true, opened: false, code: 'link_page', open_url: r.url, in_app: inApp === true, ...(r.backup ? { backup: true } : {}) });
    }
  }
  const code = /^[a-z_0-9]{2,40}$/.test(r.code) ? r.code : 'adapter_failed';
  const done = lock ? r.locked === true : r.opened;
  await finish(done ? (lock ? 'locked' : 'opened') : failed, code);
  await deps.alert(g.owner_user_id ?? null, done
    ? { title: lock ? 'Front door locked' : 'Front door opened', body: `${lock ? 'Locked' : 'Opened'} by ${who} from the Staff app, ${manilaTime(deps.now())}.` }
    : NO_ANSWER.test(code) // no answer: the lock may still have moved
      ? { title: NO_ANSWER_TITLE, body: `${who} pressed ${lock ? 'Lock' : 'Unlock'}, ${manilaTime(deps.now())}.` }
      : { title: notDone, body: `${who} pressed the door button, but the door did not ${lock ? 'lock' : 'open'}. ${manilaTime(deps.now())}.` });
  return json({ ok: true, opened: r.opened, ...(lock ? { locked: done } : {}), code });
}
