// deno test --no-check --no-lock -A supabase/functions/staff-payment-proof/logic.test.ts
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { channelOf, handleProof, MAX_CALLS_PER_HOUR, noteCode, payRef, PROPERTY_ID, type Deps, type FinanceNote, type PaymentRow } from './logic.ts';
import { sha256Hex, type ReceiptRead } from '../_shared/receipt-ocr.ts';

const BID = '11111111-1111-4111-8111-111111111111';
const PID = '22222222-2222-4222-8222-222222222222';
const KEY = 'abcdef0123456789abcd';
const PRQ = 'aaaaaaaa-1111-4111-8111-111111111111';
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0x10, 1, 2, 3]);
const READ: ReceiptRead = { amount: 5400, reference: 'REF102975', date: '2026-11-28', sender_name: 'Secret Payer', channel: 'GCash', confidence: 0.9 };

type St = {
  uploads: Array<{ path: string; len: number }>; removed: string[]; proofSets: Array<{ pid: string; path: string; hash: string; cand: string | null }>;
  notes: FinanceNote[]; logs: string[]; ocrCalls: number; candidates: number; first: number; claims: Set<string>;
};
function setup(over: Partial<Deps> = {}, pay: Partial<PaymentRow> = {}) {
  const st: St = { uploads: [], removed: [], proofSets: [], notes: [], logs: [], ocrCalls: 0, candidates: 0, first: 0, claims: new Set() };
  const stored = new Map<string, Uint8Array>();
  const payment: PaymentRow = { id: PID, booking_id: BID, kind: 'stay', amount: 5400, proof_path: null, content_hash: null, voided_at: null, ...pay };
  const d: Deps = {
    authenticate: () => Promise.resolve({ ok: true, can: () => Promise.resolve(true) }),
    loadBooking: (id) => Promise.resolve(id === BID ? { id: BID, property_id: PROPERTY_ID, status: 'confirmed', source: 'direct' } : null),
    payment: (id) => Promise.resolve(id === PID ? payment : null),
    paymentFirst: () => { st.first++; return Promise.resolve(PID); },
    priorUse: () => Promise.resolve([]),
    upload: (path, bytes) => { if (stored.has(path)) return Promise.resolve('exists'); stored.set(path, bytes); st.uploads.push({ path, len: bytes.length }); return Promise.resolve('ok'); },
    download: (p) => Promise.resolve(stored.get(p) ?? null),
    remove: (p) => { st.removed.push(p); stored.delete(p); return Promise.resolve(); },
    ocr: () => { st.ocrCalls++; return Promise.resolve({ read: READ, note: null }); },
    candidate: () => { st.candidates++; return Promise.resolve('cand-1'); },
    proofSet: (pid, path, hash, cand) => { st.proofSets.push({ pid, path, hash, cand }); return Promise.resolve({ ok: true, outcome: 'attached', already_processed: false }); },
    signedUrl: () => Promise.resolve('https://signed.example/x'),
    psidOf: () => Promise.resolve('5551234567'),
    threadExists: (p) => Promise.resolve(p === '5551234567'),
    chatImages: () => Promise.resolve({ ok: true, images: [{ id: 'm_1.0', at: '2026-11-29T01:00:00+0000' }] }),
    chatImage: (_p, id) => Promise.resolve(id === 'm_1.0' ? { bytes: JPEG, mime: 'image/jpeg' } : null),
    recentCalls: () => Promise.resolve(0),
    payRequest: (id) => Promise.resolve(id === PRQ ? { id: PRQ, ref: 'AAAAAAAA', property_id: PROPERTY_ID, status: 'paying' } : null),
    payPriorUse: () => Promise.resolve([]),
    claimFinance: (b, k) => { const id = `${b}:${k}`; if (st.claims.has(id)) return Promise.resolve('held' as const); st.claims.add(id); return Promise.resolve('claimed' as const); },
    releaseFinance: (b, k) => { st.claims.delete(`${b}:${k}`); return Promise.resolve(); },
    notifyFinance: (n) => { st.notes.push(n); return Promise.resolve(); },
    log: (l) => st.logs.push(l),
    ...over,
  };
  return { d, st, stored };
}
function req(h: Record<string, string>, body: Uint8Array | null = JPEG, method = 'POST') {
  const headers: Record<string, string> = { authorization: 'Bearer jwt-token', 'x-receipt-filename': 'proof.jpg', ...h };
  if (body && method === 'POST') { headers['content-type'] ??= 'image/jpeg'; headers['content-length'] = String(body.byteLength); }
  return new Request('http://x/staff-payment-proof', { method, headers, body: method === 'POST' && body ? new Blob([body as BlobPart]) : undefined });
}
const store = (h: Record<string, string> = {}) => req({ 'x-mode': 'store', 'x-booking-id': BID, 'x-upload-key': KEY, 'content-type': 'image/jpeg', ...h });
const body = async (r: Response) => await r.json();

