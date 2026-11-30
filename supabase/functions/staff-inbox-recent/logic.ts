// staff-inbox-recent (Cassy inbox, 2026-11-30): Honey's limited inbox. POST {} -> { ok, rows: [{ thread_key, channel, first_name, stay, checkin_date,
// checkout_date, need, reason, last_at, turns }] }: the five recent guests by stay dates (rule in PLAN.md "Five-recent rule", computed by the
// service-role RPC s_inbox_recent_raw_v1), first name only, turns masked (e-mails, links, numbers of 7+ digits, money), 500 characters a turn, 6 turns
// a row, `need` from the shared replyNeed. Airbnb rows carry guest turns only. The caller is gated with the caller's own token
// (current_staff_authorized('read_guest_inbox_limited')) BEFORE any service-role read. All I/O comes in through Deps; rules are tested without a network.
// Owner Inbox Airbnb tab (3.4.68): POST { scope: 'airbnb' } -> { ok, scope: 'airbnb', rows }: every stored Airbnb stay (_shared/cascade-core/inbox-airbnb-owner.ts,
// at most 50), owner / admin only (authorizeOwner, also BEFORE any service-role read). Any other body is the five-recent request above.
import { bearerToken, StaffAuthError, staffAuthResponse } from '../_shared/staff-auth.ts';
import { publicRow, type RecentRow } from '../_shared/cascade-core/inbox-recent.ts';

export const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

export interface Deps {
  /** Resolves when the caller holds read_guest_inbox_limited; throws StaffAuthError (401 / 403 / 503) otherwise. */
  authorize(req: Request): Promise<void>;
  /** The masked five-recent rows (service role). Throws on a failed read. */
  rows(now: Date): Promise<RecentRow[]>;
  /** Resolves for an active owner or admin; throws StaffAuthError (401 / 403 / 503) otherwise. */
  authorizeOwner(req: Request): Promise<void>;
  /** The owner's Airbnb rows (service role). Throws on a failed read. */
  airbnbRows(now: Date): Promise<RecentRow[]>;
  now(): Date;
  logError(line: string): void;
}

export function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { ...CORS, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
}

/** A client that carries the caller's own token. */
export interface CallerClient {
  auth: { getUser(token: string): PromiseLike<{ data: { user: unknown }; error: unknown }> };
  rpc(fn: string, args: Record<string, unknown>): PromiseLike<{ data: unknown; error: unknown }>;
}

/** Owner / admin only, the same test as guest-reply-draft's full access: the caller's own token, auth.getUser, then current_staff_active (so a revoked session is refused). */
export async function authorizeOwner(req: Request, callerFor: (token: string) => CallerClient): Promise<void> {
  const token = bearerToken(req);
  const caller = callerFor(token);
  const { data, error } = await caller.auth.getUser(token);
  if (error || !data.user) throw new StaffAuthError(401, 'invalid_or_expired_session');
  const { data: full, error: fullError } = await caller.rpc('current_staff_active', { p_roles: ['owner', 'admin'] });
  if (fullError || full !== true) throw new StaffAuthError(403, 'staff_access_denied');
}

export async function handleInboxRecent(req: Request, deps: Deps): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (req.method !== 'POST') return json({ ok: false, error: 'method_not_allowed' }, 405);
  // Only a JSON object that says scope 'airbnb' changes the request; no body, bad JSON or anything else is the five-recent one.
  const body = await req.json().catch(() => null);
  const airbnb = !!body && typeof body === 'object' && !Array.isArray(body) && body.scope === 'airbnb';
  try { await (airbnb ? deps.authorizeOwner(req) : deps.authorize(req)); } catch (e) {
    const r = staffAuthResponse(e, CORS);
    if (r) return r;
    deps.logError(JSON.stringify({ fn: 'staff_inbox_recent_auth_failed', error: e instanceof Error ? e.name : typeof e }));
    return json({ ok: false, error: 'staff_access_denied' }, 403);
  }
  try {
    const rows = await (airbnb ? deps.airbnbRows(deps.now()) : deps.rows(deps.now()));
    return json({ ok: true, ...(airbnb ? { scope: 'airbnb' } : {}), rows: rows.map(publicRow) });
  } catch (e) {
    // The error class only: a message can carry guest text.
    deps.logError(JSON.stringify({ fn: 'staff_inbox_recent_failed', error: e instanceof Error ? e.name : typeof e }));
    return json({ ok: false, error: 'inbox_unavailable' }, 502);
  }
}

