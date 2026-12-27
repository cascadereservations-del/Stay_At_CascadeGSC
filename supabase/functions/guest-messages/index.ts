// guest-messages v2 (session 54 messages 1-2; session 56 messages 3-6: door-code card to Finance, mid_stay, checkout_reminder,
// after_departure with the complaint hold). SPEC-05, D-174 / D-249 / D-253 / D-257.
// D-418: a decline posts {booking_id, key: 'declined', reason_code, receipt_sent, tapped}; it bypasses due_guest_messages_v1 and never sends for 'duplicate'.
// Hourly via pg_cron (guest-messages-hourly, minute 5) and at once from the Telegram Confirm tap (telegram-expense,
// body {booking_id, tapped: true}). Asks due_guest_messages_v2 what is due (3.4.70: the owner's settings; old SQL falls back to v1,
// every row auto + built-in). Each row has a mode (auto | remind) and a text source (builtin | template, key 'tpl:<id>'):
// remind never messages the guest (a card that says "Reminder: please send this"); a template whose text cannot be filled, holds
// {door_pin}/{wifi_password}, is archived or is missing never sends either, it is a card with the reason. Then for each message:
//   1. the log row goes in FIRST as 'failed' (the primary key is the once-only lock; a crash leaves evidence),
//   2. the channel rule (templates.ts channelFor): Messenger inside the window, else e-mail through the relay
//      (action guestMessage), else card only; a failed Messenger send falls back to e-mail,
//   3. the row becomes 'sent' (or 'skipped' when there was no channel). Not sent = a card to OPS with the text on a
//      📨 ⤵ block so the host can send it by hand (telegram-expense reads that block to the end on Show as text).
// Auth: x-cascade-cron-secret (the cron job reads it from Vault, telegram-expense from the Edge secret). ?dry=1 lists.
// ponytail: no retry queue - a failed send is a 'failed' row plus the ✋ card, the host sends by hand.
import { loadContact } from '../_shared/cascade-core/contact.ts';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { cronSecretMatches } from '../_shared/cron-auth.ts';
import { autoKeyboard } from '../_shared/cascade-core/format.ts';
import { fbSendText, setFlowStep, threadForBooking } from '../_shared/cascade-core/messenger.ts';
import { depositPaid, hideStayLink, mintStayLink, readMissing } from './stay.ts';
import { SUBJECT, channelFor, chunks, declineReason, doorCodeCard, messageCards, render, type BuiltinKey, type Channel, type Fields, type Key } from './templates.ts';
import { channelForTemplate, fetchDue, needsComplaintCheck, remindOutcome, templateIdOf, templateSubject, templateText, templateTexts, type Due, type Tpl, type TplTexts } from './controls.ts';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const TG_TOKEN     = Deno.env.get('TELEGRAM_BOT_TOKEN') ?? '';
const OPS_CHAT     = Deno.env.get('TELEGRAM_CHAT_ID') ?? '';
const FINANCE_CHAT = Deno.env.get('TELEGRAM_FINANCE_CHAT_ID') ?? '';
const RELAY_URL    = Deno.env.get('EMAIL_RELAY_URL') ?? '';
const RELAY_TOKEN  = Deno.env.get('EMAIL_RELAY_TOKEN') ?? '';
const JSON_H       = { 'Content-Type': 'application/json' };
// Session 56: the door-code card gets Show as text only - no Revise, so no model ever reshapes a text that will hold a PIN.
const SHOW_ONLY = { inline_keyboard: [[{ text: '📄 Show as text', callback_data: 'tpl:copy' }]] };

async function tgSend(text: string, chat = OPS_CHAT, markup: unknown = autoKeyboard(text)): Promise<void> {
  if (!TG_TOKEN || !chat) return;
  const r = await fetch(`https://api.telegram.org/bot${TG_TOKEN}/sendMessage`, {
    method: 'POST', headers: JSON_H, body: JSON.stringify({ chat_id: chat, text, disable_web_page_preview: true, reply_markup: markup }), signal: AbortSignal.timeout(15_000),
  }).catch((e) => { console.error('tgSend', String(e)); return null; });
  if (r && !r.ok) console.error('tgSend non-ok', r.status, (await r.text().catch(() => '')).slice(0, 200));
}

