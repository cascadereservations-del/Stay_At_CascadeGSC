// social-draft / deps.ts (s137): the database side, the library fetch and the model call, behind DraftDeps so a test can assert the exact table, RPC
// names and argument keys. The service role inserts and reads public.social_posts (select, insert granted by the s137 migration) and reads the
// owner/admin phones the way notify-staff-supply does (staff_push_inbox_recipients_v1, staff_push_claim_v1).
// The model call is reply-coach's route, copied rather than imported: one OpenRouter chat request on Cascade's guest key (CASCADE_OPENROUTER_BOT_KEY),
// JSON mode, the Gemini 3 settings, usage through the shared recordUsage (model and tokens, never the text).
import { recordUsage } from '../_shared/cascade-core/usage.ts';
import { DEFAULT_LIBRARY_URL, type DraftDeps, HOUSE_PROPERTY_ID, type Message, type PushResult, type Sub, type UsedPhoto } from './logic.ts';

// deno-lint-ignore no-explicit-any
export type DbLike = { rpc: (fn: string, args?: Record<string, unknown>) => PromiseLike<{ data: any; error: { code?: string } | null }>; from: (t: string) => any };
export type Env = (k: string) => string | undefined;
/** The abort signal of a request that may take at most `ms` (a test passes one that never fires, so no timer outlives it). */
export type Timeout = (ms: number) => AbortSignal | undefined;
const realTimeout: Timeout = (ms) => AbortSignal.timeout(ms);

const TITLE = 'social_draft';
const LIBRARY_TIMEOUT_MS = 8000;
/** SOCIAL_DRAFT_MODEL, else the live guest model (CASCADE_OPENROUTER_MODEL), else providers.ts's default for it. */
export const draftModel = (env: Env) => env('SOCIAL_DRAFT_MODEL') || env('CASCADE_OPENROUTER_MODEL') || 'google/gemini-3.6-flash';
const gemini3 = (m: string) => m.startsWith('google/gemini-3');

export function makeCallModel(env: Env, fetcher: typeof fetch = fetch, timeout: Timeout = realTimeout): DraftDeps['callModel'] {
  return async (system, question, timeoutMs) => {
    const key = env('CASCADE_OPENROUTER_BOT_KEY') ?? '';
    const model = draftModel(env), g3 = gemini3(model);
    const row = { provider: 'openrouter' as const, model, title: TITLE, tier: 'social' };
    if (!key) { recordUsage({ ...row, ok: false, error: 'no_key' }); throw new Error('no_key'); }
    let r: Response;
    try {
      r = await fetcher('https://openrouter.ai/api/v1/chat/completions', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${key}`, 'X-Title': 'Cascade social draft' },
        body: JSON.stringify({
          model, messages: [{ role: 'system', content: system }, { role: 'user', content: question }],
          temperature: 0.7, max_tokens: 400 + (g3 ? 300 : 0), response_format: { type: 'json_object' },
          ...(g3 ? { reasoning: { effort: 'minimal' } } : {}),
        }),
        signal: timeout(timeoutMs),
      });
    } catch (e) { recordUsage({ ...row, ok: false, error: `openrouter_${(e as Error)?.name ?? 'fetch_error'}` }); throw new Error('timeout'); }
    if (!r.ok) { await r.body?.cancel().catch(() => {}); recordUsage({ ...row, ok: false, error: `openrouter_${r.status}` }); throw new Error(`openrouter_${r.status}`); }
    const j = await r.json();
    const u = j?.usage, cut = j?.choices?.[0]?.finish_reason === 'length';
    const used = typeof j?.model === 'string' && j.model ? j.model : model;
    recordUsage({ ...row, model: used, input: u?.prompt_tokens, output: u?.completion_tokens, cached: u?.prompt_tokens_details?.cached_tokens, cost_usd: u?.cost, ...(cut ? { error: 'openrouter_truncated' } : {}) });
    if (cut) throw new Error('openrouter_truncated');
    return { text: String(j?.choices?.[0]?.message?.content ?? ''), model: used };
  };
}

export function makeDeps(o: {
  db: DbLike; env: Env; nowMs: () => number; push: ((s: Sub, m: Message) => Promise<PushResult>) | null; fetcher?: typeof fetch; timeout?: Timeout;
}): DraftDeps {
  const { db, env } = o, fetcher = o.fetcher ?? fetch, timeout = o.timeout ?? realTimeout;
  return {
    nowMs: o.nowMs,
    weekExists: async (week) => {
      const { data, error } = await db.from('social_posts').select('id').eq('property_id', HOUSE_PROPERTY_ID).eq('week_start', week).limit(1);
      if (error) { console.error('social_posts read failed:', error.code); return null; }
      return (data ?? []).length > 0;
    },
    library: async () => {
      const url = env('SOCIAL_LIBRARY_URL') || DEFAULT_LIBRARY_URL;
      if (!url.startsWith('https://')) return null;
      try {
        const r = await fetcher(url, { headers: { Accept: 'application/json' }, signal: timeout(LIBRARY_TIMEOUT_MS) });
        if (!r.ok) { await r.body?.cancel().catch(() => {}); console.error('library fetch failed:', r.status); return null; }
        return await r.json();
      } catch { console.error('library fetch failed: network'); return null; }
    },
    usedPhotos: async () => {
      const { data, error } = await db.from('social_posts').select('photo_key,week_start').eq('property_id', HOUSE_PROPERTY_ID).order('week_start', { ascending: false }).limit(30);
      if (error) { console.error('social_posts read failed:', error.code); return null; }
      return (data ?? []) as UsedPhoto[];
    },
    callModel: makeCallModel(env, fetcher, timeout),
    insert: async (p) => {
      const { data, error } = await db.from('social_posts').insert(p).select('id').single();
      if (error) {
        if (error.code === '23505') return 'exists';
        console.error('social_posts insert failed:', error.code);
        return null;
      }
      return typeof data?.id === 'string' ? data.id : null;
    },
    recipients: async () => {
      const { data, error } = await db.rpc('staff_push_inbox_recipients_v1');
      if (error) { console.error('staff_push_inbox_recipients_v1 failed:', error.code); return null; }
      return (data ?? []) as Sub[];
    },
    claim: async (key) => {
      const { data, error } = await db.rpc('staff_push_claim_v1', { p_key: key });
      if (error) { console.error('staff_push_claim_v1 failed:', error.code); return null; }
      return data === true;
    },
    push: o.push,
    deleteSub: async (id) => { await db.from('staff_push_subscriptions').delete().eq('id', id); },
    touchSub: async (id) => { await db.from('staff_push_subscriptions').update({ last_ok_at: new Date(o.nowMs()).toISOString() }).eq('id', id); },
    log: (m) => console.warn(m),
  };
}
