// social-draft v1 (s137, social posts Phase A): drafts this week's post for the Cascade house every Monday 09:00 Manila (pg_cron social-draft-mon-0900 ->
// social_cron_v1 -> net.http_post with the vault cron secret). One photo from the library, a caption in the Cascade voice, hashtags; then one push
// "New post to approve" to the owner and admin phones. It never publishes: an owner or admin approves in the Staff app, then social-publish posts it.
// verify_jwt is off, like notify-staff-supply: the caller is the database (x-cascade-cron-secret) or a service-role bearer; anything else is a 401.
// Secrets by name: SUPABASE_SERVICE_ROLE_KEY (built in), CASCADE_CRON_SHARED_SECRET, CASCADE_OPENROUTER_BOT_KEY, VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT;
// optional SOCIAL_LIBRARY_URL (default the library.json on GitHub Pages), SOCIAL_DRAFT_MODEL, CASCADE_OPENROUTER_MODEL. Rules and tests: logic.ts, logic.test.ts.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { cronOrServiceAuthorized } from '../_shared/cron-auth.ts';
import { sendPush, vapidFromEnv } from '../_shared/C_webpush.ts';
import { handle, type Message, type Sub } from './logic.ts';
import { makeDeps } from './deps.ts';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
const env = (k: string) => Deno.env.get(k);

const authorized = (req: Request): boolean => cronOrServiceAuthorized(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'), SERVICE_ROLE);

Deno.serve(withObservability({ functionName: 'social-draft', route: 'ops' }, (req) => {
  const db = createClient(SUPABASE_URL, SERVICE_ROLE, { auth: { persistSession: false } });
  const vapid = vapidFromEnv(env);
  const push = vapid ? (s: Sub, m: Message) => sendPush(s, m, vapid, { nowSec: Math.floor(Date.now() / 1000) }) : null;
  return handle(req, { authorized, deps: makeDeps({ db, env, nowMs: () => Date.now(), push }) });
}));
