import { assert, assertEquals } from 'jsr:@std/assert@1';
import { StaffAuthError } from '../_shared/staff-auth.ts';
import { buildRows, loadRecentRows, maskGuestText, threadKey } from '../_shared/cascade-core/inbox-recent.ts';
import { handleInboxRecent, type Deps } from './logic.ts';

const NOW = new Date('2026-11-30T04:00:00Z');
const turn = (id: string, from: string, text: string, min = 0) => ({ id, from, text, at: new Date(Date.UTC(2026, 10, 30, 1, min)).toISOString() });
const th = (channel: string, thread_ref: string, turns: unknown[], more: Record<string, unknown> = {}) => ({ channel, thread_ref, last_host_at: null, last_guest_at: null, open_handoffs: 0, has_booking: true, turns, ...more });
const stay = (i: number, threads: unknown, bucket: unknown = 1) => ({ stay_key: `b:${i}`, source: 'direct', bucket, first_name: `Guest${'ABCDEFG'[i]}`, checkin_date: '2026-11-28', checkout_date: '2026-12-02', has_booking: true, threads });
const payload = (stays: unknown[]) => ({ ok: true, today: '2026-11-30', stays });
const raw = (n: number) => payload(Array.from({ length: n }, (_, i) => stay(i, [th('messenger', `psid-${i}`, [
  { ...turn('a', 'guest', 'Hi po, magkano po ang extra bed? Pay to 09171234567'), role: 'guest' }, { ...turn('b', 'guest', 'send to me@example.com PHP 1,500'), role: 'guest' }])])));
const req = (m = 'POST') => new Request('https://x.test/staff-inbox-recent', { method: m, headers: { authorization: 'Bearer t', 'content-type': 'application/json' }, body: m === 'POST' ? '{}' : undefined });
function deps(o: { deny?: StaffAuthError; data?: unknown; fail?: boolean } = {}): Deps & { served: number } {
  const d = {
    served: 0,
    authorize: (_r: Request) => o.deny ? Promise.reject(o.deny) : Promise.resolve(),
    rows: async (now: Date) => { d.served++; if (o.fail) throw new Error('boom Maria 0917'); return buildRows(o.data ?? raw(7), now); },
    authorizeOwner: () => Promise.reject(new Error('the five-recent request never asks for owner')),
    airbnbRows: () => Promise.reject(new Error('the five-recent request never reads the owner rows')),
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
  assert(all.includes('[details removed]') && all.includes('[email hidden]') && all.includes('[amount hidden]'), all); // the phone line is scrubbed whole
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
  const [row] = await buildRows(payload([stay(0, [th('messenger', 'p', turns)])]), NOW);
  assertEquals(row.turns.length, 6);
  assertEquals(new Set(row.turns.map((t) => t.id)).size, 6);
  assertEquals(row.turns.map((t) => t.at), turns.slice(2).map((t) => t.at));
  assert(row.turns.every((t) => t.text.length <= 500));
});

Deno.test('Airbnb rows: guest turns only, need is ack or reply/question, key a:<reservation>', async () => {
  const mk = (turns: unknown[]) => payload([{ ...stay(0, [th('airbnb', '11111111-1111-1111-1111-111111111111', turns)], 2), first_name: 'Mary', checkin_date: '2026-12-01', checkout_date: '2026-12-05' }]);
  const [q] = await buildRows(mk([turn('1', 'host', 'we answered'), turn('2', 'guest', 'what time is check-in?')]), NOW);
  assertEquals(q.thread_key, 'a:11111111-1111-1111-1111-111111111111');
  assertEquals(q.turns.map((t) => t.from), ['guest']);
  assertEquals([q.need, q.reason, q.stay], ['reply', 'question', 'arriving']);
  const [a] = await buildRows(mk([turn('1', 'guest', 'Thank you!')]), NOW);
  assertEquals([a.need, a.reason], ['ack', 'thanks']);
  const [w] = await buildRows(mk([turn('1', 'guest', 'wait po')]), NOW);
  assertEquals(w.need, 'ack'); // never "none": no host state is known on Airbnb
});

Deno.test('last_host_at newer than the guest turn: none/host_last; open hand-off outranks it', async () => {
  const one = (more: Record<string, unknown>) => payload([stay(0, [th('messenger', 'p', [turn('1', 'guest', 'available po ba?', 0)], more)])]);
  const answered = '2026-11-30T03:00:00Z';
  assertEquals((await buildRows(one({ last_host_at: answered }), NOW))[0].reason, 'host_last');
  assertEquals((await buildRows(one({ last_host_at: answered, open_handoffs: 1 }), NOW))[0].reason, 'open_handoff');
});

