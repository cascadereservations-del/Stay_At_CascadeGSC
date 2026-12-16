// staff-payment-proof v1 (record booking phase 2, plan 1.4). verify_jwt = true; the caller must hold manage_booking
// (current_staff_authorized with the caller's own JWT). The rules live here and are unit tested; index.ts wires the real database.
//
// REQUEST: POST, Authorization: Bearer <staff JWT>. Parameters travel in headers, the image (if any) is the raw body:
//   x-mode            read | store | view | chat_list | read_pay_request
//   x-receipt-filename  the picked file's name (a basename; never stored)
//   x-booking-id      uuid (store: required; read: optional, so its own evidence is not called "used before"; chat_list: or x-psid)
//   x-payment-id      uuid (store: optional, null = payment row 1 of the booking; view: required)
//   x-upload-key      store: 16-64 of A-Za-z0-9- chosen by the client once per file; a retry reuses it (same object name)
//   x-psid, x-chat-image-id   read/store: take the image from the guest's Messenger thread instead of the body (G-F2);
//                     the id is one returned by chat_list for that thread
//   x-pay-request-id  read_pay_request: the staff pay request (uuid). That mode needs approve_payment (owner, admin, finance) instead of
//                     manage_booking, like staff_pay_admin_settle_v1; the image is the body only (JPEG, PNG, WebP); nothing is stored.
// RESPONSES (JSON): {ok:true, outcome:'read'|'attached'|'url'|'images', ...} or {ok:false, error:'<code>'} with a status.
// Owner rules: no guest text, name, PSID or OCR text in a log (ids, lengths and codes only).
import { validateReceiptUpload } from '../_shared/receipt-security.ts';
import { sha256Hex, type ReceiptRead } from '../_shared/receipt-ocr.ts';

export const PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
export const BUCKET = 'booking-receipts';
export const MAX_BYTES = 10 * 1024 * 1024;
export const MAX_CHAT_IMAGES = 12;
export const MAX_THUMB_CHARS = 82_000; // a 60 KB image is about 80,000 base64 characters
export const MAX_CALLS_PER_HOUR = 60; // llm_usage has no actor column, so this counts every caller together
export const AMOUNT_TOLERANCE = 1; // PHP: a read that differs from the payment by more than this goes to Finance (G-P2)
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const KEY = /^[A-Za-z0-9-]{16,64}$/;
const PSID = /^\d{5,30}$/;
const CHAT_ID = /^[A-Za-z0-9_=:.-]{3,300}\.\d{1,2}$/;

export const CORS: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, x-client-info, content-type, x-mode, x-receipt-filename, x-booking-id, x-payment-id, x-upload-key, x-psid, x-chat-image-id, x-pay-request-id',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Max-Age': '86400',
};

export type PriorUse = { booking_id: string; guest_name: string | null; seen_at: string; match: 'image' | 'reference' };
export type PaymentRow = { id: string; booking_id: string; kind: string; amount: number; proof_path: string | null; content_hash: string | null; voided_at: string | null };
export type BookingRow = { id: string; property_id: string; status: string; source: string };
export type Auth = { ok: true; can: (propertyId: string, action?: 'manage_booking' | 'approve_payment') => Promise<boolean> } | { ok: false; status: number; error: string };
export type PayRequestRow = { id: string; ref: string; property_id: string; status: string };
export type PayPriorUse = { pay_request_id: string; ref: string; seen_at: string; match: 'image' | 'reference' };
export type ProofSet = { ok: boolean; outcome: string; already_processed?: boolean; field?: string; reason?: string };
export type FinanceNote = { bookingId: string; key: string; kind: string; paid: number; readAmount: number | null; priorCount: number };

