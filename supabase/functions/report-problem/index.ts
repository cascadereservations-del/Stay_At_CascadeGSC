// report-problem v1 (r6 set B): see problem.ts. Deploy with JWT verification on (the default); the database checks who may report.
// Secrets by name: SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (built in; service role only signs the photo link),
// TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID (the team OPS group, as submit-cleaning).
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { handle, type Deps, type Saved } from './problem.ts';

const URL_ = Deno.env.get('SUPABASE_URL') ?? '';
const ANON = Deno.env.get('SUPABASE_ANON_KEY') ?? '';
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
const TG_TOKEN = Deno.env.get('TELEGRAM_BOT_TOKEN') ?? '';
const TG_CHAT = Deno.env.get('TELEGRAM_CHAT_ID') ?? '';

// The same call as submit-cleaning's tgPost: one Bot API call, 20 s, the failure logged and returned, never thrown.
async function tgPost(method: string, body: Record<string, unknown>): Promise<{ ok: boolean; reason?: string }> {
  try {
    const resp = await fetch(`https://api.telegram.org/bot${TG_TOKEN}/${method}`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ chat_id: TG_CHAT, ...body }), signal: AbortSignal.timeout(20_000),
    });
    if (!resp.ok) {
      const t = await resp.text().catch(() => '');
      console.warn(`tgPost ${method} failed ${resp.status}:`, t.slice(0, 200));
      return { ok: false, reason: `HTTP ${resp.status}` };
    }
    return { ok: true };
  } catch (err) {
    console.warn(`tgPost ${method} threw:`, String(err).slice(0, 200));
    return { ok: false, reason: String(err).slice(0, 200) };
  }
}

const deps: Deps = {
  save: async (token, b) => {
    const db = createClient(URL_, ANON, { global: { headers: { Authorization: `Bearer ${token}` } }, auth: { persistSession: false, autoRefreshToken: false } });
    const { data, error } = await db.rpc('staff_problem_report_v1', {
      p_property_id: b.propertyId, p_text: b.text, p_blocks: b.blocks, p_photo_path: b.photoPath, p_key: b.key,
    });
    return { data: (data ?? null) as Saved | null, error };
  },
  sign: async (path) => {
    const db = createClient(URL_, SERVICE, { auth: { persistSession: false } });
    const { data } = await db.storage.from('cleaning-photos').createSignedUrl(path, 900);
    return data?.signedUrl ?? null;
  },
  post: TG_TOKEN && TG_CHAT ? tgPost : null,
};

Deno.serve(withObservability({ functionName: 'report-problem', route: 'ops' }, async (req) => {
  if (!URL_ || !ANON) return new Response(JSON.stringify({ ok: false, error: 'unavailable' }), { status: 503, headers: { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*' } });
  return await handle(req, deps);
}));
