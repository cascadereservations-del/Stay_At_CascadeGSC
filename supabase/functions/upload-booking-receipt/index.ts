import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { withHeader, groups, doSend, autoKeyboard } from '../_shared/cascade-core/format.ts';
import { SECURITY_DEPOSIT_PHP, legacyBalance, nightsBetween } from '../_shared/cascade-core/pricing.ts';
import { longStayLine } from '../_shared/cascade-core/inquiry.ts';
import { CAPTION_MAX, guestFollowUp, hostDoLine, overpaymentLines, priorUseLines, verdictLine, verdictOf, type Lang, type PriorUse } from './followup.ts';
import { readReceipt, recordReceiptCandidate, sha256Hex, type ReceiptRead } from '../_shared/receipt-ocr.ts'; // phase 2: moved from this file
import { storePayer } from './payer.ts';
import { fileName, type HostFile, mailHost, receiptMail } from '../_shared/host-mail.ts';
import {
  buildReceiptObjectPath,
  validateReceiptUpload,
  verifyReceiptUploadToken,
} from '../_shared/receipt-security.ts';

const BUCKET = 'booking-receipts';
const MAX_RECEIPT_BYTES = 10 * 1024 * 1024;
const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, content-type, x-receipt-filename, x-pay-full',
  'Content-Type': 'application/json',
};

function response(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: CORS_HEADERS });
}

function tokenFromRequest(request: Request): string {
  const authorization = request.headers.get('authorization') ?? '';
  return authorization.replace(/^Bearer\s+/i, '').trim();
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers: CORS_HEADERS });
  if (request.method !== 'POST') return response({ error: 'method_not_allowed' }, 405);

  const uploadSecret = Deno.env.get('BOOKING_RECEIPT_UPLOAD_SECRET');
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!uploadSecret || !supabaseUrl || !serviceKey) return response({ error: 'receipt_upload_unavailable' }, 503);

  const claim = await verifyReceiptUploadToken(tokenFromRequest(request), uploadSecret);
  if (!claim) return response({ error: 'invalid_upload_token' }, 401);

  const declaredLength = Number(request.headers.get('content-length') ?? 0);
  if (!Number.isFinite(declaredLength) || declaredLength < 1 || declaredLength > MAX_RECEIPT_BYTES) {
    return response({ error: 'file_too_large' }, 413);
  }

  const bytes = new Uint8Array(await request.arrayBuffer());
  const db = createClient(supabaseUrl, serviceKey);
  const { data: booking, error: bookingError } = await db
    .from('booking_inquiries')
    .select('id, receipt_image_path, total_amount, status')
    .eq('id', claim.bookingId)
    .maybeSingle();
  if (bookingError || !booking) return response({ error: 'invalid_upload_token' }, 401);
  // A request the host declined, or whose hold was released: a receipt would only tell the guest that a stay is being prepared.
  if (booking.status === 'cancelled' || booking.status === 'expired') return response({ error: 'booking_closed' }, 410);

  const validation = validateReceiptUpload({
    filename: request.headers.get('x-receipt-filename') ?? '',
    mimeType: request.headers.get('content-type') ?? '',
    bytes,
    contentLength: bytes.byteLength,
    existingReceiptPath: booking.receipt_image_path,
  });
  if (!validation.ok) return response({ error: validation.error }, validation.error === 'file_too_large' ? 413 : validation.error === 'receipt_already_uploaded' ? 409 : 400);

  const objectPath = buildReceiptObjectPath(claim.bookingId, claim.nonce, validation.extension);
  const { error: uploadError } = await db.storage.from(BUCKET).upload(objectPath, bytes, {
    contentType: request.headers.get('content-type') ?? undefined,
    upsert: false,
  });
  if (uploadError) return response({ error: 'receipt_upload_failed' }, 500);

  // SPEC-34 (D-262), kept for compatibility (s138): a request created before the pay-in-full rule may still hold the 50% fee.
  // x-pay-full: true on a pending request makes the expected amount the stored total (never a client figure). New requests are
  // already stored at the total, so the header changes nothing for them.
  const payFull = request.headers.get('x-pay-full') === 'true' && booking.status === 'pending' && Number(booking.total_amount) > 0;
  const { data: updated, error: updateError } = await db
    .from('booking_inquiries')
    .update(payFull ? { receipt_image_path: objectPath, deposit_amount: Number(booking.total_amount) } : { receipt_image_path: objectPath })
    .eq('id', claim.bookingId)
    .is('receipt_image_path', null)
    .select('id')
    .maybeSingle();
  if (updateError || !updated) {
    await db.storage.from(BUCKET).remove([objectPath]);
    return response({ error: 'receipt_already_uploaded' }, 409);
  }

  // v2 (session 26, hold-before-pay D-160 #1): the receipt is Finance's cue to review, so it goes to
  // the Finance group as its own card the moment it lands (before v2 no receipt was ever forwarded:
  // submit-booking ran before the upload and always said "pending or not provided").
  const edge = (globalThis as unknown as { EdgeRuntime?: { waitUntil(p: Promise<unknown>): void } }).EdgeRuntime;
  // v3 (session 27, booking PRD task 3): the upload is also the evidence producer Module C waited for —
  // OCR the proof, record_payment_evidence_candidate -> compare_booking_payment_evidence, then the card
  // carries what was read plus [Confirm]/[Decline] taps (telegram-expense bk_ok/bk_no -> a definer RPC
  // that maps the tapper's Telegram id to a staff profile). The dashboard link stays beside them (C1).
  const notify = produceEvidence(db, claim.bookingId, claim.nonce, bytes, request.headers.get('content-type') ?? '', objectPath)
    .then((ev) => Promise.all([notifyFinance(db, claim.bookingId, objectPath, ev), emailHost(db, claim.bookingId, ev, { mime: request.headers.get('content-type') ?? '', bytes })])).catch((e) => console.error('[upload-booking-receipt] finance card failed:', String(e)));
  if (edge?.waitUntil) edge.waitUntil(notify); else await notify;

  return response({ ok: true });
});

