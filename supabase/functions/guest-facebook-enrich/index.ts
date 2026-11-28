// guest-facebook-enrich v1: see logic.ts. verify_jwt = false (pg_net sends no JWT); the x-cascade-cron-secret check is the gate.
// BUNDLES _shared/guest-chat-parse.ts (the parsers messenger-concierge/booking.ts re-exports), _shared/facebook-graph.ts, _shared/cron-auth.ts.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { participantName } from '../_shared/facebook-graph.ts';
import { handleEnrich, json, type Deps } from './logic.ts';

function realDeps(): Deps | null {
  const url = Deno.env.get('SUPABASE_URL'), service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !service) return null;
  const db = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  return {
    cronSecret: Deno.env.get('CASCADE_CRON_SHARED_SECRET'),
    async target(bookingId) {
      const { data, error } = await db.rpc('guest_facebook_target_v1', { p_booking_id: bookingId });
      if (error || !data) throw new Error('target');
      return data;
    },
    async thread(psid) {
      const { data } = await db.from('concierge_threads').select('history, booking_flow').eq('psid', psid).maybeSingle();
      return data ? { history: Array.isArray(data.history) ? data.history : [], booking_flow: data.booking_flow ?? null } : null;
    },
    fbName: (psid) => participantName(psid, Deno.env.get('META_PAGE_TOKEN') ?? ''),
    async enrich(bookingId, facts) {
      const { data, error } = await db.rpc('guest_facebook_enrich_v1', { p_booking_id: bookingId, p_facts: facts });
      return { result: error ? null : data, error: !!error };
    },
    now: () => new Date(),
    log: (line) => console.log(line),
  };
}

Deno.serve(async (req: Request) => {
  const deps = realDeps();
  if (!deps && req.method === 'POST') return json({ ok: false, error: 'enrich_unavailable' }, 503);
  return handleEnrich(req, deps ?? ({} as Deps));
});
