// staff-inbox-recent (Cassy inbox, 2026-11-30): Honey's limited inbox. POST {} -> { ok, rows: [{ thread_key, channel, first_name, stay, checkin_date,
// checkout_date, need, reason, last_at, turns }] }: the five recent guests by stay dates (rule in PLAN.md "Five-recent rule", computed by the
// service-role RPC s_inbox_recent_raw_v1), first name only, turns masked (e-mails, links, numbers of 7+ digits, money), 500 characters a turn, 6 turns
// a row, `need` from the shared replyNeed. Airbnb rows carry guest turns only. The caller is gated with the caller's own token
// (current_staff_authorized('read_guest_inbox_limited')) BEFORE any service-role read. All I/O comes in through Deps; rules are tested without a network.
import { staffAuthResponse } from '../_shared/staff-auth.ts';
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
  now(): Date;
  logError(line: string): void;
}

export function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { ...CORS, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
}

export async function handleInboxRecent(req: Request, deps: Deps): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (req.method !== 'POST') return json({ ok: false, error: 'method_not_allowed' }, 405);
  try { await deps.authorize(req); } catch (e) {
    const r = staffAuthResponse(e, CORS);
    if (r) return r;
    deps.logError(JSON.stringify({ fn: 'staff_inbox_recent_auth_failed', error: e instanceof Error ? e.name : typeof e }));
    return json({ ok: false, error: 'staff_access_denied' }, 403);
  }
  try {
    const rows = await deps.rows(deps.now());
    return json({ ok: true, rows: rows.slice(0, 5).map(publicRow) });
  } catch (e) {
    // The error class only: a message can carry guest text.
    deps.logError(JSON.stringify({ fn: 'staff_inbox_recent_failed', error: e instanceof Error ? e.name : typeof e }));
    return json({ ok: false, error: 'inbox_unavailable' }, 502);
  }
}