Deno.test('auth: no bearer 401, bad session, not manage_booking 403, auth outage 503; OPTIONS answers CORS', async () => {
  const { d } = setup();
  assertEquals((await handleProof(new Request('http://x', { method: 'POST' }), d)).status, 401);
  assertEquals((await handleProof(new Request('http://x', { method: 'OPTIONS' }), d)).status, 200);
  assertEquals((await handleProof(req({ 'x-mode': 'read' }, null, 'GET'), d)).status, 405);
  const bad = setup({ authenticate: () => Promise.resolve({ ok: false, status: 401, error: 'invalid_or_expired_session' }) });
  assertEquals((await handleProof(store(), bad.d)).status, 401);
  const nope = setup({ authenticate: () => Promise.resolve({ ok: true, can: () => Promise.resolve(false) }) });
  const r = await handleProof(store(), nope.d);
  assertEquals([r.status, (await body(r)).error], [403, 'staff_access_denied']);
  assertEquals(nope.st.uploads.length, 0);
  const out = setup({ authenticate: () => Promise.reject(new Error('x')) });
  assertEquals((await handleProof(store(), out.d)).status, 503);
});

Deno.test('read: OCR only, nothing stored, prior use and image hash returned', async () => {
  const prior = [{ booking_id: 'bbbbbbbb-1111-4111-8111-111111111111', guest_name: 'A Guest', seen_at: '2026-11-01T00:00:00Z', match: 'reference' as const }];
  const { d, st } = setup({ priorUse: (_p, _h, ref) => Promise.resolve(ref === 'REF102975' ? prior : []) });
  const r = await handleProof(req({ 'x-mode': 'read', 'content-type': 'image/jpeg' }), d);
  const j = await body(r);
  assertEquals(r.status, 200);
  assertEquals([j.outcome, j.read.amount, j.read.reference, j.note, j.prior_use.length, j.image_hash], ['read', 5400, 'REF102975', null, 1, await sha256Hex(JPEG)]);
  assert(!('sender_name' in j.read));
  assertEquals([st.uploads.length, st.proofSets.length, st.candidates, st.first], [0, 0, 0, 0]);
});

Deno.test('read: a PDF or unreadable image answers with a note code and a null read', async () => {
  const { d } = setup({ ocr: () => Promise.resolve({ read: null, note: 'PDF — not read automatically' }) });
  const pdf = new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d, 1, 2]);
  const j = await body(await handleProof(req({ 'x-mode': 'read', 'content-type': 'application/pdf', 'x-receipt-filename': 'a.pdf' }, pdf), d));
  assertEquals([j.read, j.note], [null, 'pdf']);
  assertEquals([noteCode('no vision key'), noteCode('OCR failed: x'), noteCode(null)], ['no_vision_key', 'ocr_failed', null]);
});

Deno.test('file checks: type, magic bytes, oversize, missing body, filename with a path', async () => {
  const { d, st } = setup();
  const code = async (h: Record<string, string>, b: Uint8Array | null = JPEG) => { const r = await handleProof(req({ 'x-mode': 'read', ...h }, b), d); return [r.status, (await body(r)).error]; };
  assertEquals(await code({ 'content-type': 'text/plain' }), [415, 'unsupported_file_type']);
  assertEquals(await code({ 'content-type': 'image/png' }), [400, 'file_content_mismatch']);
  assertEquals(await code({ 'content-type': 'image/jpeg', 'x-receipt-filename': '../etc/x.jpg' }), [400, 'invalid_filename']);
  assertEquals(await code({ 'content-type': 'image/jpeg' }, null), [400, 'file_required']);
  const big = new Request('http://x', { method: 'POST', headers: { authorization: 'Bearer t', 'x-mode': 'read', 'content-type': 'image/jpeg', 'content-length': String(11 * 1024 * 1024) }, body: JPEG });
  assertEquals((await handleProof(big, d)).status, 413);
  assertEquals(st.ocrCalls, 0);
});

