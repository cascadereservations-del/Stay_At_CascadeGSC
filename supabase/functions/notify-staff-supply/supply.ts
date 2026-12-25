// notify-staff-supply v1 (s136): the Web Push for supply reminders. The database writes public.supply_reminders rows (a staff reminder, a critical
// item hitting zero, the day-before-arrival check, the 07:00 newly-low and still-to-buy checks, the Sunday count) and then posts their ids here with
// net.http_post and the vault cron secret. Everything this needs arrives through `SupplyDeps`, so the order of events is unit-tested without a network.
//   1. read the rows by id; rows already pushed, or not due yet (quiet hours), are left alone (a not-due row gets push_status back to null so the 07:00 job sends it).
//   2. group the rows into one push per property, kind and (for staff and arrival) ref.
//   3. read the phones: owners/admins (staff_push_inbox_recipients_v1) for staff, daily_low, proposed_stale; everyone (staff_push_notice_recipients_v1) for
//      arrival, critical_out, sunday_count. None: nothing is claimed.
//   4. claim every row once (staff_push_claim_v1 'supply:<id>'); rows already claimed are dropped from the push.
//   5. Web Push to every phone. One retry for a transient answer; a 404 or 410 deletes that subscription.
//   6. stamp pushed_at / push_status on the rows.
// The lock-screen text carries item names only (up to 3, then "and N more"), never the note, a staff name or an amount.
// s137: three event kinds (item_request_new, item_request_resolved, prep_ask) carry their own audience on the row: audience 'roles' (audience_roles, plus to_user,
// never skip_user; staff_push_role_recipients_v1) and their own words (push_title, push_body), composed and redacted by the database (s137 migration). One push per row.
// s137 Addendum A: two hand-off kinds, prep_laundry_ready (laundry tells the cleaner side the linens and pack are ready) and prep_tell_laundry (the cleaner side tells
// laundry what is short), go the same way; ref is the stay key. No staff member's name is ever on the lock screen (the database writes role words only).
// s137 review: when the s137 columns cannot be read (the fallback read), an event row is left unstamped for a retry, never stamped no_recipients.
// staff_alerts_20270207 (owner, 24 Dec 2026): while the staff-alerts job runs, stock that is low, still to buy or to count, a list that changed and extra items
// that are done only show in the app and in the admins' 8 AM line (stamped 'in_app', never pushed); a critical item that ran out goes to admins and supplies;
// the day-before question also says what is low, so there is one push at 4 PM and not two.
import type { PushResult } from '../_shared/C_webpush.ts';

export type Sub = { id: string; endpoint: string; p256dh: string; auth: string };
export type SupplyKind = 'staff' | 'critical_out' | 'arrival' | 'daily_low' | 'sunday_count' | 'proposed_stale' | EventKind;
/** s137: one push per row, to the roles the row names. */
export type EventKind = 'item_request_new' | 'item_request_resolved' | 'prep_ask' | HandoffKind;
/** s137 Addendum A: the hand-off pushes (prep_handoff_v1). */
export type HandoffKind = 'prep_laundry_ready' | 'prep_tell_laundry';
export const HANDOFF_KINDS: readonly HandoffKind[] = ['prep_laundry_ready', 'prep_tell_laundry'];
export const EVENT_KINDS: readonly EventKind[] = ['item_request_new', 'item_request_resolved', 'prep_ask', ...HANDOFF_KINDS];
export const KINDS: readonly SupplyKind[] = ['staff', 'critical_out', 'arrival', 'daily_low', 'sunday_count', 'proposed_stale', ...EVENT_KINDS];
export type ReminderRow = {
  id: string; property_id: string; item_id: string | null; kind: SupplyKind; ref: string | null;
  created_at: string; push_due_at: string | null; pushed_at: string | null;
  /** s137 event rows only (absent on a database without the s137 columns). */
  audience_roles?: string[] | null; to_user?: string | null; skip_user?: string | null; push_title?: string | null; push_body?: string | null;
};
export type Message = { title: string; body: string; url: string; tag: string };

