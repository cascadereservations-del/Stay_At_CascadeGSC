// notify-airbnb-block v1 (Dec 22, 2026): see logic.ts for the order of events.
// verify_jwt is off, like notify-staff-supply: the caller is the database (airbnb_block_push_v1, x-cascade-cron-secret from the vault) or a
// service-role bearer; anything else is a 401. Secrets by name: SUPABASE_SERVICE_ROLE_KEY (built in), CASCADE_CRON_SHARED_SECRET,
// VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT. Needs migration 20270129000000_airbnb_block_alert.sql.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { cronSecretMatches } from '../_shared/cron-auth.ts';
import { sendPush, vapidFromEnv } from '../_shared/C_webpush.ts';
import { alertsLive } from '../_shared/alert-levels.ts';
import { run, type Gap, type Message, type Sub } from './logic.ts';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
const authorized = (req: Request): boolean =>
  cronSecretMatches(Deno.env.get('CASCADE_CRON_SHARED_SECRET'), req.headers.get('x-cascade-cron-secret')) ||
  cronSecretMatches(SERVICE_ROLE, (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '') || null);

Deno.serve(withObservability({ functionName: 'notify-airbnb-block', route: 'ops' }, async (req) => {
  if (req.method !== 'POST') return new Response('method_not_allowed', { status: 405 });
  if (!authorized(req)) return new Response('unauthorized', { status: 401 });
  const db = createClient(SUPABASE_URL, SERVICE_ROLE, { auth: { persistSession: false } });
  const vapid = vapidFromEnv((k) => Deno.env.get(k));
  const out = await run({
    gaps: async () => { const { data, error } = await db.rpc('airbnb_block_gaps_v1'); if (error) { console.error('airbnb_block_gaps_v1 failed:', error.code); return null; } return (data ?? []) as Gap[]; },
    recipients: async () => { const { data, error } = await db.rpc('staff_push_inbox_recipients_v1'); if (error) { console.error('staff_push_inbox_recipients_v1 failed:', error.code); return null; } return (data ?? []) as Sub[]; },
    alertsLive: () => alertsLive(db),
    today: () => new Date(Date.now() + 8 * 3_600_000).toISOString().slice(0, 10),
    claim: async (key) => { const { data, error } = await db.rpc('staff_push_claim_v1', { p_key: key }); if (error) { console.error('staff_push_claim_v1 failed:', error.code); return null; } return data === true; },
    push: vapid ? (s: Sub, m: Message) => sendPush(s, m, vapid, { nowSec: Math.floor(Date.now() / 1000) }) : null,
    deleteSub: async (id) => { await db.from('staff_push_subscriptions').delete().eq('id', id); },
    log: (m) => console.warn(m),
  });
  console.log('airbnb_block_run', JSON.stringify(out));
  return Response.json({ ok: true, ...out });
}));
