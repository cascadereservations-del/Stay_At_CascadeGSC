// release-expired-holds v3 (v1 session 26, 2026-09-16, hold-before-pay D-160 #1 / audit plan 5b step 5).
// Hourly via pg_cron. A direct booking request that is still `pending` with no receipt 24 h after
// it was submitted stops blocking the calendar: status -> expired, its calendar_events hold ->
// cancelled, its pending_review income row -> void, one 🟡 ATTENTION card to Finance with the
// guest's contact and a ready-to-send line. The guest e-mail goes through the GAS relay only when
// HOLD_EXPIRY_EMAIL_ACTION names an action the relay implements (it has ackEmail/confirmEmail
// today; the expiry template is Lloyd's to add) - until then the Finance card carries the message.
// ponytail: no per-guest state table; idempotent because the status flips to expired.
// s89: also drains staff_payout_change_notices each run (payout-notices.ts): Finance Telegram + the person's own push.
// s99 (D-348): then report-reminders.ts: the push that asks for the cleaning report on a turnover paid ahead.
// v5 (missing_report_nudge, Dec 23): then the same drain for a check-out with no cleaning report at all (staff_missing_report_nudges_due_v1): every active
// cleaner gets one gentle push at 4:00 pm on the check-out day and one at 8:00 am the next day (the first run after quiet hours), then only the Today card stays. Inert until the SQL is applied.
// v4 (s74 G8): needs x-cascade-cron-secret (the cron sends it from Vault); it was open to any POST. Fails closed when CASCADE_CRON_SHARED_SECRET is unset.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { cronAuthFailure } from '../_shared/cron-auth.ts';
import { withHeader, groups, doSend, autoKeyboard } from '../_shared/cascade-core/format.ts';
import { SITE_URL } from '../_shared/cascade-core/facts.ts';
import { sendPush, vapidFromEnv } from '../_shared/C_webpush.ts';
import { drain } from './payout-notices.ts';
import { drain as drainReminders, missingMessage } from './report-reminders.ts';
import { readPaidSubs, readPaidSubsOrThrow } from '../notify-cleaner-payment/subs.ts';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const TG_TOKEN     = Deno.env.get('TELEGRAM_BOT_TOKEN') ?? '';
const FINANCE_CHAT = Deno.env.get('TELEGRAM_FINANCE_CHAT_ID') ?? '';
const RELAY_URL    = Deno.env.get('EMAIL_RELAY_URL') ?? '';
const RELAY_TOKEN  = Deno.env.get('EMAIL_RELAY_TOKEN') ?? '';
const EMAIL_ACTION = Deno.env.get('HOLD_EXPIRY_EMAIL_ACTION') ?? '';
const PROPERTY_ID  = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
const HOLD_HOURS   = Number(Deno.env.get('HOLD_EXPIRY_HOURS') ?? 24);
const JSON_H       = { 'Content-Type': 'application/json' };

async function tgSend(text: string): Promise<void> {
  if (!TG_TOKEN || !FINANCE_CHAT) return;
  const r = await fetch(`https://api.telegram.org/bot${TG_TOKEN}/sendMessage`, {
    method: 'POST', headers: JSON_H, body: JSON.stringify({ chat_id: FINANCE_CHAT, text, disable_web_page_preview: true, reply_markup: autoKeyboard(text) }), signal: AbortSignal.timeout(15_000),
  }).catch((e) => { console.error('tgSend', String(e)); return null; });
  if (r && !r.ok) console.error('tgSend non-ok', r.status, (await r.text().catch(() => '')).slice(0, 200));
}

const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const dm = (d: string) => { const x = new Date(d.slice(0, 10) + 'T00:00:00Z'); return `${x.getUTCDate()} ${MON[x.getUTCMonth()]}`; };
const peso = (n: unknown) => Number(n ?? 0).toLocaleString('en-PH');