Deno.test('parameter checks: mode, ids, upload key', async () => {
  const { d } = setup();
  const code = async (r: Request) => { const x = await handleProof(r, d); return [x.status, (await body(x)).error]; };
  assertEquals(await code(req({ 'x-mode': 'zap' })), [400, 'invalid_mode']);
  assertEquals(await code(store({ 'x-booking-id': 'nope' })), [400, 'invalid_booking_id']);
  assertEquals(await code(store({ 'x-booking-id': '' })), [400, 'invalid_booking_id']);
  assertEquals(await code(store({ 'x-upload-key': 'short' })), [400, 'invalid_upload_key']);
  assertEquals(await code(store({ 'x-upload-key': 'has/slash/0123456789' })), [400, 'invalid_upload_key']);
  assertEquals(await code(store({ 'x-payment-id': 'zzz' })), [400, 'invalid_payment_id']);
  assertEquals(await code(req({ 'x-mode': 'chat_list', 'x-psid': 'abc' })), [400, 'invalid_psid']);
});

Deno.test('rate limit: too many reads in the hour answers 429 before any OCR', async () => {
  const { d, st } = setup({ recentCalls: () => Promise.resolve(MAX_CALLS_PER_HOUR) });
  assertEquals((await handleProof(store(), d)).status, 429);
  assertEquals(st.ocrCalls, 0);
});

Deno.test('store: path is staff/<booking>/<key>.<ext>, OCR + candidate + proof set, no flag on a matching amount', async () => {
  const { d, st } = setup();
  const r = await handleProof(store(), d);
  const j = await body(r);
  assertEquals([r.status, j.outcome, j.already_processed, j.payment_id, j.flagged], [200, 'attached', false, PID, false]);
  assertEquals(st.uploads, [{ path: `staff/${BID}/${KEY}.jpg`, len: JPEG.length }]);
  assertEquals(st.proofSets, [{ pid: PID, path: `staff/${BID}/${KEY}.jpg`, hash: await sha256Hex(JPEG), cand: 'cand-1' }]);
  assertEquals([st.first, st.notes.length], [1, 0]); // payment_id absent: row 1 asked for, not invented
});

Deno.test('store: no payment row 1 means 409 no_payment and nothing is uploaded', async () => {
  const { d, st } = setup({ paymentFirst: () => Promise.resolve(null) });
  const r = await handleProof(store(), d);
  assertEquals([r.status, (await body(r)).error, st.uploads.length], [409, 'no_payment', 0]);
});

Deno.test('store: an unconfirmed, unknown or non-direct booking, a voided or foreign payment are refused before upload', async () => {
  const code = async (over: Partial<Deps>, h: Record<string, string> = {}, pay: Partial<PaymentRow> = {}) => {
    const { d, st } = setup(over, pay); const r = await handleProof(store(h), d); return [r.status, (await body(r)).error, st.uploads.length];
  };
  assertEquals(await code({ loadBooking: () => Promise.resolve({ id: BID, property_id: PROPERTY_ID, status: 'pending', source: 'direct' }) }), [409, 'booking_not_confirmed', 0]);
  assertEquals(await code({ loadBooking: () => Promise.resolve(null) }), [404, 'booking_not_found', 0]);
  assertEquals(await code({ loadBooking: () => Promise.resolve({ id: BID, property_id: PROPERTY_ID, status: 'confirmed', source: 'airbnb' }) }), [404, 'booking_not_found', 0]);
  assertEquals(await code({}, { 'x-payment-id': PID }, { voided_at: '2026-11-29T00:00:00Z' }), [409, 'payment_voided', 0]);
  assertEquals(await code({}, { 'x-payment-id': PID }, { booking_id: 'cccccccc-1111-4111-8111-111111111111' }), [404, 'payment_not_found', 0]);
  assertEquals(await code({}, { 'x-payment-id': 'dddddddd-1111-4111-8111-111111111111' }), [404, 'payment_not_found', 0]);
  const other = setup({ authenticate: () => Promise.resolve({ ok: true, can: (p) => Promise.resolve(p === PROPERTY_ID) }), loadBooking: () => Promise.resolve({ id: BID, property_id: 'eeeeeeee-1111-4111-8111-111111111111', status: 'confirmed', source: 'direct' }) });
  assertEquals((await handleProof(store(), other.d)).status, 403);
});

