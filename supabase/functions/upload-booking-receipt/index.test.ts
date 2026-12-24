import {
  buildReceiptObjectPath,
  issueReceiptUploadToken,
  validateReceiptUpload,
  verifyReceiptUploadToken,
} from '../_shared/receipt-security.ts';

const SECRET = 'test-receipt-secret';
const BOOKING_ID = '11111111-1111-4111-8111-111111111111';
const NOW = Date.UTC(2026, 7, 24, 0, 0, 0);

function expect(value: unknown, message: string): void {
  if (!value) throw new Error(message);
}

function equal(actual: unknown, expected: unknown, message: string): void {
  if (actual !== expected) throw new Error(`${message}: expected ${String(expected)}, got ${String(actual)}`);
}

function failure(result: ReturnType<typeof validateReceiptUpload>): string {
  if (result.ok) throw new Error('expected validation failure');
  return result.error;
}

function success(result: ReturnType<typeof validateReceiptUpload>): string {
  if (!result.ok) throw new Error(`expected validation success, got ${result.error}`);
  return result.extension;
}

function jpegBytes(): Uint8Array {
  return new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]);
}

function token(expiresAt = NOW + 15 * 60 * 1000): Promise<string> {
  return issueReceiptUploadToken({ bookingId: BOOKING_ID, nonce: 'nonce-123', expiresAt }, SECRET);
}

Deno.test('rejects a missing receipt upload token', async () => {
  equal(await verifyReceiptUploadToken('', SECRET, NOW), null, 'missing token must be rejected');
});

Deno.test('rejects an expired receipt upload token', async () => {
  equal(await verifyReceiptUploadToken(await token(NOW - 1), SECRET, NOW), null, 'expired token must be rejected');
});

Deno.test('rejects a MIME type outside the receipt allowlist', async () => {
  const result = validateReceiptUpload({ filename: 'receipt.exe', mimeType: 'application/octet-stream', bytes: jpegBytes(), contentLength: 6, existingReceiptPath: null });
  equal(result.ok, false, 'unexpected MIME type must fail');
  equal(failure(result), 'unsupported_file_type', 'unexpected MIME error code');
});

Deno.test('rejects a receipt larger than ten megabytes before storage', () => {
  const result = validateReceiptUpload({ filename: 'receipt.jpg', mimeType: 'image/jpeg', bytes: jpegBytes(), contentLength: 10 * 1024 * 1024 + 1, existingReceiptPath: null });
  equal(result.ok, false, 'oversized receipt must fail');
  equal(failure(result), 'file_too_large', 'oversized error code');
});

Deno.test('rejects filename traversal', () => {
  const result = validateReceiptUpload({ filename: '../../receipt.jpg', mimeType: 'image/jpeg', bytes: jpegBytes(), contentLength: 6, existingReceiptPath: null });
  equal(result.ok, false, 'traversal filename must fail');
  equal(failure(result), 'invalid_filename', 'traversal error code');
});

Deno.test('rejects a second receipt for the same booking', () => {
  const result = validateReceiptUpload({ filename: 'receipt.jpg', mimeType: 'image/jpeg', bytes: jpegBytes(), contentLength: 6, existingReceiptPath: 'booking/old.jpg' });
  equal(result.ok, false, 'duplicate receipt must fail');
  equal(failure(result), 'receipt_already_uploaded', 'duplicate error code');
});

Deno.test('rejects a MIME type whose magic bytes do not match', () => {
  const result = validateReceiptUpload({ filename: 'receipt.png', mimeType: 'image/png', bytes: jpegBytes(), contentLength: 6, existingReceiptPath: null });
  equal(result.ok, false, 'mismatched magic bytes must fail');
  equal(failure(result), 'file_content_mismatch', 'magic-byte error code');
});

Deno.test('accepts a valid image receipt and uses a private object path', () => {
  const result = validateReceiptUpload({ filename: 'receipt.jpg', mimeType: 'image/jpeg', bytes: jpegBytes(), contentLength: 6, existingReceiptPath: null });
  expect(result.ok, 'valid receipt must pass');
  const extension = success(result);
  equal(extension, 'jpg', 'JPEG extension');
  const path = buildReceiptObjectPath(BOOKING_ID, 'nonce-123', extension);
  equal(path, `${BOOKING_ID}/nonce-123.jpg`, 'private object path');
  expect(!path.includes('receipt.jpg'), 'object path must not retain user filename');
});

