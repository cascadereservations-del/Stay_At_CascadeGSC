// missed-cleaning-alert v1
// Triggered daily by pg_cron at 00:00 UTC (= 08:00 Manila time).
// Finds checkouts in the last fortnight with no cleaning report recorded.
// Sends alert to OPS Telegram group only — guest name and dates only, zero financial data.
//
// DB dependency: public.get_missed_cleanings(p_property_id uuid, p_lookback int).
// v2 (2026-09-12) reads calendar_events rather than airbnb_reservations, so a
// DIRECT booking's checkout finally raises an alert, and it looks back a window
// instead of only at yesterday -- a gap is chased until a report arrives.
// verify_jwt: false — internal cron-triggered function, no user auth needed.
// v3 (stay_times_fees_20270117): the check-out line carries the time: the stay's own (marked late check-out), else the house time.
// v4 (cleaning_alert_cron_sig): every POST needs x-cascade-cron-secret (constant-time, cronAuthFailure); it was open to any caller,
// and each call can send OPS Telegram alerts and open Follow-ups tasks. Fails closed when CASCADE_CRON_SHARED_SECRET is unset.
// The pg_cron job sends the secret read from Vault cascade_cron_shared_secret at run time (migration 20270118000000).
// v5 (cleaning_alert_cron_sig): a signed POST whose body is exactly {"probe":true} answers 200 {"ok":true,"probe":true} and does
// nothing else (no client, heartbeat, RPC or Telegram). The release sends it through pg_net with the Vault secret to prove the
// Edge secret and the Vault secret match. It is read only AFTER the cron gate, so an unsigned probe is still a 401. Any other
// use of "probe" (another value, extra keys, a ?probe query) is a 400 and runs nothing, so a near-miss never sends real alerts.

import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { buildMissedCleaningText, manilaDateDaysAgo, missedCleaningStep } from './cadence.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { cronAuthFailure } from '../_shared/cron-auth.ts';
import { withHeader } from '../_shared/cascade-core/format.ts'; // v3 (session 26): 🔴 ALERT first line
import { loadCheckoutText } from '../_shared/cascade-core/stay-times.ts';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...CORS, 'Content-Type': 'application/json' },
  });
}

async function tgSend(token: string, chatId: string, text: string): Promise<boolean> {
  const resp = await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
    method:  'POST',
    headers: { 'Content-Type': 'application/json' },
    body:    JSON.stringify({ chat_id: chatId, text, parse_mode: 'Markdown' }),
    signal:  AbortSignal.timeout(15_000),
  });
  if (!resp.ok) {
    const t = await resp.text().catch(() => '');
    console.warn(`tgSend failed ${resp.status}:`, t);
  }
  return resp.ok;
}

// 'probe' for a body of exactly {"probe":true}; 'bad' for any other use of probe (body key or query); 'none' otherwise.
async function probeKind(req: Request): Promise<'probe' | 'bad' | 'none'> {
  if (new URL(req.url).searchParams.has('probe')) return 'bad';
  let raw = '';
  try { raw = await req.text(); } catch { return 'none'; }
  if (!raw.trim()) return 'none';
  let body: unknown;
  try { body = JSON.parse(raw); } catch { return 'none'; }
  if (body === null || typeof body !== 'object' || Array.isArray(body) || !Object.prototype.hasOwnProperty.call(body, 'probe')) return 'none';
  const keys = Object.keys(body as Record<string, unknown>);
  return keys.length === 1 && (body as Record<string, unknown>).probe === true ? 'probe' : 'bad';
}

function fmtDate(dateStr: string): string {
  if (!dateStr) return '\u2014';
  const d = new Date(dateStr + 'T00:00:00');
  return d.toLocaleDateString('en-PH', { month: 'short', day: 'numeric', year: 'numeric' });
}