Deno.test('store: a payment that already has a different proof is refused and nothing is uploaded; the same file is idempotent', async () => {
  const hash = await sha256Hex(JPEG);
  const a = setup({}, { proof_path: `staff/${BID}/other0123456789abcd.jpg`, content_hash: 'f'.repeat(64) });
  const r = await handleProof(store(), a.d);
  assertEquals([r.status, (await body(r)).error, a.st.uploads.length], [409, 'proof_exists', 0]);
  const b = setup({ proofSet: () => Promise.resolve({ ok: true, outcome: 'attached', already_processed: true }) }, { proof_path: `staff/${BID}/${KEY}.jpg`, content_hash: hash });
  const j = await body(await handleProof(store(), b.d));
  assertEquals([j.ok, j.already_processed, b.st.uploads.length, b.st.ocrCalls, j.flagged], [true, true, 0, 1, false]);
});

Deno.test('store: a retry with the same key finds its own object; a different image under the same key is refused', async () => {
  const same = setup();
  same.stored.set(`staff/${BID}/${KEY}.jpg`, JPEG);
  const ok = await handleProof(store(), same.d);
  assertEquals([ok.status, same.st.uploads.length, same.st.proofSets.length, same.st.removed.length], [200, 0, 1, 0]);
  const clash = setup();
  clash.stored.set(`staff/${BID}/${KEY}.jpg`, new Uint8Array([0xff, 0xd8, 0xff, 9, 9]));
  const r = await handleProof(store(), clash.d);
  assertEquals([r.status, (await body(r)).error, clash.st.proofSets.length], [409, 'key_reused', 0]);
});

Deno.test('store: a refused proof set removes the object this call uploaded; an ambiguous failure keeps it', async () => {
  const refused = setup({ proofSet: () => Promise.resolve({ ok: false, outcome: 'proof_exists' }) });
  const r = await handleProof(store(), refused.d);
  assertEquals([r.status, (await body(r)).error, refused.st.removed], [409, 'proof_exists', [`staff/${BID}/${KEY}.jpg`]]);
  const bad = setup({ proofSet: () => Promise.resolve({ ok: false, outcome: 'invalid_input', field: 'path' }) });
  const r2 = await handleProof(store(), bad.d);
  assertEquals([r2.status, (await body(r2)).field], [400, 'path']);
  const amb = setup({ proofSet: () => Promise.resolve(null) });
  const r3 = await handleProof(store(), amb.d);
  assertEquals([r3.status, amb.st.removed.length, amb.stored.size], [502, 0, 1]);
  const up = setup({ upload: () => Promise.resolve('error') });
  assertEquals((await handleProof(store(), up.d)).status, 502);
});

Deno.test('store: OCR or candidate failure never blocks attaching the proof', async () => {
  const { d, st } = setup({ ocr: () => Promise.resolve({ read: null, note: 'OCR failed: x' }), candidate: () => Promise.reject(new Error('rpc')) });
  const j = await body(await handleProof(store(), d));
  assertEquals([j.ok, j.read, j.note, st.proofSets[0].cand], [true, null, 'ocr_failed', null]);
  assertEquals(st.notes.length, 0);
});

Deno.test('store: a read that differs from the payment by more than 1 peso, or a reused image, sends one Finance note', async () => {
  const diff = setup({ ocr: () => Promise.resolve({ read: { ...READ, amount: 5398.5 }, note: null }) });
  assertEquals((await body(await handleProof(store(), diff.d))).flagged, true);
  assertEquals(diff.st.notes, [{ bookingId: BID, key: KEY, kind: 'stay', paid: 5400, readAmount: 5398.5, priorCount: 0 }]);
  const within = setup({ ocr: () => Promise.resolve({ read: { ...READ, amount: 5400.8 }, note: null }) });
  assertEquals((await body(await handleProof(store(), within.d))).flagged, false);
  const reused = setup({ priorUse: () => Promise.resolve([{ booking_id: 'b2', guest_name: 'X', seen_at: 't', match: 'image' }]) });
  const j = await body(await handleProof(store(), reused.d));
  assertEquals([j.flagged, j.prior_use.length, reused.st.notes[0].priorCount], [true, 1, 1]);
  const down = setup({ notifyFinance: () => Promise.reject(new Error('tg')), ocr: () => Promise.resolve({ read: { ...READ, amount: 1 }, note: null }) });
  assertEquals((await handleProof(store(), down.d)).status, 200); // Finance outage never costs the attach
});