Deno.test('verifies an unexpired signed upload token for the original booking only', async () => {
  const claim = await verifyReceiptUploadToken(await token(), SECRET, NOW);
  if (!claim) throw new Error('valid token must verify');
  equal(claim.bookingId, BOOKING_ID, 'token booking ID');
  equal(claim.nonce, 'nonce-123', 'token nonce');
});

// ---- M4 (BW1): receipt_prior_use_v1 lookup ----------------------------------------------------------------
// index.ts calls Deno.serve at import, so the tests stub it before a dynamic import.
// deno-lint-ignore no-explicit-any
async function loadIndex(): Promise<any> {
  const realServe = Deno.serve;
  // deno-lint-ignore no-explicit-any
  (Deno as any).serve = () => ({});
  // deno-lint-ignore no-explicit-any
  try { return await import('./index.ts'); } finally { (Deno as any).serve = realServe; }
}

const PROP = '22222222-2222-4222-8222-222222222222';
const PRIOR = [{ booking_id: '33333333-3333-4333-8333-333333333333', guest_name: 'Prior Guest', seen_at: '2026-11-01T00:00:00Z', match: 'image' }];
const read = { amount: 1000, reference: 'REF12345', date: null, sender_name: null, channel: 'GCash', confidence: 0.9 };
const ev = (over: Record<string, unknown> = {}) => ({ read, candidateId: 'c1', comparisonId: 'm1', note: null, hash: 'abc123', ...over });

// deno-lint-ignore no-explicit-any
function fakeDb(rpcResult: any, calls: any[]): any {
  const row = { property_id: PROP, guest_name: 'New Guest', checkin_date: '2026-12-01', checkout_date: '2026-12-03', deposit_amount: 1000, total_amount: 3000, status: 'pending' };
  const q = { eq: () => q, maybeSingle: () => Promise.resolve({ data: row }) };
  return {
    rpc: (name: string, args: unknown) => { calls.push({ name, args }); return Promise.resolve(rpcResult); },
    from: () => ({ select: () => q }),
    storage: { from: () => ({ createSignedUrl: () => Promise.resolve({ data: { signedUrl: 'https://x/y.jpg' } }) }) },
  };
}

Deno.test('prior-use check sends hash, reference, property and booking ids to receipt_prior_use_v1', async () => {
  const { lookupPriorUse } = await loadIndex();
  const calls: unknown[] = [];
  const out = await lookupPriorUse(fakeDb({ data: PRIOR, error: null }, calls), PROP, BOOKING_ID, ev());
  equal(calls.length, 1, 'one rpc call');
  equal(JSON.stringify(calls[0]), JSON.stringify({ name: 'receipt_prior_use_v1', args: { p_property_id: PROP, p_content_hash: 'abc123', p_reference: 'REF12345', p_exclude_booking_id: BOOKING_ID } }), 'rpc name and args');
  equal(out.length, 1, 'rows returned');
});

Deno.test('prior-use check still runs by hash when no evidence candidate was recorded, reference null when unread', async () => {
  const { lookupPriorUse } = await loadIndex();
  const calls: { args: Record<string, unknown> }[] = [];
  await lookupPriorUse(fakeDb({ data: [], error: null }, calls), PROP, BOOKING_ID, ev({ candidateId: null, comparisonId: null, read: null }));
  equal(calls.length, 1, 'checked without a candidate');
  equal(calls[0].args.p_content_hash, 'abc123', 'hash sent');
  equal(calls[0].args.p_reference, null, 'reference null');
});

Deno.test('prior-use check makes no call when the hash is null', async () => {
  const { lookupPriorUse } = await loadIndex();
  const calls: unknown[] = [];
  const out = await lookupPriorUse(fakeDb({ data: PRIOR, error: null }, calls), PROP, BOOKING_ID, ev({ hash: null }));
  equal(calls.length, 0, 'no rpc');
  equal(out.length, 0, 'empty');
});

Deno.test('an rpc error yields no prior use and does not throw', async () => {
  const { lookupPriorUse } = await loadIndex();
  const realErr = console.error; console.error = () => {};
  try {
    const out = await lookupPriorUse(fakeDb({ data: null, error: { message: 'boom' } }, []), PROP, BOOKING_ID, ev());
    equal(out.length, 0, 'empty on error');
  } finally { console.error = realErr; }
});

