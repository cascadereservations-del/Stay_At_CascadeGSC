// reply-coach / deps.ts: the real caller check and model call. Auth is host-reply's (the inbox Send path): an active owner or admin
// by current_staff_active, called with the caller's own JWT so a revoked session is refused. The model call is one OpenRouter
// chat request on Cascade's guest key (CASCADE_OPENROUTER_BOT_KEY) with the model, JSON mode and Gemini 3 settings that
// _shared/cascade-core/providers.ts uses, copied rather than imported: chatJson takes no per-call model and returns no model or
// tokens, and editing _shared would change every importer's bundle. Usage goes through the shared recordUsage (one llm_usage line
// and row per call: model and tokens, never the texts).
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { recordUsage } from '../_shared/cascade-core/usage.ts';
import type { Deps, ModelReply } from './coach.ts';

const TITLE = 'reply_coach';
const AUTH_TIMEOUT_MS = 5000;
const env = (k: string) => Deno.env.get(k) ?? '';
/** REPLY_COACH_MODEL, else the live guest model (CASCADE_OPENROUTER_MODEL), else providers.ts's default for it. */
export const coachModel = () => env('REPLY_COACH_MODEL') || env('CASCADE_OPENROUTER_MODEL') || 'google/gemini-3.6-flash';
const gemini3 = (m: string) => m.startsWith('google/gemini-3');

export async function callModel(system: string, question: string, timeoutMs: number): Promise<ModelReply> {
  const key = env('CASCADE_OPENROUTER_BOT_KEY');
  const model = coachModel(), g3 = gemini3(model);
  const row = { provider: 'openrouter' as const, model, title: TITLE, tier: 'coach' };
  if (!key) { recordUsage({ ...row, ok: false, error: 'no_key' }); throw new Error('no_key'); }
  let r: Response;
  try {
    r = await fetch('https://openrouter.ai/api/v1/chat/completions', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${key}`, 'X-Title': 'Cascade reply coach' },
      body: JSON.stringify({
        model, messages: [{ role: 'system', content: system }, { role: 'user', content: question }],
        temperature: 0.3, max_tokens: 600 + (g3 ? 300 : 0), response_format: { type: 'json_object' },
        ...(g3 ? { reasoning: { effort: 'minimal' } } : {}),
      }),
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (e) { recordUsage({ ...row, ok: false, error: `openrouter_${(e as Error)?.name ?? 'fetch_error'}` }); throw e; }
  if (!r.ok) { await r.body?.cancel().catch(() => {}); recordUsage({ ...row, ok: false, error: `openrouter_${r.status}` }); throw new Error(`openrouter_${r.status}`); }
  const j = await r.json();
  const u = j?.usage, cut = j?.choices?.[0]?.finish_reason === 'length';
  const used = typeof j?.model === 'string' && j.model ? j.model : model;
  recordUsage({ ...row, model: used, input: u?.prompt_tokens, output: u?.completion_tokens, cached: u?.prompt_tokens_details?.cached_tokens, cost_usd: u?.cost, ...(cut ? { error: 'openrouter_truncated' } : {}) });
  if (cut) throw new Error('openrouter_truncated');
  return { text: String(j?.choices?.[0]?.message?.content ?? ''), model: used };
}

export function realDeps(): Deps | null {
  const url = Deno.env.get('SUPABASE_URL'), anon = Deno.env.get('SUPABASE_ANON_KEY');
  if (!url || !anon) return null;
  return {
    async authenticate(token) {
      const caller = createClient(url, anon, {
        global: { headers: { Authorization: `Bearer ${token}` }, fetch: (input, init) => fetch(input, { ...init, signal: AbortSignal.timeout(AUTH_TIMEOUT_MS) }) }, // both auth calls give up after 5 s (a refusal, never a hang)
        auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      });
      const { data, error } = await caller.auth.getUser(token);
      if (error || !data.user) return false;
      const { data: allowed, error: accessError } = await caller.rpc('current_staff_active', { p_roles: ['owner', 'admin'] });
      return !accessError && allowed === true;
    },
    callModel,
    now: () => Date.now(),
  };
}
