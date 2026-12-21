// admin-ask-cassy v1 (2026-12-21). The Admin app's "Ask Cassy" screen (mockup BoatPiSSARijEqpttB8dHX, approved Dec 21).
// Owner and admin accounts only. Read-only: Cassy gets the six read tools from cascade-core and no write tool,
// so nothing can be logged, scheduled or changed from this screen. Stateless: no chat history is stored.
// Same model chain as telegram-cassy (chatTools), so every call is logged in llm_usage.
// Secrets: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, the CASCADE_* model keys telegram-cassy already uses,
//   ASK_CASSY_DAILY_CAP (optional, default 60). Deploy with JWT verification on (the default); the function checks the role itself.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { chatTools } from '../_shared/cascade-core/providers.ts';
import { TOOL_DECLS, runTool, manilaToday } from '../_shared/cascade-core/tools.ts';
import { parseReport } from '../_shared/cascade-core/format.ts';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

// Where each read tool gets its data, for the "From ..." line under an answer.
export const SOURCE_OF: Record<string, string> = {
  stays: 'Bookings', guest_stays: 'Bookings', guest_history: 'Guests',
  low_stock: 'Inventory', inventory_report: 'Inventory', period_metrics: 'KPIs',
};
export function sourcesOf(calls: string[] = []): string[] {
  return [...new Set(calls.map((c) => SOURCE_OF[c]).filter(Boolean))];
}
// A request to change something gets a fixed answer and no model call (mockup state "asked to change").
export function asksToChange(q: string): boolean {
  return /^\s*(please\s+)?(log|add|record|create|delete|remove|cancel|change|update|edit|set|move|book|schedule|send|mark|approve|refund|pay)\b/i.test(q);
}
export const READ_ONLY_REPLY = 'Cassy can only look things up, so nothing was changed. Make the change on its own screen.';

const VOICE = (today: string) => `You are Cassy, the operations assistant for Cascade Hideaway, a one-unit boutique Airbnb in General Santos City, Philippines. You answer an owner or admin inside the Admin app.
Today (Manila): ${today}. Currency PHP. Dates as "Sat 20 Sep", never YYYY-MM-DD in the answer.
A stay is always stated with its dates; a count alone is not an answer.
Asked when the unit is next free: call stays with to = today + 30 days and state its first_open_night ("Free from Fri 2 Oct"; null = nothing free in that window).
You can only read. You have no tool that changes anything. If asked to change, log, send or delete something, say you can only look things up and that nothing was changed.
Answer only from tool results. If a tool has no data, say so plainly; never estimate or invent.
If a tool returns an error, say "I could not read <what>" and stop.
Call only the tools the question needs.
Reply in the language of the question (English, Tagalog, Bisaya or Taglish), warm and direct.
FINAL ANSWER FORMAT: return only JSON {"decision": "<one line answer>", "lines": ["<at most 5 short lines with the facts behind it>"], "action": "<one action doable in under two minutes, or empty>"}.`;

async function claim(db: any, today: string): Promise<boolean> {
  const cap = Number(Deno.env.get('ASK_CASSY_DAILY_CAP') || 60);
  const key = `ask_cassy_${today}`;
  const { data } = await db.from('app_settings').select('value').eq('key', key).maybeSingle();
  const used = Number(data?.value ?? 0) || 0;
  if (used >= cap) return false;
  await db.from('app_settings').upsert({ key, value: String(used + 1) });
  return true;
}

if (import.meta.main) Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (req.method !== 'POST') return json({ ok: false, error: 'method_not_allowed' }, 405);
  const url = Deno.env.get('SUPABASE_URL'), key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !key) return json({ ok: false, error: 'unavailable' }, 503);

  const m = /^Bearer\s+(\S+)$/i.exec(req.headers.get('authorization') ?? '');
  if (!m) return json({ ok: false, error: 'authentication_required' }, 401);
  const db = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: who, error: whoErr } = await db.auth.getUser(m[1]);
  if (whoErr || !who.user) return json({ ok: false, error: 'invalid_or_expired_session' }, 401);
  const { data: actor } = await db.from('staff_access_profiles').select('role, disabled_at').eq('user_id', who.user.id).maybeSingle();
  if (!actor || actor.disabled_at || !['owner', 'admin'].includes(actor.role)) return json({ ok: false, error: 'staff_access_denied' }, 403);

  let body: any; try { body = await req.json(); } catch { return json({ ok: false, error: 'bad_json' }, 400); }
  const question = String(body?.question ?? '').trim().slice(0, 500);
  if (!question) return json({ ok: false, error: 'question_required' }, 400);
  const asOf = new Date().toISOString();
  if (asksToChange(question)) return json({ ok: true, readOnly: true, decision: READ_ONLY_REPLY, lines: [], action: '', sources: [], asOf });

  const today = manilaToday();
  if (!(await claim(db, today))) return json({ ok: false, error: 'daily_cap_reached' }, 429);
  const t0 = Date.now();
  try {
    const res = await chatTools({
      system: VOICE(today), history: [], question, tools: TOOL_DECLS, title: 'Cascade Ask Cassy', tier: 'full', maxRounds: 3, maxTokens: 700,
      run: async (name: string, args: Record<string, unknown>) => {
        if (!TOOL_DECLS.some((t) => t.name === name)) return { error: 'not allowed' }; // read tools only
        return await runTool(db, name, args).catch((e) => { console.error('tool_failed', JSON.stringify({ name, error: String(e).slice(0, 300) })); return { error: `${name} unavailable` }; });
      },
    });
    const r = parseReport(res.text);
    console.log('ask_cassy_turn', JSON.stringify({ from: who.user.id, role: actor.role, tools: res.toolCalls, provider: res.provider, model: res.model, ms: Date.now() - t0 }));
    return json({ ok: true, readOnly: false, decision: r.decision, lines: r.lines, action: r.action, sources: sourcesOf(res.toolCalls), asOf });
  } catch (e) {
    console.error('ask_cassy_failed', String(e).slice(0, 300));
    return json({ ok: false, error: 'model_unavailable' }, 502);
  }
});
