// The signed-request gate for airbnb-email-sync (verify_jwt=false, writes with the service role, so every request is checked here first).
// Signature: lowercase hex HMAC-SHA256, key AIRBNB_SYNC_SECRET, over "<unix seconds>.<raw body bytes>". Signed by docs/gas/AirbnbEmailSync.gs;
// both sides are held to tests/fixtures/airbnb-sync-signing-vector.json.
// A replay inside the 300 s window changes nothing: every event is deduped by gmail_message_id.
import { cronSecretMatches } from '../_shared/cron-auth.ts'; // constant-time string compare

export const MAX_BODY_BYTES = 512 * 1024; // the Apps Script sends 20 events at most; the largest honest batch (20 chat texts, all \u-escaped) is under 300 KB
export const MAX_SKEW_S = 300;

/** The raw body, or null once it passes the cap (reading stops there). */
export async function readCapped(req: Request, max = MAX_BODY_BYTES): Promise<Uint8Array | null> {
  const chunks: Uint8Array[] = [];
  let size = 0;
  const reader = req.body?.getReader();
  while (reader) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.length;
    if (size > max) { await reader.cancel(); return null; }
    chunks.push(value);
  }
  const out = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) { out.set(c, at); at += c.length; }
  return out;
}

/** Why a request is refused, for the log only (the caller gets a bare 401). */
export type Refusal = 'secret_unset' | 'headers' | 'stale' | 'signature';

/** null = signed by a holder of the secret within the last (or next) 300 s. Fails closed when the secret is unset. */
export async function verifySignature(raw: Uint8Array, headers: Headers, secret: string | undefined, nowS: number): Promise<Refusal | null> {
  const key = secret?.trim(); // the Apps Script trims its copy too
  if (!key) return 'secret_unset';
  const ts = headers.get('x-airbnb-sync-timestamp') ?? '', given = headers.get('x-airbnb-sync-signature') ?? '';
  if (!/^\d{1,12}$/.test(ts) || !/^[0-9a-f]{64}$/.test(given)) return 'headers';
  if (Math.abs(nowS - Number(ts)) > MAX_SKEW_S) return 'stale';
  const enc = new TextEncoder(), prefix = enc.encode(`${ts}.`);
  const data = new Uint8Array(prefix.length + raw.length);
  data.set(prefix);
  data.set(raw, prefix.length);
  const hmac = await crypto.subtle.importKey('raw', enc.encode(key), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const expected = Array.from(new Uint8Array(await crypto.subtle.sign('HMAC', hmac, data)), (b) => b.toString(16).padStart(2, '0')).join('');
  return cronSecretMatches(expected, given) ? null : 'signature';
}