type Evidence = { read: ReceiptRead | null; candidateId: string | null; comparisonId: string | null; note: string | null; hash: string | null };

// deno-lint-ignore no-explicit-any
async function produceEvidence(db: any, bookingId: string, nonce: string, bytes: Uint8Array, mime: string, objectPath: string): Promise<Evidence> {
  // record booking phase 2: the OCR and the candidate write live in _shared/receipt-ocr.ts, one copy for this function and staff-payment-proof.
  const { read, note } = await readReceipt(bytes, mime, 'Cascade Guest Receipt', 'upload-booking-receipt');
  // SPEC-42 9a: keep who paid (first receipt wins) so /refund can be checked against it.
  await storePayer(db, bookingId, read);
  const hash = await sha256Hex(bytes); // computed once: the candidate row and the prior-use check share it
  const { candidateId: candId } = await recordReceiptCandidate(db, {
    bookingId, artifactId: `receipt:${nonce}`, idempotencyKey: `receipt-ocr:${bookingId}:${nonce}`, parserVersion: 'receipt-ocr-v1',
    hash, read, tag: 'upload-booking-receipt',
  });
  if (!candId) return { read, candidateId: null, comparisonId: null, note: note ?? 'evidence not recorded', hash };
  const { data: cmpId, error: mErr } = await db.rpc('compare_booking_payment_evidence', { p_booking_id: bookingId, p_candidate_ids: [candId] });
  if (mErr || !cmpId) { console.error('[upload-booking-receipt] compare', mErr?.message); return { read, candidateId: candId, comparisonId: null, note: note ?? 'comparison not recorded', hash }; }
  console.log(JSON.stringify({ event: 'payment_evidence_recorded', booking_id: bookingId, candidate_id: candId, comparison_id: cmpId, object: objectPath.length }));
  return { read, candidateId: candId, comparisonId: cmpId, note, hash };
}

// M4: one RPC, receipt_prior_use_v1, by image hash and/or reference across every OTHER booking of the property.
// Runs whenever the hash exists, even if no evidence candidate was recorded. Advisory: a missing hash or an RPC
// error yields [] (logged), so the Finance card always goes out.
// deno-lint-ignore no-explicit-any
export async function lookupPriorUse(db: any, propertyId: string | null, bookingId: string, ev: Evidence): Promise<PriorUse[]> {
  if (!ev.hash) return [];
  if (!propertyId) { console.warn('[upload-booking-receipt] prior use skipped: booking has no property_id'); return []; }
  const { data, error } = await db.rpc('receipt_prior_use_v1', { p_property_id: propertyId, p_content_hash: ev.hash, p_reference: ev.read?.reference ?? null, p_exclude_booking_id: bookingId });
  if (error) { console.error('[upload-booking-receipt] prior use', error.message); return []; }
  return (data ?? []) as PriorUse[];
}