Deno.test('chat modes: list needs a thread; a picked image is read from Meta by id, never by a client URL', async () => {
  const { d, st } = setup();
  const list = await body(await handleProof(req({ 'x-mode': 'chat_list', 'x-booking-id': BID }, null), d));
  assertEquals([list.ok, list.images], [true, [{ id: 'm_1.0', at: '2026-11-29T01:00:00+0000' }]]);
  assert(!JSON.stringify(list).includes('http'));
  const THUMB = 'data:image/jpeg;base64,AQID';
  const many = setup({ chatImages: () => Promise.resolve({ ok: true, images: Array.from({ length: 20 }, (_, i) => ({ id: `m_${i}.0`, at: 't', thumb: i === 1 ? 'https://scontent.fbcdn.net/x.jpg' : i === 2 ? `data:image/jpeg;base64,${'A'.repeat(90_000)}` : THUMB })) }) });
  const ml = await body(await handleProof(req({ 'x-mode': 'chat_list', 'x-booking-id': BID }, null), many.d));
  assertEquals([ml.images.length, ml.images[0].thumb, 'thumb' in ml.images[1], 'thumb' in ml.images[2]], [12, THUMB, false, false]); // 12 max; a URL or an oversize thumb is dropped
  assert(!JSON.stringify(ml).includes('http'));
  assert(many.st.logs.every((l) => !l.includes('base64')));
  const noThread = setup({ psidOf: () => Promise.resolve(null) });
  assertEquals((await handleProof(req({ 'x-mode': 'chat_list', 'x-booking-id': BID }, null), noThread.d)).status, 404);
  const strange = setup();
  assertEquals((await handleProof(req({ 'x-mode': 'chat_list', 'x-psid': '99999999' }, null), strange.d)).status, 404); // psid without a thread
  const rd = await body(await handleProof(req({ 'x-mode': 'read', 'x-psid': '5551234567', 'x-chat-image-id': 'm_1.0' }, null), d));
  assertEquals([rd.outcome, rd.read.amount], ['read', 5400]);
  const gone = await handleProof(req({ 'x-mode': 'read', 'x-psid': '5551234567', 'x-chat-image-id': 'm_9.0' }, null), d);
  assertEquals([gone.status, (await body(gone)).error], [404, 'chat_image_unavailable']);
  const st2 = await body(await handleProof(store({ 'x-chat-image-id': 'm_1.0', 'content-type': 'application/octet-stream' }), d));
  assertEquals([st2.ok, st.uploads[0].path], [true, `staff/${BID}/${KEY}.jpg`]);
  assertEquals((await handleProof(req({ 'x-mode': 'read', 'x-chat-image-id': 'http://evil/x' }, null), d)).status, 400);
});

Deno.test('view: a signed link only for a payment with a proof, only for manage_booking on its property', async () => {
  const withProof = setup({}, { proof_path: `staff/${BID}/${KEY}.jpg` });
  const j = await body(await handleProof(req({ 'x-mode': 'view', 'x-payment-id': PID }, null), withProof.d));
  assertEquals([j.ok, j.url, j.expires_in], [true, 'https://signed.example/x', 3600]);
  const none = setup();
  assertEquals((await handleProof(req({ 'x-mode': 'view', 'x-payment-id': PID }, null), none.d)).status, 404);
  assertEquals((await handleProof(req({ 'x-mode': 'view' }, null), none.d)).status, 400);
});

Deno.test('logs hold ids, sizes and codes only: no name, OCR text, reference, psid or path', async () => {
  const { d, st } = setup({ priorUse: () => Promise.resolve([{ booking_id: 'b2', guest_name: 'Zed Guestname', seen_at: 't', match: 'image' }]) });
  await handleProof(store(), d);
  await handleProof(req({ 'x-mode': 'chat_list', 'x-booking-id': BID }, null), d);
  await handleProof(req({ 'x-mode': 'read', 'x-psid': '5551234567', 'x-chat-image-id': 'm_1.0' }, null), d);
  const all = st.logs.join('\n');
  for (const s of ['Secret Payer', 'REF102975', 'Zed', 'GCash', '5551234567', 'staff/', 'm_1', 'proof.jpg']) assert(!all.includes(s), `log leaked ${s}`);
  assert(st.logs.length >= 3);
});