/** s89: payout-change notices (staff_payout_change_notices) -> Finance Telegram + the person's own phones. Never throws, never blocks the hold job. */
// deno-lint-ignore no-explicit-any
async function drainPayoutNotices(db: any, deadlineMs: number): Promise<void> {
  try {
    const vapid = vapidFromEnv((k) => Deno.env.get(k));
    const res = await drain({
      deadlineMs,
      now: () => new Date().toISOString(),
      unsent: async (limit) => {
        // A row older than 7 days is not retried any more: a poisoned row ages out instead of repeating every hour.
        const since = new Date(Date.now() - 7 * 86_400_000).toISOString();
        const { data, error } = await db.from('staff_payout_change_notices').select('id,user_id,finance_text,staff_text,finance_sent_at,staff_sent_at')
          .or('finance_sent_at.is.null,staff_sent_at.is.null').gte('created_at', since).order('created_at', { ascending: true }).limit(limit);
        if (error) { if (error.code === '42P01' || error.code === 'PGRST205') return { rows: [], missing: true }; throw new Error(error.code ?? error.message); }
        return { rows: data ?? [] };
      },
      // At most once: the channel is claimed by this update before anything is sent; only the run that got a row back sends.
      claim: async (id, col, at) => {
        const { data, error } = await db.from('staff_payout_change_notices').update({ [col]: at }).eq('id', id).is(col, null).select('id');
        if (error) throw new Error(error.code ?? error.message);
        return (data ?? []).length > 0;
      },
      release: async (id, col, at) => { await db.from('staff_payout_change_notices').update({ [col]: null }).eq('id', id).eq(col, at); },
      sendFinance: TG_TOKEN && FINANCE_CHAT ? async (text) => {
        const r = await fetch(`https://api.telegram.org/bot${TG_TOKEN}/sendMessage`, { method: 'POST', headers: JSON_H, body: JSON.stringify({ chat_id: FINANCE_CHAT, text, disable_web_page_preview: true }), signal: AbortSignal.timeout(15_000) }).catch(() => null);
        if (r?.ok) return 'sent';
        return r && r.status >= 400 && r.status < 500 && r.status !== 429 ? 'permanent' : 'retry';
      } : null,
      subs: (userId) => readPaidSubs(db, userId),
      push: vapid ? (sub, m) => sendPush(sub, m, vapid, { nowSec: Math.floor(Date.now() / 1000) }) : null,
      deleteSub: async (id) => { await db.from('staff_push_subscriptions').delete().eq('id', id); },
      touchSub: async (id) => { await db.from('staff_push_subscriptions').update({ last_ok_at: new Date().toISOString() }).eq('id', id); },
      log: (m) => console.warn(m),
    });
    if (res.rows) console.log(JSON.stringify({ event: 'payout_notices_drain', ...res }));
  } catch (e) { console.warn('payout notices drain failed:', String(e).slice(0, 120)); }
}

/** s99 (D-348): phone reminders for reports still owed on turnovers paid ahead (report-reminders.ts). Never throws, never blocks the hold job. */
// deno-lint-ignore no-explicit-any
async function drainReportReminders(db: any, deadlineMs: number): Promise<void> {
  try {
    const vapid = vapidFromEnv((k) => Deno.env.get(k));
    const args = (r: { request_id: string; checkout_date: string; stage: number }) => ({ p_request_id: r.request_id, p_checkout_date: r.checkout_date, p_stage: r.stage });
    const res = await drainReminders({
      deadlineMs,
      due: async () => {
        const { data, error } = await db.rpc('staff_report_reminders_due_v1');
        if (error) { if (error.code === '42883' || error.code === 'PGRST202') return { rows: [], missing: true }; throw new Error(error.code ?? error.message); }
        return { rows: Array.isArray(data) ? data : [] };
      },
      claim: async (r) => { const { data, error } = await db.rpc('staff_report_reminder_claim_v1', args(r)); if (error) throw new Error(error.code ?? error.message); return data === true; },
      release: async (r) => { const { error } = await db.rpc('staff_report_reminder_release_v1', args(r)); if (error) throw new Error(error.code ?? error.message); },
      // A failed sent_v1 leaves the claim; after an hour the SQL claim takeover offers it again (one repeat push at worst).
      sent: async (r) => { const { error } = await db.rpc('staff_report_reminder_sent_v1', args(r)); if (error) console.warn('report reminders: sent_v1 failed', error.code ?? error.message); },
      subs: (userId) => readPaidSubsOrThrow(db, userId),
      push: vapid ? (sub, m) => sendPush(sub, m, vapid, { nowSec: Math.floor(Date.now() / 1000) }) : null,
      deleteSub: async (id) => { await db.from('staff_push_subscriptions').delete().eq('id', id); },
      touchSub: async (id) => { await db.from('staff_push_subscriptions').update({ last_ok_at: new Date().toISOString() }).eq('id', id); },
      log: (m) => console.warn(m),
    });
    if (res.groups) console.log(JSON.stringify({ event: 'report_reminders_drain', ...res }));
  } catch (e) { console.warn('report reminders drain failed:', String(e).slice(0, 120)); }
}