/** The refundable deposit this booking was made with, else the house's. */
const depositFor = (b: { security_deposit_required?: unknown }) => b.security_deposit_required == null ? SECURITY_DEPOSIT_PHP : Number(b.security_deposit_required);

/** The host inbox gets the same facts as the Finance card (23 Dec 2026). Never throws, so it cannot cost Finance the card. */
// deno-lint-ignore no-explicit-any
export async function emailHost(db: any, bookingId: string, ev: Evidence, file?: Omit<HostFile, 'name'>): Promise<boolean> {
  try {
    const { data: b } = await db.from('booking_inquiries').select('property_id,guest_name,checkin_date,checkout_date,deposit_amount,total_amount,security_deposit_required').eq('id', bookingId).maybeSingle();
    if (!b) return false;
    const expected = Number(b.deposit_amount) > 0 ? Number(b.deposit_amount) : Number(b.total_amount), r = ev.read;
    const reused = (await lookupPriorUse(db, b.property_id == null ? null : String(b.property_id), bookingId, ev)).length > 0;
    const mail = receiptMail({ bookingId, guest: b.guest_name, checkin: String(b.checkin_date), checkout: String(b.checkout_date), expected,
      read: r?.amount ?? null, reference: r?.reference ?? null, channel: r?.channel ?? null, reused,
      verdict: verdictLine(verdictOf(r, expected, depositFor(b)), r?.amount ?? null, expected, Number(b.total_amount), depositFor(b)) });
    return await mailHost(db, { ...mail, files: file ? [{ name: fileName('Receipt', b.guest_name, file.mime), ...file }] : [] }, 'upload-booking-receipt');
  } catch (e) { console.error('[upload-booking-receipt] host mail', String(e).slice(0, 120)); return false; }
}

