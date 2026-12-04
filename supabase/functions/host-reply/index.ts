// host-reply v1 (SPEC-42 section 7): the Conversations panel's Send button. verify_jwt = true; the caller must also be an active
// owner or admin (current_staff_active, called with the caller's own JWT so a revoked session is refused). A guest is messaged only
// when the page posts action 'send' for one thread, never on its own. The rules live in logic.ts and are unit tested there.
// Sends with the HUMAN_AGENT tag through the shared Messenger helper; messenger-concierge is not touched or imported. A handoff is claimed
// (open -> sent) before the send and put back if Messenger refuses; the OPS card is edited afterwards with every text through maskMoney (D-306).
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { fbSendText, HOST_HOLD_MS, laterOf } from '../_shared/cascade-core/messenger.ts';
import { alertPushBody, alertTelegramText, alertTgClaimKey, bounded, claimKeyOf, readOpenDatesLine } from '../_shared/cascade-core/reply-alert.ts';
import { appendHostTurn, handleHostReply, json, staffNameFromUser, type Deps, type Turn } from './logic.ts';

function realDeps(): Deps | null {
  const url = Deno.env.get('SUPABASE_URL');
  const anon = Deno.env.get('SUPABASE_ANON_KEY');
  const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !anon || !service) return null;
  const db = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  return {
    async authenticate(token) {
      const caller = createClient(url, anon, {
        global: { headers: { Authorization: `Bearer ${token}` } },
        auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      });
      const { data, error } = await caller.auth.getUser(token);
      if (error || !data.user) return { ok: false, status: 401, error: 'invalid_or_expired_session' };
      const { data: allowed, error: accessError } = await caller.rpc('current_staff_active', { p_roles: ['owner', 'admin'] });
      if (accessError || allowed !== true) return { ok: false, status: 403, error: 'staff_access_denied' };
      const u = data.user;
      return { ok: true, staff: { name: staffNameFromUser(u) } };
    },
    async loadThread(psid) {
      const { data } = await db.from('concierge_threads').select('psid, history, guest_name').eq('psid', psid).maybeSingle();
      return data ? { psid: data.psid as string, history: (Array.isArray(data.history) ? data.history : []) as Turn[], guest_name: (data.guest_name ?? null) as string | null } : null;
    },
    async priorHostAt(psid) {
      // D-472: a separate read, so a database without the last_host_at column never breaks loadThread. Any error = undefined = nothing fires.
      const { data, error } = await db.from('concierge_threads').select('last_host_at').eq('psid', psid).maybeSingle();
      if (error) return undefined;
      return (data?.last_host_at ?? null) as string | null;
    },
    alert(a) {
      // D-472: phone push (notify-staff-inbox) and the OPS card, both after the response. Every failure is one log line.
      const token = Deno.env.get('TELEGRAM_BOT_TOKEN'), chat = Deno.env.get('TELEGRAM_CHAT_ID');
      const work = Promise.allSettled([
        fetch(`${url}/functions/v1/notify-staff-inbox`, {
          method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${service}` },
          body: JSON.stringify(alertPushBody(a.kind, a.psid, a.guestAt)), signal: AbortSignal.timeout(10_000),
        }).then(async (r) => { await r.body?.cancel().catch(() => {}); if (!r.ok) console.warn(`reply_alert_push_${r.status}`); }),
        // Section 7: the Telegram line is claimed once per <kind>:<psid>:<guest_at> (staff_push_claim_v1, key prefix tg:); a failed claim = no line.
        token && chat ? (async () => {
          const { data, error } = await bounded(Promise.resolve(db.rpc('staff_push_claim_v1', { p_key: await claimKeyOf(alertTgClaimKey(a.kind, a.psid, a.guestAt)) })), { data: null, error: { message: 'timeout' } } as { data: unknown; error: unknown });
          if (error || data !== true) return;
          const openDates = a.kind === 'reply_twice' ? await readOpenDatesLine(db, Date.now()) : null; // after the claim is won; null = today's card
          const r = await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
            method: 'POST', headers: { 'Content-Type': 'application/json' }, signal: AbortSignal.timeout(10_000),
            body: JSON.stringify({ chat_id: chat, text: alertTelegramText(a.kind, { nowMs: a.nowMs, guestName: a.guestName, text: a.text, source: { staff: a.staffName }, openDates }), disable_web_page_preview: true }),
          });
          await r.body?.cancel().catch(() => {}); if (!r.ok) console.warn(`reply_alert_tg_${r.status}`);
        })() : Promise.resolve(),
      ]).then((rs) => { for (const r of rs) if (r.status === 'rejected') console.warn('reply_alert_failed', String(r.reason).slice(0, 120)); });
      (globalThis as unknown as { EdgeRuntime?: { waitUntil?: (p: Promise<unknown>) => void } }).EdgeRuntime?.waitUntil?.(work);
    },
    async loadHandoff(id) {
      const { data } = await db.from('concierge_handoffs').select('id, psid, status, guest_name, guest_text, tg_message_id').eq('id', id).maybeSingle();
      return data ? { id: data.id as string, psid: data.psid as string, status: data.status as string, guest_name: data.guest_name as string | null, guest_text: data.guest_text as string | null, tg_message_id: data.tg_message_id as number | null } : null;
    },
    send: (psid, text) => fbSendText(psid, text, true),
    async claim({ handoffId, final, name, nowIso }) {
      const { data, error } = await db.from('concierge_handoffs')
        .update({ status: 'sent', sent_text: final, resolved_by: name, resolved_at: nowIso }).eq('id', handoffId).eq('status', 'open').select('id');
      return !error && (data?.length ?? 0) === 1;
    },
    async unclaim(handoffId, final) {
      try {
        await db.from('concierge_handoffs').update({ status: 'open', sent_text: null, resolved_by: null, resolved_at: null }).eq('id', handoffId).eq('sent_text', final);
      } catch (e) { console.error('host_reply_unclaim_failed', String(e).slice(0, 120)); }
    },
    async editCard(tgMessageId, text) {
      // Best effort and silent: no bot token or chat id, or a Telegram error, never changes the reply result. No reply_markup removes the buttons.
      const token = Deno.env.get('TELEGRAM_BOT_TOKEN'), chat = Deno.env.get('TELEGRAM_CHAT_ID');
      if (!token || !chat) return;
      await fetch(`https://api.telegram.org/bot${token}/editMessageText`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, signal: AbortSignal.timeout(10_000),
        body: JSON.stringify({ chat_id: chat, message_id: tgMessageId, text }),
      }).catch(() => null);
    },
    async record({ psid, final, nowIso }) {
      // The guest already has the message. A failed write here is reported (recorded: false), never retried into a second send.
      let thread = false;
      try {
        const { data: t } = await db.from('concierge_threads').select('history, human_until').eq('psid', psid).maybeSingle();
        // D-317: a person replied from the admin - Cassy stays quiet on this chat from now on (our app id, so no echo hold).
        const row = { history: appendHostTurn((t?.history ?? []) as Turn[], final, nowIso), human_until: laterOf(t?.human_until, Date.parse(nowIso) + HOST_HOLD_MS), updated_at: nowIso };
        // Cassy inbox (H1): last_host_at = when a person last answered; the Inbox reply rule reads it. A database without the column yet (migration not applied) retries without it, so the history write is never lost.
        let { error } = await db.from('concierge_threads').update({ ...row, last_host_at: nowIso }).eq('psid', psid);
        if (error) ({ error } = await db.from('concierge_threads').update(row).eq('psid', psid));
        thread = !error;
      } catch (e) { console.error('host_reply_history_failed', String(e).slice(0, 120)); }
      console.log('host_reply_sent', JSON.stringify({ thread }));
      return { thread };
    },
    now: () => new Date(),
  };
}

Deno.serve(async (req: Request) => {
  const deps = realDeps();
  if (!deps && req.method === 'POST') return json({ ok: false, error: 'host_reply_unavailable' }, 503);
  return handleHostReply(req, deps ?? ({} as Deps));
});