Deno.test('store retry after a lost answer: OCR and Finance line still run, once per upload key', async () => {
  const path = `staff/${BID}/${KEY}.jpg`;
  const hash = await sha256Hex(JPEG);
  const mk = () => setup({ ocr: () => Promise.resolve({ read: { ...READ, amount: 1 }, note: null }) }, { proof_path: path, content_hash: hash });
  const a = mk();
  const j = await body(await handleProof(store(), a.d));
  assertEquals([j.ok, j.flagged, a.st.notes.length, a.st.uploads.length], [true, true, 1, 0]);
  const again = await body(await handleProof(store(), a.d)); // a second retry: the claim is held, nothing is sent again
  assertEquals([again.flagged, a.st.notes.length], [true, 1]);
  const lost = mk();
  lost.d.notifyFinance = () => Promise.reject(new Error('tg'));
  await handleProof(store(), lost.d);
  assertEquals(lost.st.claims.size, 0); // a failed send gives the claim back, so the next retry can send
});

Deno.test('claimFinance storage error is not "held": the Finance line is still sent and logged as a code (R-2)', async () => {
  const hash = await sha256Hex(JPEG);
  const mk = (claim: 'error' | 'held') => setup({ ocr: () => Promise.resolve({ read: { ...READ, amount: 1 }, note: null }), claimFinance: () => Promise.resolve(claim) }, { proof_path: `staff/${BID}/${KEY}.jpg`, content_hash: hash });
  const e = mk('error');
  const j = await body(await handleProof(store(), e.d));
  assertEquals([j.ok, j.flagged, e.st.notes.length], [true, true, 1]);
  assert(e.st.logs.some((l) => l.includes('"finance":"error"')));
  const h = mk('held');
  await handleProof(store(), h.d);
  assertEquals(h.st.notes.length, 0);
  assert(h.st.logs.some((l) => l.includes('"finance":"held"')));
});

Deno.test('chat picks use the booking own thread: x-psid that differs is 409 psid_mismatch', async () => {
  const { d, st } = setup();
  const mis = await handleProof(store({ 'x-chat-image-id': 'm_1.0', 'x-psid': '9999999999' }), d);
  assertEquals([mis.status, (await body(mis)).error, st.uploads.length], [409, 'psid_mismatch', 0]);
  const same = await body(await handleProof(store({ 'x-chat-image-id': 'm_1.0', 'x-psid': '5551234567' }), d));
  assertEquals(same.ok, true);
  const rd2 = await handleProof(req({ 'x-mode': 'read', 'x-booking-id': BID, 'x-psid': '9999999999', 'x-chat-image-id': 'm_1.0' }, null), d);
  assertEquals([rd2.status, (await body(rd2)).error], [409, 'psid_mismatch']);
});

Deno.test('content-type parameters are stripped; ids are lower-cased', async () => {
  const { d, st } = setup();
  const r = await body(await handleProof(store({ 'content-type': 'image/jpeg; charset=binary', 'x-booking-id': BID.toUpperCase(), 'x-payment-id': PID.toUpperCase() }), d));
  assertEquals([r.ok, r.booking_id, r.payment_id, st.uploads[0].path], [true, BID, PID, `staff/${BID}/${KEY}.jpg`]);
});

// ---- read_pay_request (Mark as Paid reads a staff pay request screenshot) -----------------------------------------------------------------------------
const payRead = (h: Record<string, string> = {}, b: Uint8Array | null = JPEG) => req({ 'x-mode': 'read_pay_request', 'x-pay-request-id': PRQ, 'content-type': 'image/jpeg', ...h }, b);
const noStore = (st: St) => assertEquals([st.uploads.length, st.proofSets.length, st.candidates, st.first, st.notes.length, st.claims.size], [0, 0, 0, 0, 0, 0]);

