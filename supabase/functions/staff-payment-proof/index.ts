// staff-payment-proof v1: see logic.ts for the request shape and the rules. verify_jwt = true; manage_booking (approve_payment for read_pay_request) is checked again inside.
// BUNDLES _shared/receipt-ocr.ts + receipt-security.ts + facebook-graph.ts + cascade-core/vision.ts + providers.ts (via vision): a change to any
// of them must redeploy this function too. The Page token (META_PAGE_TOKEN) is read from the project-wide Edge secrets.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { downloadImage, guestImages, PSID_RE, withThumbs } from '../_shared/facebook-graph.ts';
import { readReceipt, recordReceiptCandidate } from '../_shared/receipt-ocr.ts';
import { groups, withHeader } from '../_shared/cascade-core/format.ts';
import { BUCKET, handleProof, json, PROPERTY_ID, type Deps, type PaymentRow, type PayPriorUse } from './logic.ts';

const TITLE = 'Cascade Staff Proof';
const TAG = 'staff-payment-proof';

function realDeps(): Deps | null {
  const url = Deno.env.get('SUPABASE_URL'), anon = Deno.env.get('SUPABASE_ANON_KEY'), service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !anon || !service) return null;
  const db = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const token = () => Deno.env.get('META_PAGE_TOKEN') ?? '';
  return {
    async authenticate(jwt) {
      const me = createClient(url, anon, {
        global: { headers: { Authorization: `Bearer ${jwt}` } },
        auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      });
      const { data, error } = await me.auth.getUser(jwt);
      if (error || !data.user) return { ok: false, status: 401, error: 'invalid_or_expired_session' };
      return {
        ok: true,
        async can(propertyId, action = 'manage_booking') { // the caller's own session decides; approve_payment = owner, admin, finance
          const { data: allowed, error: e } = await me.rpc('current_staff_authorized', { p_action: action, p_property_id: propertyId });
          return !e && allowed === true;
        },
      };
    },
    async loadBooking(id) {
      const { data } = await db.from('booking_inquiries').select('id, property_id, status, source').eq('id', id).maybeSingle();
      return data ? { id: data.id, property_id: data.property_id, status: data.status, source: data.source } : null;
    },
    async payment(id) {
      const { data } = await db.from('booking_payments').select('id, booking_id, kind, amount, proof_path, content_hash, voided_at').eq('id', id).maybeSingle();
      return data ? { ...data, amount: Number(data.amount) } as PaymentRow : null;
    },
    async paymentFirst(bookingId) {
      const { data, error } = await db.rpc('booking_payment_first_v1', { p_booking_id: bookingId });
      if (error) throw new Error('payment_first');
      return (data as string | null) ?? null;
    },
    async priorUse(propertyId, hash, reference, excludeBooking) {
      const { data, error } = await db.rpc('receipt_prior_use_v1', { p_property_id: propertyId, p_content_hash: hash, p_reference: reference, p_exclude_booking_id: excludeBooking });
      if (error) throw new Error('prior_use');
      return (data ?? []) as never;
    },
    async upload(path, bytes, mime) {
      const { error } = await db.storage.from(BUCKET).upload(path, bytes, { contentType: mime, upsert: false });
      if (!error) return 'ok';
      return /already exists|Duplicate|409/i.test(String((error as { message?: string; statusCode?: string }).message ?? '') + String((error as { statusCode?: string }).statusCode ?? '')) ? 'exists' : 'error';
    },
    async download(path) {
      const { data, error } = await db.storage.from(BUCKET).download(path);
      return error || !data ? null : new Uint8Array(await data.arrayBuffer());
    },
    async remove(path) { await db.storage.from(BUCKET).remove([path]); },
    ocr: (bytes, mime) => readReceipt(bytes, mime, TITLE, TAG),
    async candidate(bookingId, uploadKey, hash, read) {
      const r = await recordReceiptCandidate(db, {
        bookingId, artifactId: `staff-receipt:${uploadKey}`, idempotencyKey: `staff-receipt-ocr:${bookingId}:${uploadKey}`,
        parserVersion: 'staff-receipt-v1', hash, read, tag: TAG,
      });
      return r.candidateId;
    },
    async proofSet(paymentId, path, hash, candidateId) {
      const { data, error } = await db.rpc('booking_payment_proof_set_v1', { p_payment_id: paymentId, p_path: path, p_hash: hash, p_candidate_id: candidateId });
      return error ? null : data;
    },
    async signedUrl(path) {
      const { data } = await db.storage.from(BUCKET).createSignedUrl(path, 3600);
      return data?.signedUrl ?? null;
    },
    async psidOf(bookingId) {
      const { data } = await db.rpc('guest_facebook_target_v1', { p_booking_id: bookingId });
      return data?.ok === true && typeof data.psid === 'string' ? data.psid : null;
    },
    async threadExists(psid) {
      if (!PSID_RE.test(psid)) return false;
      const { data } = await db.from('concierge_threads').select('psid').eq('psid', psid).maybeSingle();
      return !!data;
    },
    async chatImages(psid) {
      const r = await guestImages(psid, token());
      if (!r.ok) console.error(`[${TAG}] graph images status`, r.status);
      return { ok: r.ok, images: r.ok ? await withThumbs(r.images, 12) : [] };
    },
    async chatImage(psid, imageId) {
      const r = await guestImages(psid, token()); // re-listed on every pick: the caller never supplies a URL
      const hit = r.images.find((i) => i.id === imageId);
      return hit ? await downloadImage(hit.url) : null;
    },
    async recentCalls() {
      const { count, error } = await db.from('llm_usage').select('id', { count: 'exact', head: true }).eq('title', TITLE).gte('at', new Date(Date.now() - 3600_000).toISOString());
      if (error) throw error;
      return count ?? 0;
    },
    async payRequest(id) {
      const { data } = await db.from('staff_pay_requests').select('id, ref, property_id, status').eq('id', id).maybeSingle();
      return data ? { id: data.id, ref: data.ref, property_id: data.property_id, status: data.status } : null;
    },
    // The columns staff_pay_admin_settle_v1 checks for a duplicate (proof_sha256, proof_reference), across every request like settle does.
    // proof_sha256 is the hash of the JPEG the app re-encodes before upload (CSPay.uploadPhoto), not of the picked file this mode reads, so an image
    // match only hits on identical bytes; the reference match (settle's normalised form, see payRef) is the dependable one.
    async payPriorUse(hash, reference, excludeId) {
      const or = [`proof_sha256.eq.${hash}`, ...(reference ? [`proof_reference.eq.${reference}`] : [])].join(','); // hex and A-Z0-9 only
      const { data, error } = await db.from('staff_pay_requests').select('id, ref, proof_sha256, paid_at, updated_at').eq('property_id', PROPERTY_ID).neq('id', excludeId).or(or).limit(3);
      if (error) throw new Error('pay_prior_use');
      return ((data ?? []) as Array<{ id: string; ref: string; proof_sha256: string | null; paid_at: string | null; updated_at: string }>).map((r): PayPriorUse => ({ pay_request_id: r.id, ref: r.ref, seen_at: r.paid_at ?? r.updated_at, match: r.proof_sha256 === hash ? 'image' : 'reference' }));
    },
    // One Finance line per upload key: a marker object is created first (it fails when the key already holds one). The bucket only takes image
    // types, so the marker is one byte declared image/png; it is never listed or served.
    async claimFinance(bookingId, uploadKey) {
      const { error } = await db.storage.from(BUCKET).upload(`staff/${bookingId}/${uploadKey}.finance`, new Uint8Array([0]), { contentType: 'image/png', upsert: false });
      if (!error) return 'claimed';
      const m = `${(error as { statusCode?: string | number }).statusCode ?? ''} ${(error as { message?: string }).message ?? ''}`.toLowerCase();
      return /409|already exists|duplicate/.test(m) ? 'held' : 'error'; // only a duplicate is "held"; any other failure is 'error'
    },
    async releaseFinance(bookingId, uploadKey) { await db.storage.from(BUCKET).remove([`staff/${bookingId}/${uploadKey}.finance`]); },
    async notifyFinance(n) {
      const tg = Deno.env.get('TELEGRAM_BOT_TOKEN'), chat = Deno.env.get('TELEGRAM_FINANCE_CHAT_ID');
      if (!tg || !chat) return;
      const peso = (x: number) => `₱${x.toLocaleString('en-PH')}`;
      const text = withHeader('finance', `staff receipt ${n.bookingId.slice(0, 8).toUpperCase()}`, groups(
        [`📎 A staff receipt was attached to a ${n.kind === 'security_deposit' ? 'security deposit' : 'stay'} payment of ${peso(n.paid)}.`],
        [n.readAmount != null ? `🔍 The image reads ${peso(n.readAmount)}.` : '', n.priorCount ? `⚠️ This image or reference was used on ${n.priorCount} other booking${n.priorCount > 1 ? 's' : ''}.` : ''],
        ['Do: open the payment in Staff and check it against the wallet.'],
      ));
      const r = await fetch(`https://api.telegram.org/bot${tg}/sendMessage`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ chat_id: chat, text, disable_web_page_preview: true }), signal: AbortSignal.timeout(10_000),
      });
      if (!r.ok) throw new Error('telegram_failed'); // the caller gives the claim back so a retry with the same key can send it
    },
    log: (line) => console.log(line),
  };
}

Deno.serve(async (req: Request) => {
  const deps = realDeps();
  if (!deps && req.method === 'POST') return json({ ok: false, error: 'staff_payment_proof_unavailable' }, 503);
  return handleProof(req, deps ?? ({} as Deps));
});