export type Deps = {
  authenticate(token: string): Promise<Auth>;
  loadBooking(id: string): Promise<BookingRow | null>;
  payment(id: string): Promise<PaymentRow | null>;
  paymentFirst(bookingId: string): Promise<string | null>;
  priorUse(propertyId: string, hash: string, reference: string | null, excludeBooking: string | null): Promise<PriorUse[]>;
  upload(path: string, bytes: Uint8Array, mime: string): Promise<'ok' | 'exists' | 'error'>;
  download(path: string): Promise<Uint8Array | null>;
  remove(path: string): Promise<void>;
  ocr(bytes: Uint8Array, mime: string): Promise<{ read: ReceiptRead | null; note: string | null }>;
  candidate(bookingId: string, uploadKey: string, hash: string, read: ReceiptRead | null): Promise<string | null>;
  proofSet(paymentId: string, path: string, hash: string, candidateId: string | null): Promise<ProofSet | null>;
  signedUrl(path: string): Promise<string | null>;
  psidOf(bookingId: string): Promise<string | null>;
  threadExists(psid: string): Promise<boolean>;
  chatImages(psid: string): Promise<{ ok: boolean; images: Array<{ id: string; at: string; thumb?: string }> }>;
  chatImage(psid: string, imageId: string): Promise<{ bytes: Uint8Array; mime: string } | null>;
  recentCalls(): Promise<number>;
  payRequest(id: string): Promise<PayRequestRow | null>;
  /** staff pay proofs that staff_pay_admin_settle_v1 stored with this hash or this normalised reference, other than excludeId */
  payPriorUse(hash: string, reference: string | null, excludeId: string): Promise<PayPriorUse[]>;
  /** true = this upload key had no Finance line yet and now holds the claim; false = already claimed (never a second line). */
  /** 'claimed' = first for this key; 'held' = a marker already exists (duplicate); 'error' = storage failed, so nothing is known */
  claimFinance(bookingId: string, uploadKey: string): Promise<'claimed' | 'held' | 'error'>;
  /** gives the claim back when the send itself failed, so a retry with the same key can send it */
  releaseFinance(bookingId: string, uploadKey: string): Promise<void>;
  notifyFinance(n: FinanceNote): Promise<void>;
  log(line: string): void;
};

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
}
const fail = (error: string, status: number, extra: Record<string, unknown> = {}) => json({ ok: false, error, ...extra }, status);

/** OCR notes (words for a human) as codes for the app. */
export function noteCode(note: string | null): string | null {
  if (!note) return null;
  if (/^PDF/.test(note)) return 'pdf';
  if (/no vision key/.test(note)) return 'no_vision_key';
  return 'ocr_failed';
}

/** The model's free-text wallet name -> a short fixed set; unknown text is 'other', never passed on. */
export function channelOf(c: string | null | undefined): 'gcash' | 'maya' | 'bank' | 'cash' | 'other' | null {
  const t = String(c ?? '').toLowerCase().replace(/[^a-z]/g, '');
  if (!t) return null;
  if (t === 'gcash') return 'gcash';
  if (t === 'maya' || t === 'paymaya') return 'maya';
  if (t === 'cash') return 'cash';
  return /bank|bpi|bdo|pnb|rcbc/.test(t) ? 'bank' : 'other';
}
const readOut = (r: ReceiptRead | null) => r ? { amount: r.amount, reference: r.reference, date: r.date, channel: r.channel, confidence: r.confidence } : null;
/** A reference as staff_pay_admin_settle_v1 stores it (upper case, A-Z0-9 only); null when settle could not store it (not 4 to 64 long). */
export function payRef(ref: string | null): string | null {
  const r = (ref ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '');
  return r.length >= 4 && r.length <= 64 ? r : null;
}
const priorOut = (p: PriorUse[]) => p.map((x) => ({ booking_id: x.booking_id, guest_name: x.guest_name, seen_at: x.seen_at, match: x.match }));

type Acquired = { bytes: Uint8Array; mime: string; filename: string };