export const SUPPLY_TITLE = 'Cascade';
export const SUPPLY_URL = './#stock';
export const SUPPLY_TAG = 'supply';
export const MAX_IDS = 100;
/** A row is due when push_due_at is at most this far ahead (clock skew between the database and the edge). */
export const DUE_SLACK_MS = 60_000;
const NAME_MAX = 40;
export const TITLE_MAX = 60;
export const BODY_MAX = 160;
// r5 (2026-12-21): 'supplies' is the role, 'laundry' its old value; an audience naming either reaches accounts of both values.
export const ROLES: readonly string[] = ['owner', 'admin', 'finance', 'inspector', 'cleaner', 'maintenance', 'supplies', 'laundry'];
const SUPPLIES_SIDE: readonly string[] = ['supplies', 'laundry'];

/** Owners and admins, every active staff phone of the property, or (s137) the roles the row names. */
export type Audience = 'admins' | 'everyone' | 'roles';
export const AUDIENCE: Record<SupplyKind, Audience> = {
  staff: 'admins', daily_low: 'admins', proposed_stale: 'admins',
  arrival: 'everyone', critical_out: 'everyone', sunday_count: 'everyone',
  item_request_new: 'roles', item_request_resolved: 'roles', prep_ask: 'roles',
  prep_laundry_ready: 'roles', prep_tell_laundry: 'roles',
};
export const isEvent = (k: SupplyKind): k is EventKind => (EVENT_KINDS as readonly string[]).includes(k);

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/** Parses {reminder_ids:[uuid]}; the reason is a short code, never an echo of the input. Duplicates collapse. */
export function parseBody(raw: unknown): { ok: true; ids: string[] } | { ok: false; reason: string } {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return { ok: false, reason: 'bad_request' };
  const ids = (raw as Record<string, unknown>).reminder_ids;
  if (!Array.isArray(ids) || ids.length === 0 || ids.length > MAX_IDS) return { ok: false, reason: 'bad_reminder_ids' };
  if (!ids.every((x) => typeof x === 'string' && UUID.test(x))) return { ok: false, reason: 'bad_reminder_ids' };
  return { ok: true, ids: [...new Set((ids as string[]).map((x) => x.toLowerCase()))] };
}

const cleanTo = (s: string, max: number): string => {
  const t = s.replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/\s+/g, ' ').trim();
  return t.length > max ? t.slice(0, max - 1).trimEnd() + '…' : t;
};
const clean = (s: string): string => cleanTo(s, NAME_MAX);

/** "A", "A, B", "A, B, C", "A, B, C and 2 more" (the same words as supply_names_v1 in the database). */
export function namesText(names: string[]): string {
  const n = names.map(clean).filter(Boolean);
  return n.length <= 3 ? n.join(', ') : `${n.slice(0, 3).join(', ')} and ${n.length - 3} more`;
}

const count = (n: number) => `${n} item${n === 1 ? '' : 's'}`;

/** The lock-screen sentence for one push. `n` counts the rows, for the Sunday count and when a name is missing. */
export function bodyFor(kind: SupplyKind, names: string[], n: number): string {
  const list = namesText(names);
  const what = list || count(n);
  switch (kind) {
    case 'staff': return `Running low: ${what}`;
    case 'critical_out': return list ? `${list} ${names.length === 1 ? 'is' : 'are'} out` : `${count(n)} ${n === 1 ? 'is' : 'are'} out`;
    case 'arrival': return `Guests arrive tomorrow. Low: ${what}`;
    case 'daily_low': return `Newly low: ${what}`;
    case 'sunday_count': return `${count(n)} ${n === 1 ? 'needs' : 'need'} a count this week`;
    case 'proposed_stale': return `Still to buy: ${what}`;
    case 'item_request_new': return 'New item request';
    case 'item_request_resolved': return 'Your item request was answered';
    case 'prep_ask': return 'What are you preparing for the next guest?';
    case 'prep_laundry_ready': return 'Linens and pack ready for the next guest';
    case 'prep_tell_laundry': return 'Some items are short for the next guest';
  }
}

export const messageFor = (kind: SupplyKind, names: string[], n: number): Message =>
  ({ title: SUPPLY_TITLE, body: bodyFor(kind, names, n), url: SUPPLY_URL, tag: SUPPLY_TAG });

