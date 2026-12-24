// door-codes (DRAFT, door_codes_20270206): every 5 minutes (pg_cron door-codes-5m) keeps the guest door codes in step with the bookings and the lock.
// See run.ts for the order of events. It writes to the lock ONLY when app_settings door_codes.lock_writes is true (off until the owner's yes after the
// lock proof), and then only adds, changes and deletes timed guest codes. It never opens the door.
// verify_jwt is off (config.toml): the caller is the cron job (x-cascade-cron-secret) or a service-role bearer, both constant-time; anything else is a 401.
// Secrets by name: SUPABASE_SERVICE_ROLE_KEY (built in), CASCADE_CRON_SHARED_SECRET, TTLOCK_CLIENT_ID, TTLOCK_CLIENT_SECRET, TTLOCK_USERNAME, TTLOCK_PASSWORD,
// optional TTLOCK_LOCK_ID and TTLOCK_API_BASE. The answer carries counts only.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { cronOrServiceAuthorized } from '../_shared/cron-auth.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { makeDeps } from './deps.ts';
import { runDoorCodes } from './run.ts';

const JSON_H = { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' };
const reply = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: JSON_H });

Deno.serve(withObservability({ functionName: 'door-codes', route: 'ops' }, async (req: Request) => {
  if (req.method !== 'POST') return reply(405, { ok: false, error: 'method_not_allowed' });
  const env = (k: string) => Deno.env.get(k);
  if (!cronOrServiceAuthorized(req, env('CASCADE_CRON_SHARED_SECRET'), env('SUPABASE_SERVICE_ROLE_KEY'))) return reply(401, { ok: false, error: 'unauthorized' });
  const db = createClient(env('SUPABASE_URL')!, env('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const beat = heartbeat(db, 'door-codes-5m');
  await beat('started');
  try {
    const out = await runDoorCodes(makeDeps(db, env, (i, o) => fetch(i, o), () => Date.now()));
    await beat(out.ok ? 'succeeded' : 'failed', out.ok ? null : 'DOOR_CODES_FAILED');
    return reply(out.ok ? 200 : 502, out);
  } catch (e) {
    console.error('guest codes job threw:', e instanceof Error ? e.name : 'unknown');
    await beat('failed', 'DOOR_CODES_THREW');
    return reply(500, { ok: false, error: 'failed' });
  }
}));