/** missing_report_nudge: phone alerts for check-outs with no cleaning report (report-reminders.ts drain, missingMessage). Never throws. */
// deno-lint-ignore no-explicit-any
async function drainMissingNudges(db: any, deadlineMs: number): Promise<void> {
  try {
    const vapid = vapidFromEnv((k) => Deno.env.get(k));
    const args = (r: { checkout_date: string; stage: number; payee_user_id: string }) => ({ p_checkout_date: r.checkout_date, p_stage: r.stage, p_user_id: r.payee_user_id });
    const res = await drainReminders({
      deadlineMs,
      message: missingMessage,
      due: async () => {
        const { data, error } = await db.rpc('staff_missing_report_nudges_due_v1');
        if (error) { if (error.code === '42883' || error.code === 'PGRST202') return { rows: [], missing: true }; throw new Error(error.code ?? error.message); }
        // deno-lint-ignore no-explicit-any
        return { rows: (Array.isArray(data) ? data : []).map((r: any) => ({ request_id: '', ref: '', payee_user_id: r.user_id, checkout_date: r.checkout_date, stage: r.stage, owed_dates: r.owed_dates ?? [r.checkout_date] })) };
      },
      claim: async (r) => { const { data, error } = await db.rpc('staff_missing_report_nudge_claim_v1', args(r)); if (error) throw new Error(error.code ?? error.message); return data === true; },
      release: async (r) => { const { error } = await db.rpc('staff_missing_report_nudge_release_v1', args(r)); if (error) throw new Error(error.code ?? error.message); },
      sent: async (r) => { const { error } = await db.rpc('staff_missing_report_nudge_sent_v1', args(r)); if (error) console.warn('missing nudges: sent_v1 failed', error.code ?? error.message); },
      subs: (userId) => readPaidSubsOrThrow(db, userId),
      push: vapid ? (sub, m) => sendPush(sub, m, vapid, { nowSec: Math.floor(Date.now() / 1000) }) : null,
      deleteSub: async (id) => { await db.from('staff_push_subscriptions').delete().eq('id', id); },
      touchSub: async (id) => { await db.from('staff_push_subscriptions').update({ last_ok_at: new Date().toISOString() }).eq('id', id); },
      log: (m) => console.warn(m.replace('report reminders', 'missing nudges')),
    });
    if (res.groups) console.log(JSON.stringify({ event: 'missing_report_nudges_drain', ...res }));
  } catch (e) { console.warn('missing nudges drain failed:', String(e).slice(0, 120)); }
}