Deno.test('read_pay_request: approve_payment (not manage_booking) reads the screenshot, the spec fields only, nothing stored', async () => {
  const actions: string[] = [];
  const { d, st } = setup({ authenticate: () => Promise.resolve({ ok: true, can: (_p, a) => { actions.push(a ?? 'manage_booking'); return Promise.resolve(a === 'approve_payment'); } }) });
  const r = await handleProof(payRead(), d);
  const j = await body(r);
  assertEquals(r.status, 200);
  assertEquals(j, { ok: true, outcome: 'read', read: { amount: 5400, reference: 'REF102975', date: '2026-11-28', channel: 'gcash' }, note: null, prior_use: [], prior_checked: true });
  assert(actions.length > 0 && actions.every((a) => a === 'approve_payment'));
  assertEquals(st.ocrCalls, 1);
  noStore(st);
  assertEquals(JSON.parse(st.logs[0]), { event: 'staff_payment_proof', mode: 'read_pay_request', outcome: 'read', bytes: JPEG.byteLength, ext: 'jpg', read: true, prior: 0 });
  assert(!st.logs.join().includes('REF102975') && !st.logs.join().includes(PRQ));
  // a requested (not yet paying) request reads too; an unreadable picture is read:null with a note
  const req2 = setup({ payRequest: () => Promise.resolve({ id: PRQ, ref: 'AAAAAAAA', property_id: PROPERTY_ID, status: 'requested' }), ocr: () => Promise.resolve({ read: null, note: 'OCR failed: x' }) });
  const j2 = await body(await handleProof(payRead(), req2.d));
  assertEquals([j2.ok, j2.read, j2.note], [true, null, 'ocr_failed']);
});

Deno.test('read_pay_request: error codes of the spec table', async () => {
  const code = async (r: Request, d: Deps) => { const x = await handleProof(r, d); return [x.status, (await body(x)).error]; };
  const { d, st } = setup();
  assertEquals(await code(new Request('http://x', { method: 'POST', headers: { 'x-mode': 'read_pay_request' } }), d), [401, 'authentication_required']);
  const bad = setup({ authenticate: () => Promise.resolve({ ok: false, status: 401, error: 'invalid_or_expired_session' }) });
  assertEquals(await code(payRead(), bad.d), [401, 'invalid_or_expired_session']);
  const cleaner = setup({ authenticate: () => Promise.resolve({ ok: true, can: (_p, a) => Promise.resolve(a !== 'approve_payment') }) }); // manage_booking alone is not enough
  assertEquals(await code(payRead(), cleaner.d), [403, 'staff_access_denied']);
  assertEquals(await code(payRead({ 'x-pay-request-id': '' }), d), [400, 'invalid_pay_request_id']);
  assertEquals(await code(payRead({ 'x-pay-request-id': 'not-a-uuid' }), d), [400, 'invalid_pay_request_id']);
  assertEquals(await code(payRead({ 'x-pay-request-id': 'bbbbbbbb-1111-4111-8111-111111111111' }), d), [404, 'pay_request_not_found']);
  const foreign = setup({ payRequest: () => Promise.resolve({ id: PRQ, ref: 'AAAAAAAA', property_id: '33333333-3333-4333-8333-333333333333', status: 'paying' }) });
  assertEquals(await code(payRead(), foreign.d), [404, 'pay_request_not_found']);
  const down = setup({ payRequest: () => Promise.reject(new Error('db')) });
  assertEquals(await code(payRead(), down.d), [404, 'pay_request_not_found']);
  for (const status of ['paid', 'cancelled']) {
    const closed = setup({ payRequest: () => Promise.resolve({ id: PRQ, ref: 'AAAAAAAA', property_id: PROPERTY_ID, status }) });
    assertEquals(await code(payRead(), closed.d), [409, 'pay_request_closed']);
  }
  assertEquals(await code(payRead({}, null), d), [400, 'file_required']);
  assertEquals(await code(payRead({ 'content-type': 'text/plain' }), d), [415, 'unsupported_file_type']);
  const pdf = new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d, 1, 2]);
  assertEquals(await code(payRead({ 'content-type': 'application/pdf', 'x-receipt-filename': 'a.pdf' }, pdf), d), [415, 'unsupported_file_type']);
  assertEquals(await code(payRead({ 'content-type': 'image/png' }), d), [400, 'file_content_mismatch']);
  const big = new Request('http://x', { method: 'POST', headers: { authorization: 'Bearer t', 'x-mode': 'read_pay_request', 'x-pay-request-id': PRQ, 'content-type': 'image/jpeg', 'content-length': String(11 * 1024 * 1024) }, body: JPEG });
  assertEquals(await code(big, d), [413, 'file_too_large']);
  assertEquals(st.ocrCalls + cleaner.st.ocrCalls + foreign.st.ocrCalls, 0);
  noStore(st);
});

Deno.test('read_pay_request: counts in the same hourly read limit, before any OCR', async () => {
  const { d, st } = setup({ recentCalls: () => Promise.resolve(MAX_CALLS_PER_HOUR) });
  const r = await handleProof(payRead(), d);
  assertEquals([r.status, (await body(r)).error], [429, 'too_many_reads']);
  assertEquals(st.ocrCalls, 0);
  const out = setup({ recentCalls: () => Promise.reject(new Error('x')) }); // an unknown count is treated as over the limit, like mode read
  assertEquals((await handleProof(payRead(), out.d)).status, 429);
});