// deno-lint-ignore no-explicit-any
export async function notifyFinance(db: any, bookingId: string, objectPath: string, ev: Evidence): Promise<void> {
  const token = Deno.env.get('TELEGRAM_BOT_TOKEN'), chat = Deno.env.get('TELEGRAM_FINANCE_CHAT_ID');
  if (!token || !chat) return;
  const { data: b } = await db.from('booking_inquiries').select('property_id,guest_name,checkin_date,checkout_date,deposit_amount,total_amount,security_deposit_required,status').eq('id', bookingId).maybeSingle() as { data: Record<string, unknown> | null };
  if (!b) return;
  const ref = bookingId.slice(0, 8).toUpperCase();
  const peso = (n: unknown) => Number(n ?? 0).toLocaleString('en-PH');
  const expected = Number(b.deposit_amount) > 0 ? Number(b.deposit_amount) : Number(b.total_amount);
  const r = ev.read;
  const readLine = r && r.amount !== null
    ? `🔍 Read: ₱${peso(r.amount)}${r.channel ? ` via ${r.channel}` : ''}${r.reference ? ` · ref ${r.reference}` : ' · no reference seen'}${r.date ? ` · ${r.date}` : ''} · ${Math.round(r.confidence * 100)} %`
    : r ? '🔍 Read: no completed payment on this image (no amount found) — it may be the screen before sending'
    : `🔍 Not read automatically${ev.note ? ` (${ev.note})` : ''} — check the image`;
  // Session 29: a sample reply for the guest when the image is not a payment proof or the amount is short, in the
  // register of their Messenger thread (site uploads have no thread: English).
  const dep = depositFor(b), v = verdictOf(r, expected, dep);
  // SPEC-10 control 3: has this exact image, or this reference number, already been used on a
  // DIFFERENT booking here? record_payment_evidence_candidate only ever looked inside one booking,
  // so a screenshot resent under new dates was invisible. Advisory: if the read fails the card
  // still goes out, one warning poorer — it must never cost Finance the receipt itself.
  const priorUse = await lookupPriorUse(db, b.property_id == null ? null : String(b.property_id), bookingId, ev);
  const { data: th } = await db.from('concierge_threads').select('booking_flow').eq('booking_flow->>booking_id', bookingId).maybeSingle() as { data: { booking_flow?: { lang?: Lang } } | null };
  const sample = guestFollowUp(v, th?.booking_flow?.lang ?? 'en', String(b.guest_name ?? ''), expected, r?.amount ?? 0, legacyBalance({ total: b.total_amount, deposit: b.deposit_amount, nights: nightsBetween(b.checkin_date, b.checkout_date) }) ?? 0); // rule 8: an old-rule booking still owes its balance
  const verdict = verdictLine(v, r?.amount ?? null, expected, Number(b.total_amount), dep); // s138: stay paid / deposit still due, or both received
  const stayFull = Number(b.total_amount) > 0 && expected >= Number(b.total_amount) - 0.5;
  // SPEC-10 control 2: the old Do line said "Confirm only once the payment is real" without saying
  // how you would know. hostDoLine names the one check a forged screenshot cannot survive — the
  // money being in the wallet. It returns null for not_proof / unread, where there is no amount to
  // go looking for, and the two original lines still apply there.
  const doLine = ev.comparisonId
    ? (hostDoLine(v, r?.amount ?? null, r?.reference ?? null)
       ?? (sample ? 'Do: open the image. If no full payment shows, reply to the guest; Confirm only once the payment is real.'
                  : 'Do: open the image, then tap Confirm if the payment is real — Decline if not.'))
    : 'Do: review in the dashboard (evidence row was not recorded).';
  // R2-2: a 28+ night request keeps its long-stay line right above the Confirm button, so the host cannot confirm it as an ordinary stay.
  const longLine = longStayLine({ nights: nightsBetween(b.checkin_date, b.checkout_date), total_amount: Number(b.total_amount), deposit_amount: b.deposit_amount == null ? null : Number(b.deposit_amount) });
  const caption = withHeader('finance', `receipt ${ref}`, groups(
    longLine ? [longLine] : [],
    priorUseLines(priorUse),
    [`📎 Receipt uploaded — ${b.guest_name}`, `📅 ${b.checkin_date} → ${b.checkout_date} · status ${b.status}`],
    [stayFull ? `💳 Expected: ₱${peso(b.total_amount)} (the full stay), plus the ₱${peso(dep)} refundable deposit by the day before check-in` : `💳 Expected: ₱${peso(b.deposit_amount)} of ₱${peso(b.total_amount)}`, readLine, verdict],
    v === 'over' && r?.amount != null ? overpaymentLines(r.amount, expected) : [],
    [doLine, `🔗 https://cascadereservations-del.github.io/cascade-admin-dashboard/#/bookings/direct/${bookingId}`],
    sample ? doSend('the guest', sample) : [],
  ));
  const { data: signed } = await db.storage.from(BUCKET).createSignedUrl(objectPath, 3600);
  const url = signed?.signedUrl;
  const isImage = /\.(jpe?g|png|webp)$/i.test(objectPath);
  const reply_markup = autoKeyboard(caption, ev.comparisonId
    ? [{ text: '✅ Confirm booking', callback_data: `bk_ok:${ev.comparisonId}` }, { text: '❌ Decline', callback_data: `bk_no:${ev.comparisonId}` }]
    : []);
  const send = async (method: string, payload: Record<string, unknown>) => {
    const res = await fetch(`https://api.telegram.org/bot${token}/${method}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(payload), signal: AbortSignal.timeout(20_000) });
    if (!res.ok) console.error('[upload-booking-receipt] telegram non-ok', res.status, (await res.text().catch(() => '')).slice(0, 200));
  };
  const attach = isImage ? 'photo' : 'document';
  // SPEC-10: Telegram caps a photo CAPTION at 1024 characters. Before the fraud lines the card never
  // came near it; a card carrying the duplicate group, the overpayment group AND a sample reply is
  // about 1150, and the old `.slice(0, 1024)` would have cut exactly the tail — the 📨 line that the
  // Copy / Revise taps read back off the message. When the card is too long the image goes up bare
  // and the card follows as its own message, which is where the buttons go: the tap handler reads
  // whichever message it was tapped on, so they must travel with the text, not the picture.
  if (url && caption.length > CAPTION_MAX) {
    await send(isImage ? 'sendPhoto' : 'sendDocument', { chat_id: chat, [attach]: url });
    await send('sendMessage', { chat_id: chat, text: caption, reply_markup });
    return;
  }
  if (url) await send(isImage ? 'sendPhoto' : 'sendDocument', { chat_id: chat, [attach]: url, caption, reply_markup });
  else await send('sendMessage', { chat_id: chat, text: caption, reply_markup });
}
