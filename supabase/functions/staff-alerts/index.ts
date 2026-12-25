// staff-alerts (DRAFT, staff_alerts_20270207): every 5 minutes (pg_cron staff-alerts-5m) tells the right phones what needs a person now, and again until someone
// takes it. See run.ts for the order of events; the rules are in the database (staff_alerts_tick_v1).
// verify_jwt is off (config.toml): the caller is the cron job (x-cascade-cron-secret) or a service-role bearer, both constant-time; anything else is a 401.
// Secrets by name: SUPABASE_SERVICE_ROLE_KEY (built in), CASCADE_CRON_SHARED_SECRET, VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT, TELEGRAM_BOT_TOKEN,
// TELEGRAM_FINANCE_CHAT_ID. The answer carries counts only.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { cronOrServiceAuthorized } from '../_shared/cron-auth.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { sendPush, vapidFromEnv } from '../_shared/C_webpush.ts';
import { type Report, runAlerts, type Sub, type Tick } from './run.ts';

const reply = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });

Deno.serve(withObservability({ functionName: 'staff-alerts', route: 'ops' }, async (req: Request) => {
  if (req.method !== 'POST') return reply(405, { ok: false, error: 'method_not_allowed' });
  const env = (k: string) => Deno.env.get(k);
  if (!cronOrServiceAuthorized(req, env('CASCADE_CRON_SHARED_SECRET'), env('SUPABASE_SERVICE_ROLE_KEY'))) return reply(401, { ok: false, error: 'unauthorized' });
  const db = createClient(env('SUPABASE_URL')!, env('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const beat = heartbeat(db, 'staff-alerts-5m');
  const vapid = vapidFromEnv(env), tg = env('TELEGRAM_BOT_TOKEN'), chat = env('TELEGRAM_FINANCE_CHAT_ID');
  const call = async <T>(fn: string, args: Record<string, unknown>): Promise<T | null> => {
    const { data, error } = await db.rpc(fn, args);
    if (error) { console.error(`${fn} failed:`, error.code); return null; }
    return data as T;
  };
  await beat('started');
  try {
    const out = await runAlerts({
      tick: () => call<Tick>('staff_alerts_tick_v1', {}),
      report: (r) => call<Report>('staff_alerts_report_v1', { p_results: r }),
      recipients: (to, userId) => call<Sub[]>('staff_alert_recipients_v1', { p_to: to, p_user_id: userId }),
      push: vapid ? (s, m, o) => sendPush(s, m, vapid, { nowSec: Math.floor(Date.now() / 1000), ttl: o.ttl, urgent: o.urgent }) : null,
      deleteSub: async (id) => { await db.from('staff_push_subscriptions').delete().eq('id', id); },
      telegram: async (text) => {
        if (!tg || !chat) { console.error('staff alerts: Telegram is not set'); return false; }
        try {
          const r = await fetch(`https://api.telegram.org/bot${tg}/sendMessage`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ chat_id: chat, text, disable_web_page_preview: true }), signal: AbortSignal.timeout(10_000) });
          await r.body?.cancel().catch(() => {});
          return r.ok;
        } catch { return false; }
      },
      log: (m) => console.warn(m),
    });
    await beat(out.ok ? 'succeeded' : 'failed', out.ok ? null : 'STAFF_ALERTS_' + String(out.error).toUpperCase());
    return reply(out.ok ? 200 : 502, out);
  } catch (e) {
    console.error('staff alerts threw:', e instanceof Error ? e.name : 'unknown');
    await beat('failed', 'STAFF_ALERTS_THREW');
    return reply(500, { ok: false, error: 'failed' });
  }
}));
