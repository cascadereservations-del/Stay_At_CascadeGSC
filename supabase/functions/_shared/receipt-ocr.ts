// Receipt OCR + evidence candidate, moved out of upload-booking-receipt/index.ts (record booking phase 2) so that function and
// staff-payment-proof call ONE copy. Behaviour of the guest upload is unchanged (same prompt, same notes, same RPC arguments).
// Logs: outcome and error text only, never what the image said.
import { hasVisionKey, parseModelJson, visionExtractText } from './cascade-core/vision.ts';

export const PAYMENT_PROMPT = `You are reading a Philippine payment proof (GCash, Maya, bank transfer, InstaPay/PESONet screenshot or a deposit slip) that a guest sent to pay for a stay. Return ONLY a JSON object with exactly these keys:
{"amount": number|null, "currency": "PHP", "reference": string|null, "date": "YYYY-MM-DD"|null, "sender_name": string|null, "channel": string|null, "confidence": number}
Rules: amount = the amount sent, as a plain number without symbols. reference = the transaction or reference number exactly as printed, else null. channel e.g. "GCash", "Maya", "BPI", "BDO". confidence 0-1 that amount and reference are right. If the image is not a payment proof, set amount null and confidence below 0.2. Never invent a reference you cannot see.`;

export type ReceiptRead = { amount: number | null; reference: string | null; date: string | null; sender_name: string | null; channel: string | null; confidence: number };
export type Vision = { has: () => boolean; extract: (prompt: string, bytes: Uint8Array, mime: string, title: string) => Promise<string> };
const realVision: Vision = { has: hasVisionKey, extract: visionExtractText };

export async function sha256Hex(bytes: Uint8Array): Promise<string> {
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes as unknown as BufferSource)), (b) => b.toString(16).padStart(2, '0')).join('');
}

/** The model's JSON as a clean read: amount > 0 or null, reference upper-cased A-Z0-9 of 4-64 or null, date as YYYY-MM-DD or null. */
export function normalizeRead(j: Partial<ReceiptRead>): ReceiptRead {
  const amt = Number(j.amount);
  const ref = String(j.reference ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '');
  return {
    amount: Number.isFinite(amt) && amt > 0 ? amt : null, reference: ref.length >= 4 && ref.length <= 64 ? ref : null,
    date: /^\d{4}-\d{2}-\d{2}$/.test(String(j.date ?? '')) ? String(j.date) : null, sender_name: j.sender_name ? String(j.sender_name).slice(0, 80) : null,
    channel: j.channel ? String(j.channel).slice(0, 40) : null, confidence: Math.max(0, Math.min(1, Number(j.confidence) || 0)),
  };
}

/** OCR one image. `note` says why there is no read (PDF, no key, a failure); null when it read. */
export async function readReceipt(bytes: Uint8Array, mime: string, title: string, tag: string, vision: Vision = realVision): Promise<{ read: ReceiptRead | null; note: string | null }> {
  const readable = /^image\/(jpeg|png|webp)$/i.test(mime) && vision.has();
  if (!readable) return { read: null, note: mime.startsWith('application/pdf') ? 'PDF — not read automatically' : 'no vision key' };
  try {
    return { read: normalizeRead(parseModelJson<Partial<ReceiptRead>>(await vision.extract(PAYMENT_PROMPT, bytes, mime, title), {})), note: null };
  } catch (e) {
    console.error(`[${tag}] ocr`, String(e).slice(0, 120));
    return { read: null, note: 'OCR failed: ' + String(e).slice(0, 80) };
  }
}

export type EvidenceArgs = { bookingId: string; artifactId: string; idempotencyKey: string; parserVersion: string; hash: string; read: ReceiptRead | null; tag: string };

/** record_payment_evidence_candidate for one receipt. Returns the candidate id, or null and an error code (the RPC raises on bad input). */
// deno-lint-ignore no-explicit-any
export async function recordReceiptCandidate(db: any, a: EvidenceArgs): Promise<{ candidateId: string | null; error: string | null }> {
  const read = a.read;
  const { data, error } = await db.rpc('record_payment_evidence_candidate', {
    p_booking_id: a.bookingId, p_source_type: 'receipt_ocr', p_source_artifact_id: a.artifactId, p_content_hash: a.hash,
    p_idempotency_key: a.idempotencyKey, p_parser_version: a.parserVersion, p_observed_at: new Date().toISOString(),
    p_amount: read?.amount ?? null, p_currency: read ? 'PHP' : null, p_reference: read?.reference ?? null, p_confidence: read?.confidence ?? null,
    p_advisory_labels: read?.channel ? [read.channel.toLowerCase().replace(/[^a-z0-9_]/g, '_').slice(0, 40)].filter((l) => /^[a-z0-9_]{2,40}$/.test(l)) : [],
    p_failure_code: read ? null : 'unreadable',
  });
  if (error || !data) { console.error(`[${a.tag}] candidate`, String(error?.message ?? 'no id').slice(0, 120)); return { candidateId: null, error: 'candidate_not_recorded' }; }
  return { candidateId: data as string, error: null };
}
