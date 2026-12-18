// entry-unlock v1 (2026-12-18): the Staff app's front door button. Rules and order of events: logic.ts; the lock calls: adapters.ts.
// verify_jwt = true; the caller is re-checked with their own token (requireStaffAccess read_operations) BEFORE any service-role call.
// Secrets by name only: SUPABASE_SERVICE_ROLE_KEY, SUPABASE_ANON_KEY (built in), TTLOCK_UNLOCK_<KEY> (one eKey link per key; the key names are read from these names),
// later TTLOCK_CLIENT_ID, TTLOCK_CLIENT_SECRET, TTLOCK_USERNAME, TTLOCK_PASSWORD, TTLOCK_LOCK_ID (TTLOCK_API_BASE optional), and for the alerts
// VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT, TELEGRAM_BOT_TOKEN, TELEGRAM_FINANCE_CHAT_ID. None of their values is ever logged or returned.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { requireStaffAccess } from '../_shared/staff-auth.ts';
import { sendPush, vapidFromEnv } from '../_shared/C_webpush.ts';
import { handle, json } from './logic.ts';
import { makeDeps } from './deps.ts';

Deno.serve(async (req: Request) => {
  const url = Deno.env.get('SUPABASE_URL'), service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'), anon = Deno.env.get('SUPABASE_ANON_KEY');
  if (req.method === 'POST' && (!url || !service || !anon)) return json({ ok: false, error: 'unavailable' }, 503);
  const env = (k: string) => Deno.env.get(k);
  const db = url && service ? createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } }) : null;
  const vapid = vapidFromEnv(env);
  return handle(req, makeDeps({
    db,
    anonClient: () => createClient(url!, anon!, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } }),
    requireStaff: (r) => requireStaffAccess(r, 'read_operations', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'),
    env,
    envNames: () => Object.keys(Deno.env.toObject()),
    fetch: (i, init) => fetch(i, init),
    push: vapid ? (s, m) => sendPush(s, m, vapid, { nowSec: Math.floor(Date.now() / 1000) }) : null,
  }));
});