Deno.test('read_pay_request: prior use from guest receipts and staff pay proofs; the same request is never reported', async () => {
  const calls: unknown[][] = [];
  const hash = await sha256Hex(JPEG);
  const { d, st } = setup({
    priorUse: (p, h, ref, ex) => { calls.push(['guest', p, h, ref, ex]); return Promise.resolve([{ booking_id: 'bbbbbbbb-1111-4111-8111-111111111111', guest_name: 'A Guest', seen_at: '2026-11-01T00:00:00Z', match: 'reference' as const }]); },
    payPriorUse: (h, ref, ex) => {
      calls.push(['staff', h, ref, ex]);
      return Promise.resolve([
        { pay_request_id: 'cccccccc-1111-4111-8111-111111111111', ref: 'CCCCCCCC', seen_at: '2026-10-01T00:00:00Z', match: 'image' as const },
        { pay_request_id: PRQ, ref: 'AAAAAAAA', seen_at: '2026-12-01T00:00:00Z', match: 'reference' as const }, // this request itself: skipped
      ]);
    },
  });
  const j = await body(await handleProof(payRead({ 'x-booking-id': BID }), d));
  assertEquals(calls, [['guest', PROPERTY_ID, hash, 'REF102975', null], ['staff', hash, 'REF102975', PRQ]]); // a booking id header is ignored
  assertEquals(j.prior_use, [
    { pay_request_id: 'cccccccc-1111-4111-8111-111111111111', ref: 'CCCCCCCC', match: 'image', seen_at: '2026-10-01T00:00:00Z' },
    { booking_id: 'bbbbbbbb-1111-4111-8111-111111111111', match: 'reference', seen_at: '2026-11-01T00:00:00Z' },
  ]);
  assert(!JSON.stringify(j).includes('A Guest'));
  assertEquals(JSON.parse(st.logs[0]).prior, 2);
  noStore(st);
  // a failing prior-use lookup never fails the read
  const down = setup({ priorUse: () => Promise.reject(new Error('x')), payPriorUse: () => Promise.reject(new Error('x')) });
  const j2 = await body(await handleProof(payRead(), down.d));
  assertEquals([j2.ok, j2.prior_use, j2.prior_checked], [true, [], false]);
  const half = setup({ payPriorUse: () => Promise.reject(new Error('x')) }); // one failed lookup is enough
  assertEquals((await body(await handleProof(payRead(), half.d))).prior_checked, false);
});

Deno.test('read_pay_request: the reference is matched in settle\'s normalised form; chat images are not taken', async () => {
  assertEquals([payRef('1234 5678-9012'), payRef('ab12'), payRef('a-1'), payRef(null), payRef('x'.repeat(65))], ['123456789012', 'AB12', null, null, null]);
  const refs: Array<string | null> = [];
  const { d, st } = setup({ ocr: () => Promise.resolve({ read: { ...READ, reference: 'ref 1029-75' }, note: null }), payPriorUse: (_h, ref) => { refs.push(ref); return Promise.resolve([]); } });
  await handleProof(payRead(), d);
  assertEquals(refs, ['REF102975']);
  const chat = await handleProof(payRead({ 'x-chat-image-id': 'm_1.0', 'x-psid': '5551234567' }, null), d); // body only: a chat pick is never followed here
  assertEquals([chat.status, (await body(chat)).error], [400, 'file_required']);
  assertEquals(refs.length, 1);
  noStore(st);
});

Deno.test('read_pay_request: channel is kept only from a short allowlist', () => {
  assertEquals(['GCash', ' G-Cash ', 'PayMaya', 'Maya', 'BPI', 'Metrobank', 'Cash', 'Western Union', null, ''].map(channelOf), ['gcash', 'gcash', 'maya', 'maya', 'bank', 'bank', 'cash', 'other', null, null]);
});

Deno.test('read_pay_request: CORS allows the x-pay-request-id header', async () => {
  const { d } = setup();
  const r = await handleProof(new Request('http://x', { method: 'OPTIONS' }), d);
  assert((r.headers.get('access-control-allow-headers') ?? '').split(/,\s*/).includes('x-pay-request-id'));
});