Deno.test('bad stays, threads and shapes are dropped, never thrown; the old flat shapes read as nothing', async () => {
  const good = th('guide', 'th1', []);
  const rows = await buildRows(payload([null, stay(0, [null, { channel: 'x', thread_ref: 'r' }, th('messenger', '', []), good], 3), stay(1, [good], 4), stay(2, 'nope', 1)]), NOW);
  assertEquals(rows.length, 1);
  assertEquals([rows[0].thread_key, rows[0].stay, rows[0].need], ['g:th1', 'left', 'none']);
  assertEquals((await buildRows([{ channel: 'messenger', psid: 'p', turns: [turn('1', 'guest', 'hi')] }], NOW)).length, 0);
  assertEquals((await buildRows({ rows: [{ channel: 'messenger', psid: 'p' }] }, NOW)).length, 0);
  assertEquals((await buildRows({ ok: false, stays: [stay(0, [good])] }, NOW)).length, 0);
  assertEquals((await buildRows(null, NOW)).length, 0);
});

Deno.test('a stay with 2 threads yields 2 rows under 1 guest, in SQL order, with the stay fields on both', async () => {
  const rows = await buildRows(payload([stay(0, [th('guide', 'g-uuid', [turn('1', 'guest', 'hello po')]), th('messenger', 'psid-x', [turn('1', 'guest', 'hi po')])]), stay(1, [th('airbnb', 'res-1', [turn('1', 'guest', 'Hello?')])], 2)]), NOW);
  assertEquals(rows.map((r) => r.thread_key), ['g:g-uuid', await threadKey('messenger', 'psid-x'), 'a:res-1']);
  assertEquals(rows.map((r) => r.first_name), ['GuestA', 'GuestA', 'GuestB']);
  assertEquals(rows.map((r) => r.stay), ['staying', 'staying', 'arriving']);
  assertEquals(rows.map((r) => r.ref), ['g-uuid', 'psid-x', 'res-1']);
});

Deno.test('6 stays in the input: only the first 5 guests are used (the cap is guests, not rows)', async () => {
  const stays = Array.from({ length: 6 }, (_, i) => stay(i, [th('guide', `g${i}a`, [turn('1', 'guest', 'hi')]), th('messenger', `p${i}`, [turn('1', 'guest', 'hi')])]));
  const rows = await buildRows(payload(stays), NOW);
  assertEquals(rows.length, 10);
  assertEquals(new Set(rows.map((r) => r.first_name)).size, 5);
  assert(!rows.some((r) => r.first_name === 'GuestF'));
});

Deno.test('bucket 1 / 2 / 3 map to staying / arriving / left (dates do not override the bucket)', async () => {
  const rows = await buildRows(payload([1, 2, 3].map((b, i) => stay(i, [th('guide', `g${b}`, [turn('1', 'guest', 'hi')])], b))), NOW);
  assertEquals(rows.map((r) => r.stay), ['staying', 'arriving', 'left']);
});

Deno.test('a thread with an unknown channel is dropped; its stay-mates stay', async () => {
  const rows = await buildRows(payload([stay(0, [th('sms', 'x', [turn('1', 'guest', 'hi')]), th('guide', 'g1', [turn('1', 'guest', 'hi')])])]), NOW);
  assertEquals(rows.map((r) => r.thread_key), ['g:g1']);
});

Deno.test('Messenger bot turns (from host, role assistant) read as host turns and keep the open guest turn', async () => {
  const [row] = await buildRows(payload([stay(0, [th('messenger', 'p', [{ ...turn('m1', 'host', 'Hello, I am the assistant', 0), role: 'assistant' }, { ...turn('m2', 'guest', 'available po ba?', 1), role: 'guest' }])])]), NOW);
  assertEquals(row.turns.map((t) => t.from), ['host', 'guest']);
  assertEquals(row.open, [row.turns[1].id]);
});

