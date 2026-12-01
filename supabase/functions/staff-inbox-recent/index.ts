// staff-inbox-recent v1 (Cassy inbox, 2026-11-30): Honey's limited inbox, the five recent guests, masked. verify_jwt = true; the gate is
// current_staff_authorized('read_guest_inbox_limited') with the caller's own token (requireStaffAccess), BEFORE the service-role read of
// s_inbox_recent_raw_v1. Rules and tests: logic.ts and _shared/cascade-core/inbox-recent.ts. It BUNDLES _shared/cascade-core/{inbox-recent,reply-need}.ts
// and messenger-concierge/policy.ts: a change to any of them redeploys this function too (check-deploy-drift.mjs). Read-only; nothing is sent or written.
// Owner Inbox Airbnb tab (3.4.68): { scope: 'airbnb' } is owner / admin only (current_staff_active, caller token, BEFORE the service-role read of airbnb_guest_messages);
// it also bundles _shared/cascade-core/inbox-airbnb-owner.ts, shared with guest-reply-draft.
// No cooldown, on purpose: both reads are staff-gated and bounded, and an in-memory cooldown does not survive edge isolates, so none is built.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { requireStaffAccess, StaffAuthError } from '../_shared/staff-auth.ts';
import { INBOX_PROPERTY_ID, loadRecentRows } from '../_shared/cascade-core/inbox-recent.ts';
import { loadAirbnbOwnerRows } from '../_shared/cascade-core/inbox-airbnb-owner.ts';
import { authorizeOwner, handleInboxRecent, json, type Deps } from './logic.ts';

function realDeps(): Deps | null {
  const url = Deno.env.get('SUPABASE_URL');
  const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !service) return null;
  const db = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  return {
    async authorize(req) { await requireStaffAccess(req, 'read_guest_inbox_limited', INBOX_PROPERTY_ID); },
    rows: (now) => loadRecentRows(db, now),
    async authorizeOwner(req) {
      const anon = Deno.env.get('SUPABASE_ANON_KEY');
      if (!anon) throw new StaffAuthError(503, 'staff_auth_unavailable');
      await authorizeOwner(req, (token) => createClient(url, anon, { global: { headers: { Authorization: `Bearer ${token}` } }, auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } }));
    },
    airbnbRows: (now) => loadAirbnbOwnerRows(db, now),
    now: () => new Date(),
    logError: (line) => console.error(line),
  };
}

Deno.serve(async (req: Request) => {
  const deps = realDeps();
  if (!deps && req.method === 'POST') return json({ ok: false, error: 'inbox_unavailable' }, 503);
  return handleInboxRecent(req, deps ?? ({} as Deps));
});