const STAY_KEY = /^[0-9A-Za-z_-]{1,80}$/;
/** s137: the words the database composed (cleaned again here), a plain fallback when a field is empty. prep_ask opens the Ask sheet (?ask=<stay key>). */
export function eventMessage(r: ReminderRow): Message {
  const kind = r.kind as EventKind;
  const title = cleanTo(String(r.push_title ?? ''), TITLE_MAX) || SUPPLY_TITLE;
  const body = cleanTo(String(r.push_body ?? ''), BODY_MAX) || bodyFor(kind, [], 1);
  const byStay = kind === 'prep_ask' || kind === 'prep_laundry_ready' || kind === 'prep_tell_laundry';
  const key = r.ref && (byStay ? STAY_KEY.test(r.ref) : UUID.test(r.ref)) ? r.ref : null;
  if (kind === 'prep_ask') return { title, body, url: key ? `./?ask=${encodeURIComponent(key)}#home` : './#home', tag: key ? `prep-ask:${key}` : 'prep-ask' };
  if (kind === 'prep_laundry_ready' || kind === 'prep_tell_laundry') {
    const t = kind === 'prep_laundry_ready' ? 'prep-ready' : 'prep-short';
    return { title, body, url: './#home', tag: key ? `${t}:${key}` : t };
  }
  return { title, body, url: './#home', tag: key ? `item-request:${key.toLowerCase()}` : 'item-request' };
}

/** s137: the roles a row names (known roles only, sorted, no repeats; r5: supplies and laundry go together), its one extra person and its one excluded person. */
export function eventAudience(r: ReminderRow): { roles: string[]; to: string | null; skip: string | null } {
  const named = (Array.isArray(r.audience_roles) ? r.audience_roles : []).filter((x) => typeof x === 'string' && ROLES.includes(x));
  const roles = [...new Set(named.some((x) => SUPPLIES_SIDE.includes(x)) ? [...named, ...SUPPLIES_SIDE] : named)].sort();
  const u = (x: unknown) => (typeof x === 'string' && UUID.test(x) ? x.toLowerCase() : null);
  return { roles, to: u(r.to_user), skip: u(r.skip_user) };
}

/** Only in the app while the staff-alerts job runs. A "Prepare list changed" row is an item_request_new whose ref is a stay, not a request id. */
export const inAppOnly = (r: ReminderRow): boolean =>
  ['staff', 'daily_low', 'proposed_stale', 'sunday_count', 'arrival', 'item_request_resolved'].includes(r.kind) || (r.kind === 'item_request_new' && !UUID.test(r.ref ?? ''));

export const claimKey = (id: string): string => `supply:${id}`;

/** One push per property and kind; staff and arrival also split by ref (one reminder call, one stay); an s137 event row is its own push. Order follows the rows. */
export function groupRows(rows: ReminderRow[]): ReminderRow[][] {
  const groups = new Map<string, ReminderRow[]>();
  for (const r of rows) {
    const k = isEvent(r.kind) ? `event|${r.id}` : `${r.property_id}|${r.kind}|${r.kind === 'staff' || r.kind === 'arrival' ? r.ref ?? '' : ''}`;
    const g = groups.get(k);
    if (g) g.push(r); else groups.set(k, [r]);
  }
  return [...groups.values()];
}

export type Stamp = { pushed_at: string | null; push_status: string | null };

export type SupplyDeps = {
  nowMs: () => number;
  /** The rows by id. null = the read failed. */
  reminders: (ids: string[]) => Promise<ReminderRow[] | null>;
  /** item id -> name. null = the read failed (the push still goes, with a count instead of names). */
  itemNames: (ids: string[]) => Promise<Record<string, string> | null>;
  /** shopping row id -> item_name, for proposed_stale (ref = the shopping row id). null = the read failed. */
  shoppingNames: (ids: string[]) => Promise<Record<string, string> | null>;
  recipients: () => Promise<Sub[] | null>;
  noticeRecipients: (propertyId: string) => Promise<Sub[] | null>;
  /** s137: active staff of the property in these roles, plus toUser, never skipUser. */
  roleRecipients: (propertyId: string, roles: string[], toUser: string | null, skipUser: string | null) => Promise<Sub[] | null>;
  /** staff_alerts: the staff-alerts job is running. Optional: absent = false, everything is pushed as before. */
  alertsLive?: () => Promise<boolean>;
  /** Names of the items at or under their level, for the day-before question. null = the read failed. */
  lowNames?: (propertyId: string) => Promise<string[] | null>;
  claim: (key: string) => Promise<boolean | null>;
  stamp: (ids: string[], s: Stamp) => Promise<boolean>;
  deleteSub: (id: string) => Promise<void>;
  touchSub: (id: string) => Promise<void>;
  /** null when the VAPID secrets are not set: nothing is sent. */
  push: ((s: Sub, m: Message) => Promise<PushResult>) | null;
  log: (msg: string) => void;
};