Deno.test('a sixth guest key is not in the read: the draft lookup (loadRecentRows, then find by key) finds nothing, so the draft answers 403', async () => {
  const stays = Array.from({ length: 6 }, (_, i) => stay(i, [th('messenger', `psid-${i}`, [turn('1', 'guest', 'hi po')])]));
  const calls: [string, Record<string, unknown>][] = [];
  const db = { rpc: (fn: string, args: Record<string, unknown>) => { calls.push([fn, args]); return Promise.resolve({ data: payload(stays), error: null }); } };
  const rows = await loadRecentRows(db, NOW);
  assertEquals(calls[0][0], 's_inbox_recent_raw_v1');
  assertEquals(rows.length, 5);
  assertEquals(rows.find((r) => r.thread_key === 'm:nope-never-listed'), undefined);
  const k5 = await threadKey('messenger', 'psid-5'), k4 = await threadKey('messenger', 'psid-4');
  assertEquals(rows.find((r) => r.thread_key === k5), undefined);
  assertEquals(rows.find((r) => r.thread_key === k4)?.first_name, 'GuestE');
});

Deno.test('maskGuestText keeps dates, hides numbers of 7+ digits, e-mails, links and money', () => {
  const m = maskGuestText('Nov 29 to 2026-12-03, call +63 917 123 4567 or 0917-123-4567, a@b.co, https://x.test/a?b=1, PHP 2,500, 5 pax');
  assert(m.includes('Nov 29') && m.includes('2026-12-03') && m.includes('5 pax'), m);
  assert(!/917|a@b\.co|x\.test|2,500/.test(m), m);
});

Deno.test('fix2: the handler does not cap rows (the 5-guest cap is in buildRows): 5 guests x 2 threads = 10 rows, a 6th guest absent', async () => {
  const stays = Array.from({ length: 6 }, (_, i) => stay(i, [th('guide', `g${i}`, [turn('1', 'guest', 'hi po')]), th('messenger', `p${i}`, [turn('1', 'guest', 'hello po')])]));
  const j = await (await handleInboxRecent(req(), deps({ data: payload(stays) }))).json();
  assertEquals(j.rows.length, 10);
  assertEquals(new Set(j.rows.map((r: { first_name: string }) => r.first_name)).size, 5);
  assert(!j.rows.some((r: { first_name: string }) => r.first_name === 'GuestF'));
});

Deno.test('fix2: a limited read hides a guest surname and a companion on EVERY channel (Messenger, guide, Airbnb)', async () => {
  const said = 'My name is Maria Santos, with my husband Juan Dela Cruz';
  for (const ch of ['messenger', 'guide', 'airbnb']) {
    const [row] = await buildRows(payload([{ ...stay(0, [th(ch, 'ref-1', [turn('1', 'guest', said)])]), first_name: 'Maria Santos' }]), NOW);
    const all = row.turns.map((t) => t.text).join(' ');
    assert(!/Santos|Juan|Cruz/i.test(all), `${ch}: ${all}`);
    assertEquals(row.first_name, 'Maria');
  }
  // the surname alone, on a line with no list cue, is hidden through the stay's own name
  const [r2] = await buildRows(payload([{ ...stay(0, [th('messenger', 'p', [turn('1', 'guest', 'This is Mrs. Santos, is the pool open?')])]), first_name: 'Maria Santos' }]), NOW);
  assert(!/Santos/.test(r2.turns[0].text) && r2.turns[0].text.includes('pool'), r2.turns[0].text);
});

Deno.test('fix2: a turn id is stable when an older turn is dropped, and carries no text', async () => {
  const all = Array.from({ length: 5 }, (_, i) => turn(`m${i + 1}`, i % 2 ? 'host' : 'guest', `line number ${i}`, i));
  const [full] = await buildRows(payload([stay(0, [th('messenger', 'p', all)])]), NOW);
  const [trim] = await buildRows(payload([stay(0, [th('messenger', 'p', all.slice(1).map((t, i) => ({ ...t, id: `m${i + 1}` })))])]), NOW); // the SQL ids shifted
  const byAt = (r: typeof full) => Object.fromEntries(r.turns.map((t) => [t.at, t.id]));
  const a = byAt(full), b = byAt(trim);
  for (const at of Object.keys(b)) assertEquals(b[at], a[at]);
  assert(!full.turns.some((t) => /line|number/.test(t.id)));
});

Deno.test('fix2: firstNameOf takes the given name of "SURNAME, Given"; empty falls back to Guest', async () => {
  const { firstNameOf } = await import('../_shared/cascade-core/inbox-recent.ts');
  assertEquals(firstNameOf('SANTOS, Maria Luz'), 'Maria');
  assertEquals(firstNameOf('Maria Santos'), 'Maria');
  assertEquals(firstNameOf('SANTOS,'), 'Guest');
  assertEquals(firstNameOf(''), 'Guest');
  assertEquals(firstNameOf(null), 'Guest');
});