Deno.serve(withObservability({ functionName: 'release-expired-holds', route: 'finance' }, async (req: Request) => {
  if (req.method !== 'POST') return new Response(JSON.stringify({ error: 'method_not_allowed' }), { status: 405, headers: JSON_H });
  const denied = cronAuthFailure(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'));
  if (denied) return denied;
  const db = createClient(SUPABASE_URL, SERVICE_ROLE);
  const hb = heartbeat(db, 'release-expired-holds-hourly');
  await hb('started');
  const dry = new URL(req.url).searchParams.get('dry') === '1';
  const deadlineMs = Date.now() + 140_000; // ML-24: Supabase Free wall clock is 150 s; hold job + both drains share this one deadline
  try {
    // v2 (D-162): only rows that hold a booking_holds row can expire, and only the definer RPC can
    // touch that table. A pay-first request (within 5 days, no hold row) is never expired here,
    // whatever its receipt state. Before the RPC exists this function releases nothing.
    let rows: Array<Record<string, any>> = [];
    if (dry) {
      const { data, error } = await db.from('booking_inquiries')
        .select('id,guest_name,checkin_date,submitted_at').eq('property_id', PROPERTY_ID).eq('source', 'direct').eq('status', 'pending').is('receipt_image_path', null)
        .lt('submitted_at', new Date(Date.now() - HOLD_HOURS * 3_600_000).toISOString());
      if (error) throw new Error(error.message);
      rows = (data ?? []) as Array<Record<string, any>>;
    } else {
      const { data, error } = await db.rpc('expire_booking_holds_v1');
      if (error) throw new Error('expire_booking_holds_v1: ' + error.message);
      rows = (Array.isArray(data) ? data : []) as Array<Record<string, any>>;
    }
    const cutoff = 'booking_holds.expires_at < now()';
    const released: string[] = [];
    for (const b of rows) {
      const ref = 'DIR-' + String(b.id).slice(0, 8).toUpperCase();
      if (dry) { released.push(ref + ' (candidate by age; the RPC decides)'); continue; }
      // Session 56 (SPEC-33 s4, D-264): this line is now e-mailed to the guest, so it carries the Cassy voice and one easy way
      // back - the site, or a reply - instead of "book again at the site and send the receipt right after".
      const guestLine = `Hi ${String(b.guest_name).split(' ')[0]}, we held ${dm(b.checkin_date)}–${dm(b.checkout_date)} at Cascade Hideaway for you for ${HOLD_HOURS} hours, and as the ₱${peso(b.deposit_amount)} payment didn't reach us in that time, the hold has now been released.\n\nIf you'd still like to stay with us, you're welcome to book again at ${SITE_URL}, or simply reply to this message and we'll gladly check the dates and set it up for you again. 🌿`;
      await tgSend(withHeader('attention', `hold expired ${ref}`, groups(
        [`Hold released: ${b.guest_name} · ${dm(b.checkin_date)} → ${dm(b.checkout_date)}`, `₱${peso(b.deposit_amount)} of ₱${peso(b.total_amount)} never arrived`],
        [`👤 ${b.guest_phone}${b.guest_email ? ` · ${b.guest_email}` : ''}`, `🕒 Submitted ${new Date(b.submitted_at).toLocaleString('en-PH', { timeZone: 'Asia/Manila', hour12: false })}`],
        [`✅ Calendar hold cancelled, ledger row voided${EMAIL_ACTION ? ', guest e-mailed' : ''}`, `↩️ Paid by another route? Restore it from the dashboard.`],
        doSend(String(b.guest_name).split(' ')[0], guestLine),
      )));
      if (EMAIL_ACTION && RELAY_URL && RELAY_TOKEN && b.guest_email) {
        await fetch(RELAY_URL, { method: 'POST', headers: JSON_H, signal: AbortSignal.timeout(20_000),
          body: JSON.stringify({ action: EMAIL_ACTION, token: RELAY_TOKEN, ref: ref.slice(4), guest_name: b.guest_name, guest_email: b.guest_email, checkin: b.checkin_date, checkout: b.checkout_date, deposit: b.deposit_amount, hold_hours: HOLD_HOURS, message: guestLine }),
        }).then(async (r) => console.log('relay', r.status, (await r.text().catch(() => '')).slice(0, 200))).catch((e) => console.error('relay failed', String(e)));
      }
      released.push(ref);
    }
    // v3 (session 27, booking PRD task 4): a receipt nobody has reviewed for 2 h gets ONE 🟡 nudge. The
    // window is 2-3 h so the hourly run posts it once with no state; finance-watch takes over from day 2.
    // Inert (warn only) until unreviewed_booking_receipts_v1 exists.
    const nudged: string[] = [];
    if (!dry) {
      const { data: stale, error: sErr } = await db.rpc('unreviewed_booking_receipts_v1', { p_min_hours: 2, p_max_hours: 3 });
      if (sErr) console.warn('unreviewed_booking_receipts_v1:', sErr.message);
      for (const b of (Array.isArray(stale) ? stale : []) as Array<Record<string, any>>) {
        const ref = 'DIR-' + String(b.id).slice(0, 8).toUpperCase();
        await tgSend(withHeader('attention', `receipt waiting ${ref}`, groups(
          [`${b.guest_name} sent a receipt ${Math.round((Date.now() - new Date(b.updated_at).getTime()) / 3_600_000)} h ago`, `Nobody has confirmed or declined it yet`],
          [`📅 ${dm(b.checkin_date)} → ${dm(b.checkout_date)}`, `💳 ₱${peso(b.deposit_amount)} of ₱${peso(b.total_amount)}`],
          [`Do: scroll up to the 🧾 FINANCE receipt card and tap Confirm or Decline`, `🔗 https://cascadereservations-del.github.io/cascade-admin-dashboard/#/bookings/direct/${b.id}`],
        )));
        nudged.push(ref);
      }
    }
    console.log(JSON.stringify({ event: 'release_expired_holds', dry, cutoff, candidates: (rows ?? []).length, released, nudged }));
    if (!dry) { await drainPayoutNotices(db, deadlineMs); await drainReportReminders(db, deadlineMs); await drainMissingNudges(db, deadlineMs); }
    await hb('succeeded');
    return new Response(JSON.stringify({ ok: true, dry, cutoff, released, nudged }), { status: 200, headers: JSON_H });
  } catch (err) {
    console.error('release-expired-holds error:', String(err));
    if (!dry) { await drainPayoutNotices(db, deadlineMs); await drainReportReminders(db, deadlineMs); await drainMissingNudges(db, deadlineMs); }   // a failed hold job must not strand a payout-change notice or a reminder
    await hb('failed', String(err).slice(0, 80));
    return new Response(JSON.stringify({ ok: false, error: String(err) }), { status: 500, headers: JSON_H });
  }
}));
