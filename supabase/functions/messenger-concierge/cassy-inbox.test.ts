// Cassy inbox (2026-11-30, lane L2): last_host_at on the echo branch (with a fallback for a database that has no column yet) and the distinct
// attachment markers stored in a guest turn. Same harness as s76-takeover.test.ts.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, probeEffects } = await import('./index.ts');

const now = new Date('2026-10-08T02:00:00Z');
// deno-lint-ignore no-explicit-any
type W = { table: string; v: any; failed?: boolean };
// deno-lint-ignore no-explicit-any
function fakeDb(row: any, noColumn = false) {
  const writes: W[] = [];
  // deno-lint-ignore no-explicit-any
  const q = (table: string, error: unknown = null): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: [], error });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve({ data: table === 'concierge_threads' ? row : null, error: null });
    // deno-lint-ignore no-explicit-any
    if (k === 'upsert' || k === 'insert' || k === 'update') return (v: any) => {
      const failed = noColumn && table === 'concierge_threads' && 'last_host_at' in v;
      writes.push({ table, v, failed });
      return q(table, failed ? { message: 'column "last_host_at" of relation "concierge_threads" does not exist' } : null);
    };
    return () => q(table);
  } });
  return { db: { from: (t: string) => q(t), rpc: () => Promise.resolve({ data: [], error: null }) }, writes };
}
// deno-lint-ignore no-explicit-any
async function turn(message: Record<string, unknown>, o: { noColumn?: boolean; history?: any[] } = {}) {
  const row = { psid: 'probe:ci', guest_name: 'Angel', human_until: null, bot_turns: 1, last_risk: null, last_mid: null, booking_flow: null,
    history: o.history ?? [{ role: 'bot', text: 'Hello po', at: '2026-10-08T01:00:00Z' }] };
  const { db, writes } = fakeDb(row, o.noColumn);
  // deno-lint-ignore no-explicit-any
  const calls: any[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'probe:ci' }, recipient: { id: 'page' }, message: { mid: 'm-' + Math.random(), ...message } }, 'auto', probeEffects(calls, 'Angel', now), now);
  return { calls, writes };
}

Deno.test('H1: a Page-inbox reply (echo) stamps last_host_at and still holds the bot', async () => {
  const { writes } = await turn({ is_echo: true, text: 'Hello po Ma’am Angel' });
  const w = writes.filter((x) => x.table === 'concierge_threads' && 'human_until' in x.v);
  assertEquals(w.length, 1);
  assertEquals(w[0].v.last_host_at, now.toISOString());
  assert(w[0].v.human_until, 'hold kept');
});

Deno.test('H1: a database without the last_host_at column retries the echo write without it (the hold is never lost)', async () => {
  const { writes } = await turn({ is_echo: true, text: 'Noted po' }, { noColumn: true });
  const w = writes.filter((x) => x.table === 'concierge_threads' && 'human_until' in x.v);
  assertEquals(w.length, 2);
  assertEquals(w[0].failed, true);
  assertEquals('last_host_at' in w[1].v, false);
  assert(w[1].v.human_until);
});

async function storedGuestText(attachments: unknown[]): Promise<string> {
  const real = globalThis.fetch;
  globalThis.fetch = (() => Promise.resolve(new Response('{}', { status: 500 }))) as typeof fetch;
  try {
    const { writes } = await turn({ attachments });
    const h = writes.filter((x) => x.table === 'concierge_threads' && x.v.history).at(-1)!.v.history;
    return h.filter((t: { role: string }) => t.role === 'guest').at(-1).text;
  } finally { globalThis.fetch = real; }
}

Deno.test('H5: distinct markers are stored for photo, voice, sticker and file turns', async () => {
  assertEquals(await storedGuestText([{ type: 'image', payload: { url: 'https://example.invalid/a.jpg' } }]), '[photo]');
  assertEquals(await storedGuestText([{ type: 'audio', payload: { url: 'https://example.invalid/a.mp4' } }]), '[voice]');
  assertEquals(await storedGuestText([{ type: 'image', payload: { url: 'https://example.invalid/s.png', sticker_id: 369239263222822 } }]), '[sticker]');
  assertEquals(await storedGuestText([{ type: 'file', payload: { url: 'https://example.invalid/a.pdf' } }]), '[file]');
});
