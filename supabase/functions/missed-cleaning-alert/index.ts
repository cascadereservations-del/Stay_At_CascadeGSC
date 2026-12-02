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

import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { manilaDateDaysAgo, missedCleaningStep } from './cadence.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { withHeader } from '../_shared/cascade-core/format.ts'; // v3 (session 26): 🔴 ALERT first line
import { staffLink } from '../_shared/cascade-core/staff-links.ts';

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

function fmtDate(dateStr: string): string {
  if (!dateStr) return '\u2014';
  const d = new Date(dateStr + 'T00:00:00');
  return d.toLocaleDateString('en-PH', { month: 'short', day: 'numeric', year: 'numeric' });
}

Deno.serve(withObservability({ functionName: 'missed-cleaning-alert', route: 'ops' }, async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });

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

      const urgency = step === 'alert'
        ? '\u26A0\uFE0F *Missed Cleaning Alert*'
        : `\u26A0\uFE0F *Cleaning report still missing \u2014 ${days} days*`;

      const text = [
        urgency,
        `\uD83C\uDFE0 Cascade Hideaway`,
        ``,
        days <= 1
          ? `No cleaning report has been filed for this checkout.`
          : `No cleaning report has been filed for this checkout, ${days} days on.`,
        ``,
        `\uD83D\uDC64 Guest: ${guest}`,
        `\uD83D\uDCE5 Check-in:  ${checkin}`,
        `\uD83D\uDCE4 Check-out: ${checkout}`,
        ``,
        step === 'alert'
          ? `_Please confirm the cleaning was done or log the session in the checklist app. One more reminder on day 3, then it becomes a Follow-ups task; it stops when the report is filed._`
          : `_Last reminder. From tomorrow this is a task in Follow-ups, and it closes itself when the report is filed._`,
        ``,
        `[Open Tasks](${staffLink('tasks')})`,
      ].join('\n');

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