/** Message 5.2's skip rule (design section 3), in SQL: guest_message_hold_v1 - an open complaint/safety handoff on the
 *  booking's thread, or an open work order raised on the stay's dates. It is an RPC because work_orders is revoked from
 *  service_role (the table read got "permission denied" on the 2026-09-27 synthetic run and held every 5.2). A failed
 *  read still counts as open: the host writes personally, which is never wrong - and the card says why. */
// deno-lint-ignore no-explicit-any
async function complaintOpen(db: any, bookingId: string): Promise<boolean> {
  const { data, error } = await db.rpc('guest_message_hold_v1', { p_booking_id: bookingId });
  if (error) { console.error('guest_message_hold_v1 failed', String(error.message)); return true; }
  return data === true;
}

/** null when the relay accepted it, else a short reason. The relay answers {result: 'success' | 'skipped' | 'error'}. */
// deno-lint-ignore no-explicit-any
async function relay(b: Record<string, any>, ref: string, subject: string, message: string): Promise<string | null> {
  if (!RELAY_URL || !RELAY_TOKEN) return 'relay not configured';
  const r = await fetch(RELAY_URL, { method: 'POST', headers: JSON_H, signal: AbortSignal.timeout(30_000),
    body: JSON.stringify({ action: 'guestMessage', token: RELAY_TOKEN, ref, guest_name: b.guest_name, guest_email: b.guest_email, subject, message }),
  }).catch((e) => { console.error('relay', String(e)); return null; });
  if (!r) return 'relay unreachable';
  const j = await r.json().catch(() => null);
  return r.ok && j?.result === 'success' ? null : `relay ${r.status} ${String(j?.result ?? '')} ${String(j?.message ?? '')}`.trim().slice(0, 120);
}