export type GroupOutcome = { kind: SupplyKind; rows: number; status: string; sent: number; gone: number; failed: number; subscriptions: number };
export type SupplyOutcome = { ok: boolean; reason?: string; skipped?: string; rows: number; not_due: number; already_pushed: number; no_s137_columns: number; groups: GroupOutcome[] };

/** s137: an event row read without the s137 columns (the fallback read: the database or its API cache does not have them yet) has no audience or words. */
export const missingEventCols = (r: ReminderRow): boolean => isEvent(r.kind) && !('audience_roles' in r);

export async function runSupply(ids: string[], d: SupplyDeps): Promise<SupplyOutcome> {
  const out: SupplyOutcome = { ok: true, rows: 0, not_due: 0, already_pushed: 0, no_s137_columns: 0, groups: [] };
  const read = await d.reminders(ids);
  if (read === null) return { ...out, ok: false, reason: 'rpc_failed' };
  const rows = read.filter((r) => KINDS.includes(r.kind)).sort((a, b) => a.created_at < b.created_at ? -1 : a.created_at > b.created_at ? 1 : a.id < b.id ? -1 : 1);
  out.rows = rows.length;
  if (!rows.length) return { ...out, skipped: 'not_found' };
  const now = d.nowMs();
  const fresh = rows.filter((r) => r.pushed_at == null);
  out.already_pushed = rows.length - fresh.length;
  // s137: an event row read without its columns is left unstamped (push_status null, not claimed) so a later call or sweep sends it once the columns are readable,
  // instead of stamping it no_recipients for want of an audience.
  const blind = fresh.filter(missingEventCols);
  out.no_s137_columns = blind.length;
  if (blind.length) { d.log(`supply push: ${blind.length} s137 row(s) read without the s137 columns, left for a retry`); await d.stamp(blind.map((r) => r.id), { pushed_at: null, push_status: null }); }
  const ready = fresh.filter((r) => !blind.includes(r));
  let due = ready.filter((r) => r.push_due_at == null || Date.parse(r.push_due_at) <= now + DUE_SLACK_MS);
  const later = ready.filter((r) => !due.includes(r));
  out.not_due = later.length;
  if (later.length) await d.stamp(later.map((r) => r.id), { pushed_at: null, push_status: null }); // the 07:00 job picks these up
  const live = due.length ? await d.alertsLive?.() ?? false : false;
  const quiet = live ? due.filter(inAppOnly) : [];
  if (quiet.length) {
    await d.stamp(quiet.map((r) => r.id), { pushed_at: new Date(now).toISOString(), push_status: 'in_app' }); // stamped, so no later sweep sends them
    due = due.filter((r) => !quiet.includes(r));
    if (!due.length) return { ...out, skipped: 'in_app' };
  }
  if (!due.length) return { ...out, skipped: blind.length ? 'no_s137_columns' : later.length ? 'not_due' : 'already_pushed' };
  if (!d.push) {
    await d.stamp(due.map((r) => r.id), { pushed_at: null, push_status: 'push_not_configured' });
    return { ...out, skipped: 'push_not_configured' };
  }

  const itemIds = [...new Set(due.map((r) => r.item_id).filter((x): x is string => !!x))];
  const staleRefs = [...new Set(due.filter((r) => r.kind === 'proposed_stale' && r.ref && UUID.test(r.ref)).map((r) => r.ref!.toLowerCase()))];
  const items = itemIds.length ? await d.itemNames(itemIds) : {};
  const shop = staleRefs.length ? await d.shoppingNames(staleRefs) : {};
  if (items === null || shop === null) d.log('supply push: a name read failed, sending counts');
  const nameOf = (r: ReminderRow): string | null =>
    (r.kind === 'proposed_stale' && r.ref ? shop?.[r.ref.toLowerCase()] : undefined) ?? (r.item_id ? items?.[r.item_id] : undefined) ?? null;

  const subsCache = new Map<string, Sub[] | null>();
  for (const g of groupRows(due)) {
    const kind = g[0].kind;
    const res: GroupOutcome = { kind, rows: g.length, status: '', sent: 0, gone: 0, failed: 0, subscriptions: 0 };
    out.groups.push(res);
    let subs: Sub[] | null;
    if (AUDIENCE[kind] === 'roles' || (live && kind === 'critical_out')) {
      const a = kind === 'critical_out' ? { roles: ['admin', 'supplies'], to: null, skip: null } : eventAudience(g[0]);
      const aud = `roles:${g[0].property_id}|${a.roles.join(',')}|${a.to ?? ''}|${a.skip ?? ''}`;
      if (!subsCache.has(aud)) subsCache.set(aud, a.roles.length || a.to ? await d.roleRecipients(g[0].property_id, a.roles, a.to, a.skip) : []);
      subs = subsCache.get(aud)!;
    } else {
      const aud = AUDIENCE[kind] === 'admins' ? 'admins' : `everyone:${g[0].property_id}`;
      if (!subsCache.has(aud)) subsCache.set(aud, AUDIENCE[kind] === 'admins' ? await d.recipients() : await d.noticeRecipients(g[0].property_id));
      subs = subsCache.get(aud)!;
    }
    if (subs === null) { res.status = 'rpc_failed'; out.ok = false; out.reason = 'rpc_failed'; await d.stamp(g.map((r) => r.id), { pushed_at: null, push_status: 'rpc_failed' }); continue; } // no automatic retry (the 07:00 sweep skips daytime rows): stamp the failure so it shows
    res.subscriptions = subs.length;
    if (!subs.length) { res.status = 'no_recipients'; await d.stamp(g.map((r) => r.id), { pushed_at: null, push_status: 'no_recipients' }); continue; }

    const mine: ReminderRow[] = [], taken: ReminderRow[] = [];
    let claimFailed = false;
    for (const r of g) {
      const c = await d.claim(claimKey(r.id));
      if (c === null) { claimFailed = true; break; }
      (c ? mine : taken).push(r);
    }
    if (claimFailed) { res.status = 'rpc_failed'; out.ok = false; out.reason = 'rpc_failed'; if (mine.length) await d.stamp(mine.map((r) => r.id), { pushed_at: null, push_status: 'failed' }); continue; }
    if (taken.length) await d.stamp(taken.map((r) => r.id), { pushed_at: null, push_status: 'already_sent' });
    if (!mine.length) { res.status = 'already_sent'; continue; }

    const names = [...new Set(mine.map(nameOf).filter((x): x is string => !!x))];
    const message = isEvent(kind) ? eventMessage(mine[0]) : messageFor(kind, names, mine.length);
    if (live && kind === 'prep_ask') {
      const low = namesText(await d.lowNames?.(g[0].property_id) ?? []);
      if (low) message.body = cleanTo(`${message.body} Low: ${low}.`, BODY_MAX);
    }
    for (const s of subs) {
      try {
        let p = await d.push(s, message);
        if (!p.ok && p.transient) p = await d.push(s, message); // one retry, never more
        if (p.ok) { res.sent++; await d.touchSub(s.id); }
        else if (p.gone) { res.gone++; await d.deleteSub(s.id); }
        else res.failed++;
      } catch (err) {
        res.failed++;
        d.log(`supply push: a send threw (${String((err as Error)?.message ?? err).slice(0, 80)})`);
      }
    }
    res.status = res.sent ? 'sent' : 'failed';
    await d.stamp(mine.map((r) => r.id), { pushed_at: res.sent ? new Date(d.nowMs()).toISOString() : null, push_status: res.status });
  }
  return out;
}

export const CORS_H = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, x-client-info, content-type, x-cascade-cron-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const reply = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status, headers: { ...CORS_H, 'Content-Type': 'application/json' } });

/** The whole request: preflight, method, caller (cron secret or the service-role bearer, both constant-time), body, then runSupply. */
export async function handle(req: Request, o: { authorized: (req: Request) => boolean; deps: SupplyDeps }): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_H });
  if (req.method !== 'POST') return reply({ ok: false, reason: 'method_not_allowed' }, 405);
  if (!o.authorized(req)) return reply({ ok: false, reason: 'unauthorized' }, 401);
  const parsed = parseBody(await req.json().catch(() => null));
  if (!parsed.ok) return reply({ ok: false, reason: parsed.reason }, 400);
  const out = await runSupply(parsed.ids, o.deps);
  return reply(out, out.ok ? 200 : 502);
}
