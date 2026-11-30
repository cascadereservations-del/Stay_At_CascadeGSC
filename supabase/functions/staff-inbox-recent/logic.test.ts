import { assert, assertEquals } from 'jsr:@std/assert@1';
import { StaffAuthError } from '../_shared/staff-auth.ts';
import { buildRows, maskGuestText, threadKey } from '../_shared/cascade-core/inbox-recent.ts';
import { handleInboxRecent, type Deps } from './logic.ts';

const NOW = new Date('2026-11-30T04:00:00Z');
const turn = (id: string, from: string, text: string, min = 0) => ({ id, from, text, at: new Date(Date.UTC(2026, 10, 30, 1, min)).toISOString() });
const raw = (n: number) => Array.from({ length: n }, (_, i) => ({
  channel: 'messenger', psid: `psid-${i}`, first_name: `Guest${'ABCDEFG'[i]} Lastname`, stay: 'staying', checkin_date: '2026-11-28', checkout_date: '2026-12-02', has_booking: true,
  turns: [turn('a', 'guest', 'Hi po, magkano po ang extra bed? Pay to 09171234567'), turn('b', 'guest', 'send to me@example.com PHP 1,500')],
}));
const req = (m = 'POST') => new Request('https://x.test/staff-inbox-recent', { method: m, headers: { authorization: 'Bearer t', 'content-type': 'application/json' }, body: m === 'POST' ? '{}' : undefined });
function deps(o: { deny?: StaffAuthError; data?: unknown; fail?: boolean } = {}): Deps & { served: number } {
  const d = {
    served: 0,
    authorize: (_r: Request) => o.deny ? Promise.reject(o.deny) : Promise.resolve(),
    rows: async (now: Date) => { d.served++; if (o.fail) throw new Error('boom Maria 0917'); return buildRows(o.data ?? raw(7), now); },
    now: () => NOW, logError: () => {},
  };
  return d;
}

Deno.test('the gate runs first: a caller without the action gets 403 and no row is read', async () => {
  const d = deps({ deny: new StaffAuthError(403, 'staff_access_denied') });
  const r = await handleInboxRecent(req(), d);
  assertEquals(r.status, 403);
  assertEquals(d.served, 0);
  assertEquals((await r.json()).error, 'staff_access_denied');
});

Deno.test('no token = 401; a non-POST = 405; OPTIONS = 204', async () => {
  assertEquals((await handleInboxRecent(req(), deps({ deny: new StaffAuthError(401, 'authentication_required') }))).status, 401);
  assertEquals((await handleInboxRecent(req('GET'), deps())).status, 405);
  assertEquals((await handleInboxRecent(req('OPTIONS'), deps())).status, 204);
});

Deno.test('at most five rows, first name only, masked turns, opaque keys', async () => {
  const j = await (await handleInboxRecent(req(), deps())).json();
  assertEquals(j.ok, true);
  assertEquals(j.rows.length, 5);
  const row = j.rows[0];
  assertEquals(row.first_name, 'GuestA');
  assertEquals(row.thread_key, await threadKey('messenger', 'psid-0'));
  assert(/^m:[0-9a-f]{24}$/.test(row.thread_key), row.thread_key);
  assert(!JSON.stringify(j).includes('psid-0'), 'the psid never leaves');
  const all = row.turns.map((t: { text: string }) => t.text).join(' ');
  assert(!/0917|example\.com|1,500/.test(all), all);
  assert(all.includes('[number hidden]') && all.includes('[email hidden]') && all.includes('[amount hidden]'), all);
  assertEquals(Object.keys(row).sort(), ['channel', 'checkin_date', 'checkout_date', 'first_name', 'last_at', 'need', 'reason', 'stay', 'thread_key', 'turns']);
  assertEquals([row.need, row.reason], ['reply', 'question']);
});

Deno.test('a failed read is 502 and never an empty inbox', async () => {
  const r = await handleInboxRecent(req(), deps({ fail: true }));
  assertEquals(r.status, 502);
  assertEquals((await r.json()).error, 'inbox_unavailable');
});

Deno.test('500 characters a turn, 6 turns a row, newest kept', async () => {
  const turns = Array.from({ length: 8 }, (_, i) => turn(`t${i}`, i % 2 ? 'host' : 'guest', 'x'.repeat(900) + i, i));
  const [row] = await buildRows([{ channel: 'messenger', psid: 'p', first_name: 'Ann', checkin_date: '2026-11-28', checkout_date: '2026-12-02', turns }], NOW);
  assertEquals(row.turns.length, 6);
  assertEquals(row.turns.map((t) => t.id), ['t2', 't3', 't4', 't5', 't6', 't7']);
  assert(row.turns.every((t) => t.text.length <= 500));
});

Deno.test('Airbnb rows: guest turns only, need is ack or reply/question, key a:<reservation>', async () => {
  const mk = (turns: unknown[]) => ({ channel: 'airbnb', reservation_id: '11111111-1111-1111-1111-111111111111', first_name: 'Mary', checkin_date: '2026-12-01', checkout_date: '2026-12-05', turns });
  const [q] = await buildRows([mk([turn('1', 'host', 'we answered'), turn('2', 'guest', 'what time is check-in?')])], NOW);
  assertEquals(q.thread_key, 'a:11111111-1111-1111-1111-111111111111');
  assertEquals(q.turns.map((t) => t.from), ['guest']);
  assertEquals([q.need, q.reason, q.stay], ['reply', 'question', 'arriving']);
  const [a] = await buildRows([mk([turn('1', 'guest', 'Thank you!')])], NOW);
  assertEquals([a.need, a.reason], ['ack', 'thanks']);
  const [w] = await buildRows([mk([turn('1', 'guest', 'wait po')])], NOW);
  assertEquals(w.need, 'ack'); // never "none": no host state is known on Airbnb
});

Deno.test('last_host_at newer than the guest turn: none/host_last; open hand-off outranks it', async () => {
  const base = { channel: 'messenger', psid: 'p', first_name: 'Ann', checkin_date: '2026-11-28', checkout_date: '2026-12-02', turns: [turn('1', 'guest', 'available po ba?', 0)] };
  const answered = '2026-11-30T03:00:00Z';
  assertEquals((await buildRows([{ ...base, last_host_at: answered }], NOW))[0].reason, 'host_last');
  assertEquals((await buildRows([{ ...base, last_host_at: answered, open_handoffs: 1 }], NOW))[0].reason, 'open_handoff');
});

Deno.test('bad rows are dropped, never thrown; stay is derived when missing', async () => {
  const rows = await buildRows({ rows: [null, { channel: 'x' }, { channel: 'messenger' }, { channel: 'guide', thread_id: 'th1', first_name: 'Bo', checkin_date: '2026-11-20', checkout_date: '2026-11-25', turns: [] }] }, NOW);
  assertEquals(rows.length, 1);
  assertEquals([rows[0].thread_key, rows[0].stay, rows[0].need], ['g:th1', 'left', 'none']);
});

Deno.test('maskGuestText keeps dates, hides numbers of 7+ digits, e-mails, links and money', () => {
  const m = maskGuestText('Nov 29 to 2026-12-03, call +63 917 123 4567 or 0917-123-4567, a@b.co, https://x.test/a?b=1, PHP 2,500, 5 pax');
  assert(m.includes('Nov 29') && m.includes('2026-12-03') && m.includes('5 pax'), m);
  assert(!/917|a@b\.co|x\.test|2,500/.test(m), m);
});