Deno.serve(withObservability({ functionName: 'guest-messages', route: 'ops' }, async (req: Request) => {
  if (req.method !== 'POST') return new Response(JSON.stringify({ error: 'method_not_allowed' }), { status: 405, headers: JSON_H });
  if (!cronSecretMatches(Deno.env.get('CASCADE_CRON_SHARED_SECRET'), req.headers.get('x-cascade-cron-secret'))) {
    return new Response(JSON.stringify({ error: 'unauthorized' }), { status: 401, headers: JSON_H });
  }
  const db = createClient(SUPABASE_URL, SERVICE_ROLE);
  const contact = await loadContact(db); // Lloyd 2026-09-28: the dashboard's Guest contact (app_settings), not an Edge secret
  const dry = new URL(req.url).searchParams.get('dry') === '1';
  const body = await req.json().catch(() => ({})) as { booking_id?: string; tapped?: boolean; key?: string; reason_code?: string; receipt_sent?: boolean };
  const one = typeof body.booking_id === 'string' && body.booking_id ? body.booking_id : null;
  // D-418: a decline posts {booking_id, key: 'declined', reason_code, receipt_sent, tapped}. It is not a scheduled message, so it
  // bypasses due_guest_messages_v1; the log row (booking_id, 'declined') is still the once-only lock.
  const isDecline = !!one && body.key === 'declined';
  const hb = one ? null : heartbeat(db, 'guest-messages-hourly'); // a tap is not the hourly job
  await hb?.('started');
  try {
    let due: Due[], dueRpc = 'none';
    const now = Date.now();
    if (isDecline) due = [{ booking_id: one!, message_key: 'declined', mode: 'auto', text_source: 'builtin', template_id: null }];
    else {
      const got = await fetchDue((n, a) => db.rpc(n, a), new Date(now).toISOString());
      dueRpc = got.rpc;
      due = got.rows.filter((d) => !one || d.booking_id === one);
    }
    console.log(JSON.stringify({ event: 'guest_messages_due_rpc', rpc: dueRpc, rows: due.length }));
    const results: Array<Record<string, unknown>> = [];
    // Message 5.2's review links; a blank or missing one drops its bullet.
    const { data: rs } = await db.from('app_settings').select('key,value').in('key', ['review_facebook_url', 'review_google_url', 'review_airbnb_url', 'wifi_ssid', 'wifi_password']);
    const all = Object.fromEntries(((rs ?? []) as Array<{ key: string; value: unknown }>).map((r) => [r.key, typeof r.value === 'string' ? r.value : '']));
    // House details for the {wifi_name} / {wifi_password} placeholders (Staff Templates reads the same two keys).
    const { wifi_ssid, wifi_password, ...reviews } = all; const house = { wifi_name: wifi_ssid, wifi_password };
    for (const d of due) {
      const ref = 'DIR-' + d.booking_id.slice(0, 8).toUpperCase();
      const lockKey = (d.message_key === 'door_code_offer' ? 'door_code' : d.message_key) as Key;
      try {
        const { data: b, error: bErr } = await db.from('booking_inquiries')
          .select('id,guest_name,guest_email,guest_phone,checkin_date,checkout_date,pax,total_amount,deposit_amount,security_deposit_required,status').eq('id', d.booking_id).maybeSingle();
        // A decline is read on a cancelled booking, never a confirmed one (it must not tell a confirmed guest "no").
        if (bErr || !b || (lockKey === 'declined' ? b.status !== 'cancelled' : b.status !== 'confirmed')) { results.push({ ref, key: lockKey, status: lockKey === 'declined' ? 'not_cancelled' : 'not_confirmed' }); continue; }
        // 'duplicate' sends the guest nothing (the SQL never posts it; this is the second lock).
        if (lockKey === 'declined' && body.reason_code === 'duplicate') {
          // The guest gets nothing, but a thread still pointing at the duplicate booking leaves its flow (setFlowStep only touches that booking's flow).
          if (!dry) { const dt = await threadForBooking(db, d.booking_id); if (dt) await setFlowStep(db, dt, d.booking_id, 'cancelled'); }
          results.push({ ref, key: lockKey, status: 'no_message_for_duplicate' }); continue;
        }
        const fields: Fields = { ...b, ...reviews, ...house, security_deposit_paid: await depositPaid(db, d.booking_id, b.security_deposit_required), onground_name: contact.name, onground_phone: contact.phone,
          reason_code: declineReason(body.reason_code), receipt_sent: body.receipt_sent === true };

        // Message 3 (D-174, fraud design section 4): never sent, never a PIN. One card to Finance with Show as text only;
        // the log says 'card offered' and nothing else.
        if (d.message_key === 'door_code_offer') {
          if (dry) { results.push({ ref, key: lockKey, channel: 'card_only', to: 'finance', mode: d.mode, text_source: d.text_source }); continue; }
          const { error: lockErr } = await db.from('guest_message_log').insert({ booking_id: d.booking_id, message_key: lockKey, channel: 'card_only', status: 'failed', detail: 'started' });
          if (lockErr) { results.push({ ref, key: lockKey, status: lockErr.code === '23505' ? 'already_taken' : 'lock_failed: ' + lockErr.message }); continue; }
          await tgSend(doorCodeCard(ref, fields), FINANCE_CHAT, SHOW_ONLY);
          await db.from('guest_message_log').update({ status: 'skipped', detail: 'card offered' }).eq('booking_id', d.booking_id).eq('message_key', lockKey);
          results.push({ ref, key: lockKey, channel: 'card_only', status: 'skipped' });
          continue;
        }

        const key = lockKey;
        const remind = d.mode === 'remind';
        // 3.4.70: a template row (key 'tpl:<id>', or a built-in key the owner gave a template text) is read by id; archived and missing
        // rows come back as a problem inside templateTexts, so they become a card with the reason.
        const isTpl = d.text_source === 'template' || key.startsWith('tpl:');
        const tid = templateIdOf(d);
        let tpl: Tpl | null = null;
        if (isTpl && tid) {
          const { data: tr, error: tErr } = await db.from('reply_templates').select('id,title,body_airbnb,body_messenger,stage,archived_at').eq('id', tid).maybeSingle();
          if (tErr) throw new Error('reply_templates: ' + tErr.message);
          tpl = (tr ?? null) as Tpl | null;
        }
        const tx: TplTexts | null = isTpl ? templateTexts(tpl, fields) : null;
        const textFor = (c: Channel): string => tx ? templateText(tx, c) : render(key as BuiltinKey, fields, c);
        const label = key.startsWith('tpl:') ? `Template "${tx?.title ?? 'unknown'}"` : undefined;
        const t = await threadForBooking(db, d.booking_id);
        const lastGuestAt = Math.max(0, ...((t?.history ?? []) as Array<{ role?: string; at?: string }>).filter((h) => h?.role === 'guest').map((h) => Date.parse(String(h.at)) || 0));
        // D-317 (Lloyd 2026-10-08): once Marifel or Lloyd is handling the chat, nothing automated goes to the guest - the card
        // carries the text for the host to send if they want it. It holds every key, template ones included.
        // A Confirm the host tapped (body.tapped) is the host deciding to tell the guest, so it still sends.
        // A reminder never messages the guest, so no hold applies to it (remind cards go while paused and while the host is handling).
        const hostHolds = !remind && !body.tapped && !!t?.human_until && Date.parse(String(t.human_until)) > now;
        const hold = !remind && (hostHolds || (needsComplaintCheck(key, tx) && await complaintOpen(db, d.booking_id)));
        // A reminder still warns about an open complaint on the card (audit S-R1-3); its detail stays 'reminder' so the SQL state stays remind.
        const remindComplaint = remind && needsComplaintCheck(key, tx) && await complaintOpen(db, d.booking_id);
        let plan = remind || hold ? { channel: 'card_only' as Channel, humanAgent: false } : channelFor(key as BuiltinKey, lastGuestAt, !!t, !!b.guest_email, body.tapped === true, now);
        if (tx && !remind && !hold) plan = channelForTemplate(plan, tx, !!b.guest_email);
        const problem = tx && !remind && !hold ? tx.problem : null;
        if (dry) { results.push({ ref, key, channel: plan.channel, human_agent: plan.humanAgent, hold, mode: d.mode, text_source: d.text_source, ...(tx?.problem ? { problem: tx.problem } : {}) }); continue; }

        const { error: lockErr } = await db.from('guest_message_log').insert({ booking_id: d.booking_id, message_key: key, channel: plan.channel, status: 'failed', detail: 'started' });
        if (lockErr) { results.push({ ref, key, status: lockErr.code === '23505' ? 'already_taken' : 'lock_failed: ' + lockErr.message }); continue; }

        // Message 1 carries the guest's private booking page (names and IDs). Made only now, when it is really going out: never on a dry run, a reminder or a hold.
        // Message 2 carries it too, with only what is still missing (Lloyd, Dec 25: one warm message before arrival, one button).
        if ((key === 'confirmation' || key === 'pre_arrival') && plan.channel !== 'card_only') {
          fields.stay_link = await mintStayLink(db, b.id, b.checkout_date);
          fields.missing = await readMissing(db, fields.stay_link);
        }

        let channel = plan.channel, err: string | null = null;
        const subject = templateSubject(key, tx, key.startsWith('tpl:') ? '' : SUBJECT[key as BuiltinKey]);
        if (channel === 'messenger') {
          let sent = true;
          for (const part of chunks(textFor('messenger'))) { if (!(sent = await fbSendText(t!.psid, part, plan.humanAgent))) break; }
          if (!sent) { err = 'messenger send failed'; if (b.guest_email && (!tx || tx.email !== null)) { channel = 'email'; err = null; } }
        }
        if (channel === 'email') err = await relay(b, ref, subject, textFor('email'));
        const status = channel === 'card_only' ? 'skipped' : err ? 'failed' : 'sent';
        const text = textFor(channel) || `(no text: ${tx?.problem ?? 'empty'})`;
        const writeLog = () => db.from('guest_message_log').update({ channel, status, detail: remind ? 'reminder' : hostHolds ? 'host handling' : hold ? 'open complaint' : problem ? problem.slice(0, 120) : err ?? (plan.humanAgent && channel === 'messenger' ? 'human_agent' : null) })
          .eq('booking_id', d.booking_id).eq('message_key', key);
        // no card tells the host any more: a sent message must not stay 'failed' in the log, or somebody sends it again
        if ((await writeLog()).error) { const { error } = await writeLog(); if (error) console.error('guest_message_log_update_failed', key, error.code); }
        // The booking is confirmed whatever the channel: the Messenger flow leaves the payment steps (was notifyMessengerBookingConfirmed's job).
        if (key === 'confirmation' && t) await setFlowStep(db, t, d.booking_id, 'confirmed');
        // A declined request ends the flow whatever the channel, like a confirmation: a later "paid na po?" must not get the await_receipt line.
        // 'cancelled' is the terminal step the Telegram decline already writes (inquiry-send patchFlow) and booking.ts treats as closed.
        if (key === 'declined' && t) await setFlowStep(db, t, d.booking_id, 'cancelled');

        // Lloyd 2026-12-27: a message that was sent makes no Telegram card (the app shows it). A card means a person must act.
        if (status === 'sent') { results.push({ ref, key, channel, status, mode: d.mode }); continue; }

        const outcome = remind ? remindOutcome(tx, remindComplaint)
          : hostHolds ? '✋ not sent: you are handling this chat. Send it yourself if it still helps'
          : hold ? '✋ not sent: an open complaint, please write personally'
          : problem ? `✋ not sent: ${problem}, please send it`
          : status === 'skipped' ? '✋ not sent: no open chat and no e-mail, please send it' : `✋ not sent (${err}), please send it`;
        const cards = messageCards({ key, ref, name: b.guest_name, checkin: b.checkin_date, checkout: b.checkout_date, outcome, status, hold,
          phone: b.guest_phone, email: b.guest_email, psid: t?.psid, text, hostHolds, label });
        // A text that holds {door_pin} / {wifi_password} gets Show as text only (no Revise), like the door-code card: no model rewrites the filled password.
        // The same for a private link still to be sent by hand; OPS never sees the link itself.
        const linked = hideStayLink(text) !== text;
        await tgSend(cards.finance ? hideStayLink(cards.ops) : cards.ops, OPS_CHAT, tx?.showOnly || (linked && !cards.finance) ? SHOW_ONLY : autoKeyboard(cards.ops));
        if (cards.finance) await tgSend(cards.finance, FINANCE_CHAT, linked ? SHOW_ONLY : autoKeyboard(cards.finance)); // amounts and the GCash number live here only (Lloyd 2026-10-02)
        results.push({ ref, key, channel, status, mode: d.mode });
      } catch (e) {
        console.error('guest-messages row', ref, lockKey, String(e));
        results.push({ ref, key: lockKey, status: 'error' });
      }
    }
    console.log(JSON.stringify({ event: 'guest_messages', dry, one: !!one, rpc: dueRpc, due: due.length, results }));
    await hb?.('succeeded');
    return new Response(JSON.stringify({ ok: true, dry, rpc: dueRpc, due: results }), { status: 200, headers: JSON_H });
  } catch (err) {
    console.error('guest-messages error:', String(err));
    await hb?.('failed', String(err).slice(0, 80));
    return new Response(JSON.stringify({ ok: false, error: String(err) }), { status: 500, headers: JSON_H });
  }
}));
