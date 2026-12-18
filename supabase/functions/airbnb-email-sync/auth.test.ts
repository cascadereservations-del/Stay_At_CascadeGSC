// deno test -A airbnb-email-sync/auth.test.ts
// The signed-request gate. Invented secrets and names only (public repo).
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { MAX_BODY_BYTES, readCapped, verifySignature } from './auth.ts';

const vector = JSON.parse(await Deno.readTextFile(new URL('../../../tests/fixtures/airbnb-sync-signing-vector.json', import.meta.url)));
const SECRET: string = vector.secret;
const NOW = Number(vector.timestamp);
const raw = new TextEncoder().encode(vector.body);
const headers = (timestamp: string | null, signature: string | null) => {
  const h = new Headers();
  if (timestamp !== null) h.set('x-airbnb-sync-timestamp', timestamp);
  if (signature !== null) h.set('x-airbnb-sync-signature', signature);
  return h;
};
const good = headers(vector.timestamp, vector.signature);

Deno.test('fixed vector (non-ASCII body: peso sign, emoji, accented name) is accepted', async () => {
  assertEquals(/[^\x00-\x7f]/.test(vector.body), true);
  assertEquals(await verifySignature(raw, good, SECRET, NOW), null);
});

Deno.test('a secret pasted with stray whitespace still verifies', async () => {
  assertEquals(await verifySignature(raw, good, `${SECRET}\n`, NOW), null);
});

Deno.test('clock skew: 300 s either way passes, 301 s is stale (past and future)', async () => {
  for (const now of [NOW + 300, NOW - 300]) assertEquals(await verifySignature(raw, good, SECRET, now), null);
  assertEquals(await verifySignature(raw, good, SECRET, NOW + 301), 'stale'); // old request replayed
  assertEquals(await verifySignature(raw, good, SECRET, NOW - 301), 'stale'); // timestamp from the future
});

Deno.test('a tampered body, a moved timestamp or the wrong secret is refused', async () => {
  const tampered = new TextEncoder().encode(vector.body.replace('1,234.00', '9,234.00'));
  assertEquals(await verifySignature(tampered, good, SECRET, NOW), 'signature');
  assertEquals(await verifySignature(raw, headers(String(NOW + 1), vector.signature), SECRET, NOW), 'signature');
  assertEquals(await verifySignature(raw, good, 'another-invented-secret', NOW), 'signature');
});

Deno.test('unset or blank secret refuses everything (fail closed)', async () => {
  for (const secret of [undefined, '', '   ']) assertEquals(await verifySignature(raw, good, secret, NOW), 'secret_unset');
});

Deno.test('missing or malformed headers are refused; the old shared-secret header alone is not enough', async () => {
  for (const h of [headers(null, null), headers(null, vector.signature), headers(vector.timestamp, null), headers('soon', vector.signature),
    headers(vector.timestamp, vector.signature.toUpperCase()), headers(vector.timestamp, vector.signature.slice(0, 63)), new Headers({ 'x-airbnb-sync-secret': SECRET })]) {
    assertEquals(await verifySignature(raw, h, SECRET, NOW), 'headers');
  }
});

Deno.test('readCapped returns the exact bytes up to the cap and null above it, with or without content-length', async () => {
  const req = (body: BodyInit) => new Request('http://localhost/', { method: 'POST', body });
  assertEquals(await readCapped(req(vector.body)), raw);
  assertEquals((await readCapped(req(new Uint8Array(MAX_BODY_BYTES))))?.length, MAX_BODY_BYTES);
  assertEquals(await readCapped(req(new Uint8Array(MAX_BODY_BYTES + 1))), null);
  const chunk = new Uint8Array(64 * 1024);
  let sent = 0;
  const stream = new ReadableStream<Uint8Array>({ pull(c) { if (sent++ < 100) c.enqueue(chunk); else c.close(); } });
  assertEquals(await readCapped(req(stream)), null);
  assertEquals(sent < 100, true, 'stops reading once over the cap');
});
