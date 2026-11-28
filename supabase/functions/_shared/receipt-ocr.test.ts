// deno test --no-check --no-lock -A supabase/functions/_shared/receipt-ocr.test.ts
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { normalizeRead, readReceipt, recordReceiptCandidate, sha256Hex, type Vision } from './receipt-ocr.ts';

const vision = (reply: string | Error, has = true): Vision => ({ has: () => has, extract: () => reply instanceof Error ? Promise.reject(reply) : Promise.resolve(reply) });
const BYTES = new Uint8Array([1, 2, 3]);

Deno.test('sha256Hex of abc bytes', async () => {
  assertEquals(await sha256Hex(new TextEncoder().encode('abc')), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
});

Deno.test('normalizeRead cleans the model JSON', () => {
  assertEquals(normalizeRead({ amount: 5400, reference: ' 1029 756 ab ', date: '2026-11-28', channel: 'GCash', confidence: 1.7 }),
    { amount: 5400, reference: '1029756AB', date: '2026-11-28', sender_name: null, channel: 'GCash', confidence: 1 });
  const bad = normalizeRead({ amount: -3, reference: 'ab', date: 'yesterday', confidence: 'x' as unknown as number });
  assertEquals([bad.amount, bad.reference, bad.date, bad.confidence], [null, null, null, 0]);
});

Deno.test('readReceipt: image read, PDF note, no key note, failure note', async () => {
  const ok = await readReceipt(BYTES, 'image/png', 't', 'x', vision('{"amount": 1780, "reference": "REF12345", "confidence": 0.9}'));
  assertEquals([ok.note, ok.read?.amount, ok.read?.reference], [null, 1780, 'REF12345']);
  assertEquals(await readReceipt(BYTES, 'application/pdf', 't', 'x', vision('{}')), { read: null, note: 'PDF — not read automatically' });
  assertEquals(await readReceipt(BYTES, 'image/jpeg', 't', 'x', vision('{}', false)), { read: null, note: 'no vision key' });
  const f = await readReceipt(BYTES, 'image/webp', 't', 'x', vision(new Error('boom')));
  assertEquals([f.read, f.note], [null, 'OCR failed: Error: boom']);
});

Deno.test('recordReceiptCandidate sends the unchanged RPC arguments and reports failures as a code', async () => {
  let sent: Record<string, unknown> = {};
  const db = (res: { data: unknown; error: unknown }) => ({ rpc: (_n: string, a: Record<string, unknown>) => { sent = a; return Promise.resolve(res); } });
  const a = { bookingId: 'b', artifactId: 'receipt:abcdefgh', idempotencyKey: 'k'.repeat(20), parserVersion: 'staff-receipt-v1', hash: 'h', tag: 'x',
    read: { amount: 100, reference: 'REF0001', date: null, sender_name: null, channel: 'G Cash!', confidence: 0.8 } };
  assertEquals(await recordReceiptCandidate(db({ data: 'cand-1', error: null }), a), { candidateId: 'cand-1', error: null });
  assertEquals([sent.p_advisory_labels, sent.p_currency, sent.p_failure_code, sent.p_source_type], [['g_cash_'], 'PHP', null, 'receipt_ocr']);
  assertEquals(await recordReceiptCandidate(db({ data: null, error: { message: 'x' } }), { ...a, read: null }), { candidateId: null, error: 'candidate_not_recorded' });
  assertEquals([sent.p_failure_code, sent.p_currency], ['unreadable', null]);
});
