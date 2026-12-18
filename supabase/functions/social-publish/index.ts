// social-publish v1 (s137, social posts Phase A): every 15 minutes (pg_cron social-publish-15m -> social_cron_v1 -> net.http_post with the vault cron secret)
// it publishes the approved, due posts of the Cascade house: Instagram first, then the Facebook Page. Only posts an owner or admin approved in the Staff app
// are ever sent (social_due_v1). While app_settings.social.publish_live is false or META_SOCIAL_TOKEN is empty, due posts only get "waiting_for_meta".
// verify_jwt is off, like notify-staff-supply: the caller is the database (x-cascade-cron-secret) or a service-role bearer; anything else is a 401.
// Secrets by name: SUPABASE_SERVICE_ROLE_KEY (built in), CASCADE_CRON_SHARED_SECRET, META_SOCIAL_TOKEN (a Page token with instagram_content_publish and
// pages_manage_posts); optional META_PAGE_ID (default the Page id messenger-concierge uses). Rules and tests: logic.ts, logic.test.ts.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { cronOrServiceAuthorized } from '../_shared/cron-auth.ts';
import { DEFAULT_PAGE_ID, handle } from './logic.ts';
import { makeDeps, makeGraph } from './deps.ts';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';

const authorized = (req: Request): boolean => cronOrServiceAuthorized(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'), SERVICE_ROLE);

Deno.serve(withObservability({ functionName: 'social-publish', route: 'ops' }, (req) => {
  const db = createClient(SUPABASE_URL, SERVICE_ROLE, { auth: { persistSession: false } });
  const token = Deno.env.get('META_SOCIAL_TOKEN') ?? '';
  const page = Deno.env.get('META_PAGE_ID') ?? '';
  const pageId = /^[0-9]{5,30}$/.test(page) ? page : DEFAULT_PAGE_ID;
  return handle(req, { authorized, deps: makeDeps({ db, graph: token ? makeGraph(token) : null, pageId, nowMs: () => Date.now() }) });
}));