Deno.serve(withObservability({ functionName: 'missed-cleaning-alert', route: 'ops' }, async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  // v4: checked before any client, heartbeat, RPC or Telegram call.
  const denied = cronAuthFailure(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'));
  if (denied) return denied;
  // v5: the no-op probe, after the gate and before anything else.
  const probe = await probeKind(req);
  if (probe === 'probe') return json({ ok: true, probe: true });
  if (probe === 'bad') return json({ ok: false, error: 'bad_probe' }, 400);

  try {
    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
      { auth: { persistSession: false } }
    );

    const hb = heartbeat(supabase, 'missed-cleaning-alert');
    await hb('started');
    const TG_TOKEN   = Deno.env.get('TELEGRAM_BOT_TOKEN');
    const TG_CHAT_ID = Deno.env.get('TELEGRAM_CHAT_ID'); // OPS group ONLY

    if (!TG_TOKEN || !TG_CHAT_ID) {
      console.error('[missed-cleaning] Missing TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID');
      return json({ ok: false, error: 'Missing env vars' }, 500);
    }

    // Fetch property ID
    const { data: prop } = await supabase
      .from('properties')
      .select('id')
      .limit(1)
      .maybeSingle();
    const propertyId: string | null = prop?.id ?? null;

    if (!propertyId) {
      console.error('[missed-cleaning] No property found');
      return json({ ok: false, error: 'No property' }, 500);
    }

    // Call DB function — checkouts in the lookback window with no report filed
    const { data: missed, error } = await supabase
      .rpc('get_missed_cleanings', { p_property_id: propertyId });

    if (error) {
      console.error('[missed-cleaning] RPC error:', error);
      return json({ ok: false, error: error.message }, 500);
    }

    const rows = (missed ?? []) as Array<{
      guest_name:    string | null;
      checkin_date:  string;
      checkout_date: string;
      source:        string | null;
      days_overdue:  number;
    }>;

    console.log(`[missed-cleaning] ${rows.length} checkout(s) still without a report`);

    // D-218: a task whose checkout is still inside the lookback and no longer reported had its report filed.
    const { error: closeErr } = await supabase.rpc('system_task_close_missing_v1', {
      p_source_kind: 'missed_cleaning',
      p_still_open:  rows.map((r) => r.checkout_date),
      p_since:       manilaDateDaysAgo(13),
      p_note:        'Closed automatically: the cleaning report for this checkout is now on file.',
    });
    if (closeErr) throw new Error('system_task_close_missing_v1: ' + closeErr.message);

    if (rows.length === 0) {
      await hb('succeeded');
      return json({ ok: true, missed: 0 });
    }

    // One Telegram message per missing report (OPS group, no financial data)
    for (const r of rows) {
      const guest    = r.guest_name || 'Guest name not on the calendar';
      const checkin  = fmtDate(r.checkin_date);
      const checkout = fmtDate(r.checkout_date);
      const days     = Number(r.days_overdue ?? 0);

      // D-218: day 1 alerts, day 3 reminds once, from day 4 it is one Follow-ups task - never a daily message.
      const step = missedCleaningStep(days);
      if (step === 'silent') continue;
      if (step === 'task') {
        const { error: taskErr } = await supabase.rpc('system_task_open_v1', {
          p_property_id: propertyId,
          p_source_kind: 'missed_cleaning',
          p_source_ref:  r.checkout_date,
          p_title:       `Cleaning report missing: ${guest}, checkout ${checkout}`,
          p_detail:      `No cleaning report was filed for this checkout (check-in ${checkin}). OPS was told on day 1 and day 3. ` +
                         `File it in the checklist with the stay picker, and this task closes itself.`,
          p_priority:    'normal',
        });
        if (taskErr) throw new Error('system_task_open_v1: ' + taskErr.message);
        continue;
      }

      const checkoutAt = await loadCheckoutText(supabase, propertyId, r.checkout_date);
      const text = buildMissedCleaningText(step as 'alert' | 'remind', days, guest, checkin, `${checkout}, ${checkoutAt}`);

      // SPEC-17 (D-212): an alert Telegram refused is a failed run, so job-heartbeat-monitor says so.
      if (!(await tgSend(TG_TOKEN, TG_CHAT_ID, withHeader('alert', `missed cleaning ${days}d`, text)))) throw new Error('TELEGRAM_SEND_FAILED');
    }

    await hb('succeeded');
    return json({ ok: true, missed: rows.length });

  } catch (err) {
    console.error('[missed-cleaning] fatal:', err);
    try { await heartbeat(createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } }), 'missed-cleaning-alert')('failed', String(err).slice(0, 80)); } catch { /* best-effort */ }
    return json({ ok: false, error: String(err) }, 500);
  }
}));
