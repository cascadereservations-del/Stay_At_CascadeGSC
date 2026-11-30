import { assert, assertEquals, assertRejects } from 'jsr:@std/assert@1';
import { buildRow, INBOX_PROPERTY_ID } from './inbox-recent.ts';
import { loadAirbnbOwnerRows, OWNER_AIRBNB_KEY } from './inbox-airbnb-owner.ts';

const NOW = new Date('2026-12-01T04:00:00Z'); // Manila 2026-12-01
const rid = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const at = (min: number) => new Date(Date.UTC(2026, 10, 30, 0, min)).toISOString();
const msg = (n: number, min: number, text: string, res: Record<string, unknown> = {}) => ({
  id: `m-${n}-${min}`, reservation_id: rid(n), sent_at: at(min), body_masked: text,
  airbnb_reservations: { guest_name: 'Demo Guest', checkin_date: '2026-12-05', checkout_date: '2026-12-07', status: 'confirmed', ...res },
});

/** Records every builder call; answers like PostgREST would for an already filtered, already ordered result. */
function fakeDb(result: { data: unknown; error: unknown }) {
  const calls: unknown[][] = [];
  const q = new Proxy({}, {
    get: (_t, p: string) => p === 'then'
      ? (ok: (v: unknown) => unknown, no: (e: unknown) => unknown) => Promise.resolve(result).then(ok, no)
      : (...a: unknown[]) => { calls.push([p, ...a]); return q; },
  });
  return { calls, db: { from: (t: string) => { calls.push(['from', t]); return q; } } };
}

Deno.test('the query: property on the message, inner join, confirmed/completed only, newest first with id as the tie break, 400 at most', async () => {
  const f = fakeDb({ data: [], error: null });
  assertEquals(await loadAirbnbOwnerRows(f.db, NOW), []);
  assertEquals(f.calls, [
    ['from', 'airbnb_guest_messages'],
    ['select', 'id,reservation_id,sent_at,body_masked,airbnb_reservations!inner(guest_name,checkin_date,checkout_date,status)'],
    ['eq', 'property_id', INBOX_PROPERTY_ID],
    ['in', 'airbnb_reservations.status', ['confirmed', 'completed']],
    ['order', 'sent_at', { ascending: false }],
    ['order', 'id', { ascending: false }],
    ['limit', 400],
  ]);
});

Deno.test('with a reservation id the read is that stay only; an unknown one is an empty list', async () => {
  const f = fakeDb({ data: [], error: null });
  assertEquals(await loadAirbnbOwnerRows(f.db, NOW, rid(7)), []);
  assert(f.calls.some((c) => c[0] === 'eq' && c[1] === 'reservation_id' && c[2] === rid(7)), JSON.stringify(f.calls));
});

Deno.test('rows: one per stay, newest last message first, turns oldest first, stay word from the Manila date', async () => {
  const f = fakeDb({ error: null, data: [
    msg(2, 50, 'what time is check-in?', { guest_name: 'Bea Sample', checkin_date: '2026-12-01', checkout_date: '2026-12-03' }),
    msg(1, 40, 'Thank you!', { guest_name: 'SAMPLE, Carlo', checkin_date: '2026-11-28', checkout_date: '2026-12-01', status: 'completed' }),
    msg(2, 30, 'hello po', { guest_name: 'Bea Sample', checkin_date: '2026-12-01', checkout_date: '2026-12-03' }),
    msg(3, 20, 'is there parking?'),
  ] });
  const rows = await loadAirbnbOwnerRows(f.db, NOW);
  assertEquals(rows.map((r) => [r.thread_key, r.first_name, r.stay, r.need, r.reason, r.last_at]), [
    [`a:${rid(2)}`, 'Bea', 'staying', 'reply', 'question', at(50)],
    [`a:${rid(1)}`, 'Carlo', 'left', 'ack', 'thanks', at(40)],
    [`a:${rid(3)}`, 'Demo', 'arriving', 'reply', 'question', at(20)],
  ]);
  assertEquals(rows[0].turns.map((t) => [t.from, t.text, t.at]), [['guest', 'hello po', at(30)], ['guest', 'what time is check-in?', at(50)]]);
  assertEquals([rows[0].checkin_date, rows[0].checkout_date, rows[0].channel], ['2026-12-01', '2026-12-03', 'airbnb']);
});

Deno.test('stored text is passed as it is (masked when written), cut to 500 chars; the newest 6 turns are kept', async () => {
  // newest first: minute 9 down to 0
  const data = Array.from({ length: 10 }, (_, i) => msg(1, 9 - i, i === 0 ? 'My name is Demo Sample ' + 'x'.repeat(900) : `line ${9 - i}`));
  const [row] = await loadAirbnbOwnerRows(fakeDb({ data, error: null }).db, NOW);
  assertEquals(row.turns.map((t) => t.at), [4, 5, 6, 7, 8, 9].map(at));
  assertEquals(row.turns.at(-1)!.text.length, 500);
  assert(row.turns.at(-1)!.text.startsWith('My name is Demo Sample x'));
});

Deno.test('only the newest 8 messages of a stay reach buildRow (same ids and open list as buildRow over those 8)', async () => {
  // Minutes 0 and 1 are older than the newest 8 (2..9): they must not take part.
  const data = Array.from({ length: 10 }, (_, i) => msg(1, 9 - i, 'same words?'));
  const [row] = await loadAirbnbOwnerRows(fakeDb({ data, error: null }).db, NOW);
  const eight = [2, 3, 4, 5, 6, 7, 8, 9].map((m) => ({ from: 'guest', text: 'same words?', at: at(m) }));
  const want = await buildRow({ channel: 'airbnb', thread_ref: rid(1), turns: eight, has_booking: true }, { first_name: 'Demo Guest', checkin_date: '2026-12-05', checkout_date: '2026-12-07' }, NOW, { mask: false });
  assertEquals(row, want!);
});

Deno.test('at most 50 stays: the 50 with the newest messages', async () => {
  const data = Array.from({ length: 55 }, (_, i) => msg(i + 1, 100 - i, 'hi po, available?'));
  const rows = await loadAirbnbOwnerRows(fakeDb({ data, error: null }).db, NOW);
  assertEquals(rows.length, 50);
  assertEquals([rows[0].ref, rows[49].ref], [rid(1), rid(50)]);
});

Deno.test('a read error throws, also when no data comes back: never an empty list', async () => {
  await assertRejects(() => loadAirbnbOwnerRows(fakeDb({ data: null, error: { message: 'boom' } }).db, NOW), Error, 'inbox_airbnb_read_failed');
  await assertRejects(() => loadAirbnbOwnerRows(fakeDb({ data: null, error: null }).db, NOW), Error, 'inbox_airbnb_read_failed');
});

Deno.test('the owner key is a:<uuid> only', () => {
  assertEquals(OWNER_AIRBNB_KEY.exec(`a:${rid(1)}`)?.[1], rid(1));
  for (const k of ['a:res-1', `g:${rid(1)}`, `m:${rid(1)}`, `a:${rid(1)}x`, `xa:${rid(1)}`, 'a:']) assertEquals(OWNER_AIRBNB_KEY.test(k), false, k);
});