Deno.test('notifyFinance still sends the Finance card when the rpc errors, and carries the warning when it hits', async () => {
  const { notifyFinance } = await loadIndex();
  const realFetch = globalThis.fetch, realErr = console.error;
  const sent: string[] = [];
  Deno.env.set('TELEGRAM_BOT_TOKEN', 't'); Deno.env.set('TELEGRAM_FINANCE_CHAT_ID', '1');
  globalThis.fetch = ((_u: string, init: RequestInit) => { sent.push(String(init.body)); return Promise.resolve(new Response('{}')); }) as typeof fetch;
  console.error = () => {};
  try {
    const calls: { name: string; args: Record<string, unknown> }[] = [];
    await notifyFinance(fakeDb({ data: null, error: { message: 'boom' } }, calls), BOOKING_ID, 'a/b.jpg', ev());
    equal(calls.length, 1, 'rpc attempted');
    equal(calls[0].args.p_property_id, PROP, 'booking property passed');
    equal(calls[0].args.p_exclude_booking_id, BOOKING_ID, 'own booking excluded');
    equal(sent.length, 1, 'card sent despite rpc error');
    expect(sent[0].includes('Receipt uploaded'), 'card text present');
    await notifyFinance(fakeDb({ data: PRIOR, error: null }, []), BOOKING_ID, 'a/b.jpg', ev({ candidateId: null, comparisonId: null }));
    equal(sent.length, 2, 'second card sent');
    expect(sent[1].includes('was already used for DIR-33333333 (Prior,'), 'prior-use warning on the card');
  } finally { globalThis.fetch = realFetch; console.error = realErr; Deno.env.delete('TELEGRAM_BOT_TOKEN'); Deno.env.delete('TELEGRAM_FINANCE_CHAT_ID'); }
});

Deno.test('prior-use check is skipped (no rpc) when the booking has no property_id', async () => {
  const { lookupPriorUse } = await loadIndex();
  const realWarn = console.warn; console.warn = () => {};
  try {
    const calls: unknown[] = [];
    const out = await lookupPriorUse(fakeDb({ data: PRIOR, error: null }, calls), null, BOOKING_ID, ev());
    equal(calls.length, 0, 'no rpc without property');
    equal(out.length, 0, 'empty');
  } finally { console.warn = realWarn; }
});

Deno.test('emailHost sends the receipt facts to the host and never throws', async () => {
  const { emailHost } = await loadIndex();
  const realFetch = globalThis.fetch, sent: string[] = [];
  Deno.env.set('EMAIL_RELAY_URL', 'https://relay.test'); Deno.env.set('EMAIL_RELAY_TOKEN', 't');
  globalThis.fetch = ((_u: string, init: RequestInit) => { sent.push(String(init.body)); return Promise.resolve(new Response('{"result":"success"}')); }) as typeof fetch;
  try {
    equal(await emailHost(fakeDb({ data: PRIOR, error: null }, []), BOOKING_ID, ev()), true, 'sent');
    equal(sent.length, 1, 'one mail');
    expect(sent[0].includes('sent a payment receipt') && sent[0].includes('already used on another booking'), 'facts and warning');
    expect(!/storage|signedUrl/.test(sent[0]), 'no image link');
    equal(await emailHost({ from() { throw new Error('db down'); } }, BOOKING_ID, ev()), false, 'a database error is swallowed');
  } finally { globalThis.fetch = realFetch; Deno.env.delete('EMAIL_RELAY_URL'); Deno.env.delete('EMAIL_RELAY_TOKEN'); }
});

const handler = await Deno.readTextFile(new URL('./index.ts', import.meta.url));

Deno.test('a declined or released request refuses the receipt before anything is stored', () => {
  const closed = handler.indexOf("booking.status === 'cancelled' || booking.status === 'expired') return response({ error: 'booking_closed' }, 410)");
  expect(closed > 0 && closed < handler.indexOf('.upload(objectPath'), 'closed is checked before the upload');
});

Deno.test('a receipt that is already in answers 409 both times, which the pages read as received', () => {
  expect(handler.includes("validation.error === 'receipt_already_uploaded' ? 409 : 400"), 'the second try is a 409');
  expect(handler.includes("return response({ error: 'receipt_already_uploaded' }, 409)"), 'the race is a 409');
});