export async function handleProof(req: Request, deps: Deps): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return fail('method_not_allowed', 405);

  const m = /^Bearer\s+([^\s]+)$/i.exec(req.headers.get('authorization') ?? '');
  if (!m) return fail('authentication_required', 401);
  const auth = await deps.authenticate(m[1]).catch(() => null);
  if (!auth) return fail('staff_auth_unavailable', 503);
  if (!auth.ok) return fail(auth.error, auth.status);
  const h = (k: string) => (req.headers.get(k) ?? '').trim();
  const mode = h('x-mode');
  const payMode = mode === 'read_pay_request'; // staff_pay_admin_settle_v1's gate: approve_payment on the property, then the request on it
  if (!(await auth.can(PROPERTY_ID, payMode ? 'approve_payment' : 'manage_booking').catch(() => false))) return fail('staff_access_denied', 403);
  const bookingId = h('x-booking-id').toLowerCase(), paymentId = h('x-payment-id').toLowerCase(), uploadKey = h('x-upload-key'), psidHdr = h('x-psid'), chatId = h('x-chat-image-id');
  if (bookingId && !UUID.test(bookingId)) return fail('invalid_booking_id', 400);
  if (paymentId && !UUID.test(paymentId)) return fail('invalid_payment_id', 400);
  if (psidHdr && !PSID.test(psidHdr)) return fail('invalid_psid', 400);
  if (chatId && !CHAT_ID.test(chatId)) return fail('invalid_chat_image_id', 400);

  // ---- view: a one-hour link to one payment's proof ---------------------------------------------------------------------------------------------
  if (mode === 'view') {
    if (!paymentId) return fail('invalid_payment_id', 400);
    const p = await deps.payment(paymentId).catch(() => null);
    if (!p) return fail('payment_not_found', 404);
    const b = await deps.loadBooking(p.booking_id).catch(() => null);
    if (!b || !(await auth.can(b.property_id).catch(() => false))) return fail('staff_access_denied', 403);
    if (!p.proof_path) return fail('no_proof', 404);
    const url = await deps.signedUrl(p.proof_path).catch(() => null);
    if (!url) return fail('sign_failed', 502);
    return json({ ok: true, outcome: 'url', url, expires_in: 3600 });
  }

  // ---- chat_list: the guest's own images in the thread (nothing is picked automatically) ---------------------------------------------------------
  if (mode === 'chat_list') {
    const psid = await resolvePsid(deps, bookingId, psidHdr);
    if (!psid.ok) return fail(psid.error, psid.status);
    const r = await deps.chatImages(psid.psid).catch(() => ({ ok: false, images: [] }));
    if (!r.ok) return fail('chat_unavailable', 502);
    const images = r.images.slice(0, MAX_CHAT_IMAGES).map((i) => ({
      id: i.id, at: i.at,
      ...(typeof i.thumb === 'string' && /^data:image\/(?:jpeg|png|webp);base64,[A-Za-z0-9+/=]+$/.test(i.thumb) && i.thumb.length <= MAX_THUMB_CHARS ? { thumb: i.thumb } : {}),
    }));
    deps.log(JSON.stringify({ event: 'staff_payment_proof', mode, outcome: 'images', count: images.length, thumbs: images.filter((i) => 'thumb' in i).length }));
    return json({ ok: true, outcome: 'images', images });
  }

  if (mode !== 'read' && mode !== 'store' && !payMode) return fail('invalid_mode', 400);
  let payReq: PayRequestRow | null = null;
  if (payMode) {
    const prId = h('x-pay-request-id').toLowerCase();
    if (!UUID.test(prId)) return fail('invalid_pay_request_id', 400);
    payReq = await deps.payRequest(prId).catch(() => null);
    if (!payReq || payReq.property_id !== PROPERTY_ID) return fail('pay_request_not_found', 404);
    if (!(await auth.can(payReq.property_id, 'approve_payment').catch(() => false))) return fail('staff_access_denied', 403);
    if (payReq.status !== 'requested' && payReq.status !== 'paying') return fail('pay_request_closed', 409);
  }
  if (mode === 'store') {
    if (!bookingId) return fail('invalid_booking_id', 400);
    if (!KEY.test(uploadKey)) return fail('invalid_upload_key', 400);
  }
  if (await deps.recentCalls().catch(() => Infinity) >= MAX_CALLS_PER_HOUR) return fail('too_many_reads', 429);

  // ---- the image ---------------------------------------------------------------------------------------------------------------------------------
  let img: Acquired;
  if (chatId && !payMode) {
    const psid = await resolvePsid(deps, bookingId, psidHdr);
    if (!psid.ok) return fail(psid.error, psid.status);
    const got = await deps.chatImage(psid.psid, chatId).catch(() => null);
    if (!got) return fail('chat_image_unavailable', 404);
    img = { bytes: got.bytes, mime: got.mime, filename: 'chat-image' };
  } else {
    const declared = Number(req.headers.get('content-length') ?? 0);
    if (!Number.isFinite(declared) || declared < 1) return fail('file_required', 400);
    if (declared > MAX_BYTES) return fail('file_too_large', 413);
    img = { bytes: new Uint8Array(await req.arrayBuffer()), mime: h('content-type').split(';')[0].trim().toLowerCase(), filename: h('x-receipt-filename') || 'receipt' };
  }
  const v = validateReceiptUpload({ filename: img.filename, mimeType: img.mime, bytes: img.bytes, contentLength: img.bytes.byteLength, existingReceiptPath: null });
  if (!v.ok) return fail(v.error, v.error === 'file_too_large' ? 413 : v.error === 'unsupported_file_type' ? 415 : 400);
  if (payMode && !/^image\/(?:jpeg|png|webp)$/.test(img.mime)) return fail('unsupported_file_type', 415); // the contract has no 'pdf' note
  const hash = await sha256Hex(img.bytes);

  // ---- read: OCR only, nothing stored ------------------------------------------------------------------------------------------------------------
  if (mode === 'read') {
    const { read, note } = await deps.ocr(img.bytes, img.mime);
    const prior = await deps.priorUse(PROPERTY_ID, hash, read?.reference ?? null, bookingId || null).catch(() => [] as PriorUse[]);
    deps.log(JSON.stringify({ event: 'staff_payment_proof', mode, outcome: 'read', bytes: img.bytes.byteLength, ext: v.extension, read: !!read, prior: prior.length }));
    return json({ ok: true, outcome: 'read', read: readOut(read), note: noteCode(note), prior_use: priorOut(prior), image_hash: hash });
  }

  // ---- read_pay_request: the same OCR and prior use as read, plus the staff pay proofs settle stored; nothing stored ------------------------------
  if (payReq) {
    const { read, note } = await deps.ocr(img.bytes, img.mime);
    const ref = read?.reference ?? null;
    let prior_checked = true; // false = a lookup failed, so an empty prior_use is not "nothing found"
    const [guest, staff] = await Promise.all([
      deps.priorUse(payReq.property_id, hash, ref, null).catch(() => { prior_checked = false; return [] as PriorUse[]; }),
      deps.payPriorUse(hash, payRef(ref), payReq.id).catch(() => { prior_checked = false; return [] as PayPriorUse[]; }),
    ]);
    const prior = [
      ...staff.filter((x) => x.pay_request_id !== payReq!.id).map((x) => ({ pay_request_id: x.pay_request_id, ref: x.ref, match: x.match, seen_at: x.seen_at })),
      ...guest.map((x) => ({ booking_id: x.booking_id, match: x.match, seen_at: x.seen_at })),
    ].sort((a, b) => Number(b.match === 'image') - Number(a.match === 'image') || String(b.seen_at).localeCompare(String(a.seen_at)));
    deps.log(JSON.stringify({ event: 'staff_payment_proof', mode, outcome: 'read', bytes: img.bytes.byteLength, ext: v.extension, read: !!read, prior: prior.length }));
    return json({ ok: true, outcome: 'read', read: read ? { amount: read.amount, reference: read.reference, date: read.date, channel: channelOf(read.channel) } : null, note: noteCode(note), prior_use: prior, prior_checked });
  }

  // ---- store -------------------------------------------------------------------------------------------------------------------------------------
  const booking = await deps.loadBooking(bookingId).catch(() => null);
  if (!booking || booking.source !== 'direct') return fail('booking_not_found', 404);
  if (!(await auth.can(booking.property_id).catch(() => false))) return fail('staff_access_denied', 403);
  if (booking.status !== 'confirmed') return fail('booking_not_confirmed', 409, { status: booking.status });

  let payId: string | null;
  if (paymentId) payId = paymentId; else payId = await deps.paymentFirst(bookingId).catch(() => null);
  if (!payId) return fail('no_payment', 409); // payment row 1 does not exist: never invented here
  const pay = await deps.payment(payId).catch(() => null);
  if (!pay || pay.booking_id !== bookingId) return fail('payment_not_found', 404);
  if (pay.voided_at) return fail('payment_voided', 409);

  const path = `staff/${bookingId}/${uploadKey}.${v.extension}`;
  if (pay.proof_path && !(pay.proof_path === path && pay.content_hash === hash)) return fail('proof_exists', 409, { payment_id: pay.id });

  let uploadedNow = false;
  if (!pay.proof_path) {
    const up = await deps.upload(path, img.bytes, img.mime);
    if (up === 'error') return fail('upload_failed', 502);
    if (up === 'exists') {
      // a retry of the same key: the object may be there from a failed attempt; it must be the same image
      const there = await deps.download(path).catch(() => null);
      if (!there || await sha256Hex(there) !== hash) return fail('key_reused', 409);
    } else uploadedNow = true;
  }

  // First attach, or a retry of the same key after a lost answer (same path and hash already attached): both read the image and settle the
  // Finance line, so a lost answer never swallows it. The candidate is idempotent by upload key; the Finance claim is keyed on it too.
  const first = !pay.proof_path;
  const { read, note } = await deps.ocr(img.bytes, img.mime);
  const candidateId = await deps.candidate(bookingId, uploadKey, hash, read).catch(() => null);
  const set = await deps.proofSet(pay.id, path, hash, candidateId).catch(() => null);
  if (!set) return fail('proof_set_failed', 502); // ambiguous: the object stays, a retry with the same key settles it
  if (!set.ok) {
    if (uploadedNow) await deps.remove(path).catch(() => {});
    const status = set.outcome === 'invalid_input' ? 400 : 409;
    return fail(set.outcome, status, { ...(set.field ? { field: set.field } : {}), ...(set.reason ? { reason: set.reason } : {}) });
  }

  const prior = await deps.priorUse(booking.property_id, hash, read?.reference ?? null, bookingId).catch(() => [] as PriorUse[]);
  const differs = !!read && read.amount != null && Math.abs(read.amount - pay.amount) > AMOUNT_TOLERANCE;
  const flagged = differs || prior.length > 0;
  let finance: 'sent' | 'held' | 'failed' | 'error' | 'none' = 'none';
  if (flagged) {
    // A storage error is not "already claimed": the line is sent anyway (a rare duplicate beats a lost line).
    const claim = await deps.claimFinance(bookingId, uploadKey).catch(() => 'error' as const);
    if (claim === 'held') finance = 'held';
    else {
      let sent = true;
      await deps.notifyFinance({ bookingId, key: uploadKey, kind: pay.kind, paid: pay.amount, readAmount: read?.amount ?? null, priorCount: prior.length }).catch(() => { sent = false; });
      if (!sent) { if (claim === 'claimed') await deps.releaseFinance(bookingId, uploadKey).catch(() => {}); finance = 'failed'; }
      else finance = claim === 'error' ? 'error' : 'sent';
    }
  }
  deps.log(JSON.stringify({ event: 'staff_payment_proof', mode, outcome: 'attached', booking_id: bookingId, payment_id: pay.id, bytes: img.bytes.byteLength, ext: v.extension, already: !!set.already_processed, read: !!read, prior: prior.length, flagged, finance, retry: !first }));
  return json({
    ok: true, outcome: 'attached', already_processed: !!set.already_processed, payment_id: pay.id, booking_id: bookingId,
    read: readOut(read), note: noteCode(note), prior_use: priorOut(prior), flagged,
  });
}

/** With a booking id the PSID is the booking's own thread (G-F2): a different x-psid is refused, never followed. */
async function resolvePsid(deps: Deps, bookingId: string, psidHdr: string): Promise<{ ok: true; psid: string } | { ok: false; error: string; status: number }> {
  let psid = psidHdr;
  if (bookingId) {
    const own = (await deps.psidOf(bookingId).catch(() => null)) ?? '';
    if (!own) return { ok: false, error: 'no_thread', status: 404 };
    if (psidHdr && psidHdr !== own) return { ok: false, error: 'psid_mismatch', status: 409 };
    psid = own;
  }
  if (!psid) return { ok: false, error: 'no_thread', status: 404 };
  if (!(await deps.threadExists(psid).catch(() => false))) return { ok: false, error: 'no_thread', status: 404 };
  return { ok: true, psid };
}
