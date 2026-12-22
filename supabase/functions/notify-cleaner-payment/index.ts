// notify-cleaner-payment v7 (session 70, SPEC-37, D-296..D-298): the Staff Payment Request poster.
// It was the old dashboard "Send Invoice" (v1, session I): it inserted telegram_pending kind 'cleanpay_invoice', which the kind CHECK has
// refused since B53, and nothing in the new dashboard called it. It is now what the Cascade Staff app calls when a staff member sends a
// payment request: the request is validated and written by ONE definer RPC under the staff member's own JWT
// (staff_pay_request_create_v2: ownership, locks, rates, the 20-line cap, idempotency), then this function posts it:
//   Finance  a photo card (the payee's payout QR rebuilt with the amount by qrph.ts, no storage, no URL) or a text card when no QR is saved,
//            with the Copy / I'm paying this / Cancel buttons; receipt photos (private bucket, signed 15 minutes) as replies under it;
//   OPS      the same block without the QR, the buttons or the receipt marker (D-297.1: OPS may see staff-pay amounts, D-289 unchanged).
// Finance taps and the transfer screenshot are handled by telegram-expense. If the Finance card cannot be posted the request is
// cancelled at once (a request Finance cannot see must not hold the cleans). The payout QR is read here with the service role and is
// never logged. verify_jwt stays false: requireStaffAccess checks the JWT and the role inside.
// r5 (Staff app 3.9.0): the supplies role asks too (old value laundry; the database builds a supplies request from the caller's runs), and after the Finance card every
// owner/admin phone gets a Web Push (admin-push.ts: claimed once per request id, dead subscriptions pruned, Telegram line if no phone got it).
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { requireStaffAccess, staffAuthResponse } from '../_shared/staff-auth.ts';
import { qrphWithAmount, qrPng } from '../_shared/cascade-core/qrph.ts';
import { financeCaption, financeKeyboard, opsPaidKeyboard, opsRequestText, type PayReq, peso } from '../_shared/cascade-core/staffpay.ts';
import { cronSecretMatches } from '../_shared/cron-auth.ts';
import { sendPush, vapidFromEnv } from '../_shared/C_webpush.ts';
import { createRequest, parseRequest } from './request.ts';
import { readPaidSubs } from './subs.ts';
import { type NoticeData, runPaid } from './paid.ts';
import { type CardReq, redrawFinanceCard } from './card.ts';
import { type AdminSub, notifyAdmins, replayStep } from './admin-push.ts';

const SUPABASE_URL  = Deno.env.get('SUPABASE_URL')!;
const SUPABASE_ANON = Deno.env.get('SUPABASE_ANON_KEY') ?? '';
const SERVICE_ROLE  = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const TG_TOKEN      = Deno.env.get('TELEGRAM_BOT_TOKEN') ?? '';
const FINANCE_CHAT  = Deno.env.get('TELEGRAM_FINANCE_CHAT_ID') ?? '';
const OPS_CHAT      = Deno.env.get('TELEGRAM_CHAT_ID') ?? '';
const PROPERTY_ID   = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
// r5: who may ASK to be paid is decided by the role, in the database (staff_pay_request_create_v2: submit_cleaning roles, or the supplies role,
// old value laundry). report_supply is the one action every one of those roles holds (owner, admin, inspector, cleaner, supplies), so the door lets them all reach it.
const PAY_ASK_ACTION = 'report_supply';
const CORS_H = {
  'Access-Control-Allow-Origin':  '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function reply(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { ...CORS_H, 'Content-Type': 'application/json' } });
}

// deno-lint-ignore no-explicit-any
async function tg(method: string, body: BodyInit, json: boolean): Promise<any> {
  const r = await fetch(`https://api.telegram.org/bot${TG_TOKEN}/${method}`, {
    method: 'POST', ...(json ? { headers: { 'Content-Type': 'application/json' } } : {}), body, signal: AbortSignal.timeout(20_000),
  }).catch(() => null);
  return r ? r.json().catch(() => null) : null;
}
const tgJson = (method: string, body: Record<string, unknown>) => tg(method, JSON.stringify(body), true);

/** The photo card: the QR PNG as a multipart upload, caption and keyboard alongside. */
function tgPhoto(chatId: string, png: Uint8Array, caption: string, replyMarkup: unknown) {
  const form = new FormData();
  form.append('chat_id', chatId);
  form.append('photo', new Blob([png as unknown as BlobPart], { type: 'image/png' }), 'pay-qr.png');
  form.append('caption', caption);
  form.append('reply_markup', JSON.stringify(replyMarkup));
  return tg('sendPhoto', form, false);
}

