// reply-coach v1 (reply coach contract, Lloyd 2026-12-16): the Staff app Inbox "Check before you send" sheet asks it how a manual
// reply could sound more like Cascade. verify_jwt = true; the caller must also be an active owner or admin (deps.ts). Nothing is sent
// to a guest and nothing is written except the llm_usage row. Off from 2027-03-16T15:59:59Z ({ok:false, reason:'ended'}, no model call).
// Request {guest_text <= 2000, reply_text 1..2000, guest_first_name? <= 40, channel 'messenger'|'airbnb'}.
// Response {ok:true, good, tips, suggestion, model} or {ok:false, reason}. Rules, prompt and tests: coach.ts, coach.test.ts.
// Secrets by name: CASCADE_OPENROUTER_BOT_KEY, SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (usage row);
// optional REPLY_COACH_MODEL, CASCADE_OPENROUTER_MODEL.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { withObservability } from '../_shared/observability.ts';
import { handleReplyCoach, json } from './coach.ts';
import { realDeps } from './deps.ts';

Deno.serve(withObservability({ functionName: 'reply-coach', route: 'guest' }, async (req: Request) => {
  const deps = realDeps();
  if (!deps && req.method === 'POST') return json({ ok: false, reason: 'busy' }, 503);
  if (!deps) return handleReplyCoach(req, { authenticate: async () => false, callModel: () => Promise.reject(new Error('off')), now: () => Date.now() });
  return handleReplyCoach(req, deps);
}));