/** Receipt photos under the Finance card: one sendPhoto, or one sendMediaGroup for 2 to 10. A failure here is logged, never fatal. */
// deno-lint-ignore no-explicit-any
async function postReceipts(db: any, requestId: string, financeMessageId: number): Promise<void> {
  const { data: rows } = await db.from('cleaning_expense_claims').select('description,amount,receipt_path').eq('pay_request_id', requestId).not('receipt_path', 'is', null).limit(10);
  const shots: Array<{ url: string; caption: string }> = [];
  for (const k of rows ?? []) {
    const { data: signed } = await db.storage.from('cleaning-photos').createSignedUrl(String(k.receipt_path), 900);
    if (signed?.signedUrl) shots.push({ url: signed.signedUrl, caption: `Receipt · ${String(k.description).replace(/\s+/g, ' ').slice(0, 200)} · ${peso(k.amount)}` });
  }
  if (!shots.length) return;
  const at = { chat_id: FINANCE_CHAT, reply_to_message_id: financeMessageId, allow_sending_without_reply: true };
  const res = shots.length === 1
    ? await tgJson('sendPhoto', { ...at, photo: shots[0].url, caption: shots[0].caption })
    : await tgJson('sendMediaGroup', { ...at, media: shots.map((s) => ({ type: 'photo', media: s.url, caption: s.caption })) });
  if (!res?.ok) console.warn('receipt photos not posted:', String(res?.description ?? 'no answer').slice(0, 120));
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/** action "paid" (Lane C, s81): tell the staff member she was paid. The database trigger asks with the cron secret; the Staff app asks with an
 *  owner/admin/finance session right after it settles. Either way the notice is claimed once, so two asks send one set of messages. */
async function handlePaid(req: Request, body: Record<string, unknown>): Promise<Response> {
  if (!cronSecretMatches(Deno.env.get('CASCADE_CRON_SHARED_SECRET'), req.headers.get('x-cascade-cron-secret'))) {
    try { await requireStaffAccess(req, 'approve_payment', PROPERTY_ID); }
    catch (e) { const r = staffAuthResponse(e, CORS_H); if (r) return r; throw e; }
  }
  const id = typeof body.request_id === 'string' ? body.request_id : '';
  if (!UUID.test(id)) return reply({ ok: false, reason: 'bad_request' }, 400);
  if (!TG_TOKEN || !SERVICE_ROLE) return reply({ ok: false, reason: 'not_configured' }, 500);
  const db = createClient(SUPABASE_URL, SERVICE_ROLE, { auth: { persistSession: false } });
  const vapid = vapidFromEnv((k) => Deno.env.get(k));
  const out = await runPaid(id, {
    claim: async (rid) => {
      const { data, error } = await db.rpc('staff_pay_notice_v1', { p_request_id: rid, p_action: 'claim' });
      if (error || !data) { console.error('staff_pay_notice_v1 failed:', error?.code); return { ok: false, reason: 'rpc_failed' }; }
      return data as NoticeData | { ok: false; reason: string };
    },
    release: async (rid) => { await db.rpc('staff_pay_notice_v1', { p_request_id: rid, p_action: 'release' }); },
    tg: (method, b) => tgJson(method, b),
    opsChat: OPS_CHAT,
    financeCard: async (rid) => {
      const { data: row } = await db.from('staff_pay_requests').select('*').eq('id', rid).maybeSingle();
      if (!row) return null;
      const r = row as PayReq;
      return {
        chat_id: Number(r.finance_chat_id) || 0, message_id: Number(r.finance_message_id) || 0, text: financeCaption(r, true), reply_markup: financeKeyboard(r),
        ops_keyboard: opsPaidKeyboard(r),
      };
    },
    subs: (uid) => readPaidSubs(db, uid),
    deleteSub: async (sid) => { await db.from('staff_push_subscriptions').delete().eq('id', sid); },
    touchSub: async (sid) => { await db.from('staff_push_subscriptions').update({ last_ok_at: new Date().toISOString() }).eq('id', sid); },
    push: vapid ? (s, m) => sendPush(s, m, vapid, { nowSec: Math.floor(Date.now() / 1000) }) : null,
    log: (m) => console.warn(m),
  });
  return reply(out, out.ok ? 200 : out.skipped === 'not_found' ? 404 : 502);
}

/** action "card" (fix round 2): redraw the Finance card for a request the Staff app is paying, taking over or has stepped back from. Staff session only. */
async function handleCard(req: Request, body: Record<string, unknown>): Promise<Response> {
  try { await requireStaffAccess(req, 'approve_payment', PROPERTY_ID); }
  catch (e) { const r = staffAuthResponse(e, CORS_H); if (r) return r; throw e; }
  const id = typeof body.request_id === 'string' ? body.request_id : '';
  if (!UUID.test(id)) return reply({ ok: false, reason: 'bad_request' }, 400);
  if (!TG_TOKEN || !SERVICE_ROLE) return reply({ ok: false, reason: 'not_configured' }, 500);
  const db = createClient(SUPABASE_URL, SERVICE_ROLE, { auth: { persistSession: false } });
  const { data: row } = await db.from('staff_pay_requests').select('*').eq('id', id).maybeSingle();
  if (!row) return reply({ ok: false, reason: 'not_found' }, 404);
  return reply({ ok: true, card: await redrawFinanceCard(row as CardReq, { tg: tgJson }) });
}

/** action "vapid_key": the public key a phone subscribes with. Public by design; the private key never leaves the secrets. */
async function handleVapidKey(req: Request): Promise<Response> {
  try { await requireStaffAccess(req, 'submit_cleaning', PROPERTY_ID); }
  catch (e) { const r = staffAuthResponse(e, CORS_H); if (r) return r; throw e; }
  const key = vapidFromEnv((k) => Deno.env.get(k))?.publicKey;
  return key ? reply({ ok: true, key }) : reply({ ok: false, reason: 'push_not_configured' });
}

// r5: every owner/admin phone gets the pay ask (admin-push.ts), Telegram line under the Finance card when no phone got it. Never fatal:
// any failure is logged and the answer simply carries no pushed / telegram_backup.
// deno-lint-ignore no-explicit-any
async function tellAdmins(db: any, requesterId: string, r: { id: string; ref: string; payee_name: string }, financeMessageId: number | null) {
  try {
    const { data: dn } = await db.rpc('staff_display_name_v1', { p_user_id: requesterId });
    const vapid = vapidFromEnv((k) => Deno.env.get(k));
    return await notifyAdmins({ id: r.id, ref: r.ref, name: typeof dn === 'string' && dn ? dn : r.payee_name }, {
      claim: async (k) => {
        const { data, error } = await db.rpc('staff_push_claim_v1', { p_key: k });
        if (error) { console.error('staff_push_claim_v1 failed:', error.code); return null; }
        return data === true;
      },
      recipients: async () => {
        const { data, error } = await db.rpc('staff_push_role_recipients_v1', { p_property_id: PROPERTY_ID, p_roles: ['owner', 'admin'], p_to_user: null, p_skip_user: requesterId });
        if (error) { console.error('staff_push_role_recipients_v1 failed:', error.code); return null; }
        return (Array.isArray(data) ? data : []) as AdminSub[];
      },
      push: vapid ? (s, m) => sendPush(s, m, vapid, { nowSec: Math.floor(Date.now() / 1000) }) : null,
      deleteSub: async (sid) => { await db.from('staff_push_subscriptions').delete().eq('id', sid); },
      touchSub: async (sid) => { await db.from('staff_push_subscriptions').update({ last_ok_at: new Date().toISOString() }).eq('id', sid); },
      telegram: async (text) => {
        const res = await tgJson('sendMessage', { chat_id: FINANCE_CHAT, text, ...(financeMessageId ? { reply_to_message_id: financeMessageId, allow_sending_without_reply: true } : {}) });
        return !!res?.ok;
      },
      log: (m) => console.warn(m),
    });
  } catch (e) {
    console.warn('admin notice failed:', String(e).slice(0, 120));
    return null;
  }
}

Deno.serve(withObservability({ functionName: 'notify-cleaner-payment', route: 'ops' }, async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_H });
  if (req.method !== 'POST') return reply({ ok: false, reason: 'method_not_allowed' }, 405);

  const raw = await req.json().catch(() => null);
  const action = raw && typeof raw === 'object' && !Array.isArray(raw) ? (raw as Record<string, unknown>).action : undefined;
  if (action === 'paid') return handlePaid(req, raw as Record<string, unknown>);
  if (action === 'vapid_key') return handleVapidKey(req);
  if (action === 'card') return handleCard(req, raw as Record<string, unknown>);

  let identity;
  try { identity = await requireStaffAccess(req, PAY_ASK_ACTION, PROPERTY_ID); }
  catch (e) { const r = staffAuthResponse(e, CORS_H); if (r) return r; throw e; }
  if (!TG_TOKEN || !FINANCE_CHAT || !SUPABASE_ANON) return reply({ ok: false, reason: 'not_configured' }, 500);

  const parsed = parseRequest(raw);
  if (!parsed.ok) return reply({ ok: false, reason: parsed.reason }, 400);
  const { key, sessions, claim_ids, extras, advance } = parsed.value;

  // 1. The request is written under the staff member's own JWT, so auth.uid() is the payee.
  const userDb = createClient(SUPABASE_URL, SUPABASE_ANON, {
    global: { headers: { Authorization: `Bearer ${identity.accessToken}` } },
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
  const { data: created, error } = await createRequest((n, a) => userDb.rpc(n, a), { key, sessions, claim_ids, extras, advance });
  if (error) {
    console.error('staff_pay_request_create_v2 failed:', error.code);
    return error.code === '22P02' ? reply({ ok: false, reason: 'bad_request' }, 400) : reply({ ok: false, reason: 'create_failed' }, 500);
  }
  if (!created?.ok) return reply({ ok: false, reason: created?.reason ?? 'refused', ...(typeof created?.date === 'string' ? { date: created.date } : {}), ...(typeof created?.ref === 'string' ? { ref: created.ref } : {}) }, created?.reason === 'not_authorized' ? 403 : 409);
  // A retry of a request whose card is already posted (or that moved on) posts no card again. r5 review fix: while it still waits
  // ('requested') the admins are told again; the payreq:<id> claim makes that a no-op when the first try already told them.
  const step = replayStep(created);
  if (step !== 'continue') {
    const notified = step === 'notify'
      ? await tellAdmins(createClient(SUPABASE_URL, SERVICE_ROLE, { auth: { persistSession: false } }), identity.userId,
          { id: created.request_id, ref: created.ref, payee_name: created.payee_name }, Number(created.finance_message_id) || null)
      : null;
    return reply({ ok: true, replay: true, ref: created.ref, total: created.total, ...(notified ? { pushed: notified.push.sent, telegram_backup: notified.telegram } : {}) });
  }

  const r: PayReq = { id: created.request_id, ref: created.ref, status: 'requested', payee_name: created.payee_name, lines: created.lines, total_amount: created.total };
  const db = createClient(SUPABASE_URL, SERVICE_ROLE, { auth: { persistSession: false } });

  // 2. The payee's payout QR, rebuilt with this request's amount. Read with the service role; never logged.
  let png: Uint8Array | null = null;
  const { data: sd } = await db.from('staff_details').select('payout_qrph').eq('user_id', identity.userId).maybeSingle();
  if (typeof sd?.payout_qrph === 'string' && sd.payout_qrph) {
    try { png = await qrPng(qrphWithAmount(sd.payout_qrph, Number(created.total))); }
    catch (e) { console.error('payout QR could not be built:', String((e as Error)?.message ?? e).slice(0, 80)); }
  }

  // 3. Finance. A card Finance cannot see must not hold the cleans: cancel and say so.
  const caption = financeCaption(r, !!png), markup = financeKeyboard(r);
  const card = png
    ? await tgPhoto(FINANCE_CHAT, png, caption, markup)
    : await tgJson('sendMessage', { chat_id: FINANCE_CHAT, text: caption, reply_markup: markup });
  const financeMessageId = Number(card?.result?.message_id);
  if (!card?.ok || !financeMessageId) {
    console.error('Finance card failed:', String(card?.description ?? 'no answer').slice(0, 120));
    await db.rpc('telegram_staff_pay_step_v1', { p_request_id: r.id, p_step: 'cancel', p_actor_tg: null, p_actor_name: 'system: Finance card failed', p_proof: null });
    return reply({ ok: false, reason: 'card_failed' }, 502);
  }
  await postReceipts(db, r.id, financeMessageId).catch((e) => console.warn('receipt photos failed:', String(e).slice(0, 120)));

  // 4. OPS: the summary. A failure is logged, not fatal.
  let opsMessageId: number | null = null;
  if (OPS_CHAT) {
    const ops = await tgJson('sendMessage', { chat_id: OPS_CHAT, text: opsRequestText(r) });
    if (ops?.ok) opsMessageId = Number(ops.result?.message_id) || null;
    else console.warn('OPS post failed:', String(ops?.description ?? 'no answer').slice(0, 120));
  }

  // 5. Remember where the cards are (the first Finance tap repairs this if it fails).
  const ids = { finance_chat_id: Number(FINANCE_CHAT), finance_message_id: financeMessageId, ops_chat_id: OPS_CHAT ? Number(OPS_CHAT) : null, ops_message_id: opsMessageId };
  let saved = await db.from('staff_pay_requests').update(ids).eq('id', r.id);
  if (saved.error) saved = await db.from('staff_pay_requests').update(ids).eq('id', r.id);
  if (saved.error) console.error('card ids not saved:', saved.error.code);

  // 6. r5: every owner/admin phone, app first; Telegram line under the Finance card when no phone got it. Never fatal.
  const notified = await tellAdmins(db, identity.userId, r, financeMessageId);

  return reply({ ok: true, ref: r.ref, total: created.total, ...(notified ? { pushed: notified.push.sent, telegram_backup: notified.telegram } : {}) });
}));
