// deno test --allow-env release-expired-holds/report-reminders.test.ts - fakes only, synthetic data.
import { assertEquals } from 'jsr:@std/assert@1';
import { drain, type Deps, type Due, missingMessage, reminderBody, reminderTitle } from './report-reminders.ts';
import type { Sub } from './payout-notices.ts';

const due = (date: string, over: Partial<Due> = {}): Due => ({ request_id: 'aaaaaaaa-0000-4000-8000-000000000001', ref: 'ABCD1234', payee_user_id: 'u1', checkout_date: date, stage: 1, owed_dates: ['2026-10-22', '2026-10-19'], ...over });
const sub: Sub = { id: 's1', endpoint: 'https://push.example/x', p256dh: 'p', auth: 'a' };
const ok = { ok: true, status: 201, gone: false, transient: false };
function world(rows: Due[], over: Partial<Deps> = {}) {
  const claims: string[] = [], releases: string[] = [], sents: string[] = [], pushes: Array<Record<string, string>> = [], logs: string[] = [], deleted: string[] = [];
  const deps: Deps = { due: async () => ({ rows }),
    claim: async (r) => { claims.push(r.checkout_date); return true; }, release: async (r) => { releases.push(r.checkout_date); }, sent: async (r) => { sents.push(r.checkout_date); },
    subs: async () => [sub], push: async (_s, m) => { pushes.push(m); return ok; }, deleteSub: async (id) => { deleted.push(id); }, touchSub: async () => {}, log: (m) => logs.push(m), ...over };
  return { deps, claims, releases, sents, pushes, logs, deleted };
}

Deno.test('words (Dec 25): the count of unsent reports, one / two / six, a repeated date counted once, no pay words, no dates', () => {
  assertEquals([reminderTitle(['2026-10-19']), reminderBody(['2026-10-19'])], ['One cleaning report is not sent yet', 'When you have a moment, please send it.']);
  assertEquals([reminderTitle(['2026-10-19', '2026-10-19'])], ['One cleaning report is not sent yet']);
  assertEquals([reminderTitle(['2026-10-22', '2026-10-19']), reminderBody(['2026-10-22', '2026-10-19'])], ['2 cleaning reports are not sent yet', 'When you have a moment, please send them.']);
  assertEquals([reminderTitle(['2026-11-03', '2026-10-19', '2026-10-22', '2026-10-19'])], ['3 cleaning reports are not sent yet']);
  const six = ['2026-10-01', '2026-10-02', '2026-10-03', '2026-10-04', '2026-10-05', '2026-10-06'];
  assertEquals([reminderTitle(six), reminderBody(six)], ['6 cleaning reports are not sent yet', 'When you have a moment, please send them.']);
  for (const t of [reminderTitle(six), reminderBody(six), reminderTitle(['2026-10-19']), reminderBody(['2026-10-19'])]) {
    assertEquals(/owed|paid|pay|ahead|₱|Oct/i.test(t), false, t);
  }
});
Deno.test('one request with two owed dates: both rows claimed, ONE push with the contract text, both marked sent', async () => {
  const w = world([due('2026-10-19'), due('2026-10-22')]);
  assertEquals(await drain(w.deps), { groups: 1, sent: 1, failed: 0 });
  assertEquals(w.claims, ['2026-10-19', '2026-10-22']);
  assertEquals(w.sents, ['2026-10-19', '2026-10-22']);
  assertEquals(w.pushes, [{ title: '2 cleaning reports are not sent yet', body: 'When you have a moment, please send them.', url: './checklist/', tag: 'report-owed' }]);
  assertEquals(w.releases, []);
});
Deno.test('claim race: a lost first claim sends nothing; a lost later claim is not marked sent by us', async () => {
  const lost = world([due('2026-10-19'), due('2026-10-22')], { claim: async () => false });
  assertEquals(await drain(lost.deps), { groups: 1, sent: 0, failed: 0 });
  assertEquals([lost.pushes.length, lost.sents, lost.releases], [0, [], []]);
  const part = world([due('2026-10-19'), due('2026-10-22')], { claim: async (r) => r.checkout_date === '2026-10-19' });
  await drain(part.deps);
  assertEquals([part.pushes.length, part.sents], [1, ['2026-10-19']]);
});
Deno.test('W3: two requests and stages 1+3 due together for one payee -> ONE push, every row claimed and marked sent', async () => {
  const w = world([due('2026-10-19'), due('2026-10-19', { stage: 3 }), due('2026-10-22', { request_id: 'bbbbbbbb-0000-4000-8000-000000000002' })]);
  assertEquals(await drain(w.deps), { groups: 1, sent: 1, failed: 0 });
  assertEquals(w.pushes.length, 1);
  assertEquals([w.claims.length, w.sents.length], [3, 3]);
  const two = world([due('2026-10-19'), due('2026-10-19', { payee_user_id: 'u2' })]);
  assertEquals((await drain(two.deps)).sent, 2);
  assertEquals(two.pushes.length, 2);
});
Deno.test('transient failure releases every claim; a retry that works does not; permanent refusal closes; a dead sub is deleted and closes', async () => {
  const t = world([due('2026-10-19'), due('2026-10-22')], { push: async () => ({ ok: false, status: 503, gone: false, transient: true }) });
  assertEquals(await drain(t.deps), { groups: 1, sent: 0, failed: 1 });
  assertEquals([t.releases, t.sents], [['2026-10-19', '2026-10-22'], []]);
  let n = 0;
  const r = world([due('2026-10-19')], { push: async () => (++n === 1 ? { ok: false, status: 503, gone: false, transient: true } : ok) });
  assertEquals([(await drain(r.deps)).sent, r.releases], [1, []]);
  const p = world([due('2026-10-19')], { push: async () => ({ ok: false, status: 400, gone: false, transient: false }) });
  assertEquals([(await drain(p.deps)).sent, p.releases, p.sents, p.logs.length], [1, [], ['2026-10-19'], 1]);
  const g = world([due('2026-10-19')], { push: async () => ({ ok: false, status: 410, gone: true, transient: false }) });
  assertEquals([(await drain(g.deps)).sent, g.deleted, g.sents], [1, ['s1'], ['2026-10-19']]);
  const none = world([due('2026-10-19')], { subs: async () => [] });
  assertEquals([(await drain(none.deps)).sent, none.sents], [1, ['2026-10-19']]);
});
Deno.test('a throw after the claim releases it and does not stop the next group', async () => {
  let n = 0;
  const w = world([due('2026-10-19'), due('2026-10-19', { payee_user_id: 'u2' })], { subs: async () => { if (++n === 1) throw new Error('db down'); return [sub]; } });
  assertEquals(await drain(w.deps), { groups: 2, sent: 1, failed: 1 });
  assertEquals(w.releases, ['2026-10-19']);
});
Deno.test('W1: a subs read error releases every claim and marks nothing sent (never "no phone")', async () => {
  const w = world([due('2026-10-19'), due('2026-10-22')], { subs: async () => { throw new Error('57014'); } });
  assertEquals(await drain(w.deps), { groups: 1, sent: 0, failed: 1 });
  assertEquals([w.releases, w.sents, w.pushes.length], [['2026-10-19', '2026-10-22'], [], 0]);
});
Deno.test('W2: a release that throws does not stop the next payee', async () => {
  const w = world([due('2026-10-19'), due('2026-10-19', { payee_user_id: 'u2' })], { push: async () => ({ ok: false, status: 503, gone: false, transient: true }), release: async () => { throw new Error('rpc'); } });
  assertEquals((await drain(w.deps)).groups, 2);
});
Deno.test('W4: the shared deadline stops a new group when a worst-case group no longer fits', async () => {
  const w = world([due('2026-10-19')], { nowMs: () => 1_000_000, deadlineMs: 1_000_000 + 39_000 });
  assertEquals(await drain(w.deps), { groups: 0, sent: 0, failed: 0 });
  const ok2 = world([due('2026-10-19')], { nowMs: () => 1_000_000, deadlineMs: 1_000_000 + 41_000 });
  assertEquals((await drain(ok2.deps)).sent, 1);
});
Deno.test('no VAPID: nothing claimed; function missing or read failure: nothing thrown', async () => {
  const off = world([due('2026-10-19')], { push: null });
  assertEquals(await drain(off.deps), { groups: 0, sent: 0, failed: 0 });
  assertEquals(off.claims, []);
  assertEquals((await drain(world([], { due: async () => ({ rows: [], missing: true }) }).deps)).groups, 0);
  assertEquals((await drain(world([], { due: async () => { throw new Error('boom'); } }).deps)).groups, 0);
});
Deno.test('budget: a new group starts only inside the start window, the rest waits', async () => {
  let t = 0;
  const w = world([due('2026-10-19', { payee_user_id: 'a' }), due('2026-10-19', { payee_user_id: 'b' }), due('2026-10-19', { payee_user_id: 'c' })], { nowMs: () => (t += 15_000) });
  const r = await drain(w.deps);
  assertEquals(r.groups < 3, true);
  assertEquals(w.logs.some((m) => m.includes('time budget')), true);
});

Deno.test('missing_report_nudge: gentle text, dates only, one date opens that stay in the checklist', async () => {
  const one = missingMessage(['2026-12-21']);
  assertEquals(one, { title: 'Cleaning report not sent yet', body: 'The cleaning report for the 21 Dec check-out is not in yet. You can send it from the cleaning checklist when you have a moment.', url: './checklist/?stay=2026-12-21', tag: 'report-missing' });
  assertEquals(missingMessage(['2026-12-23', '2026-12-21', '2026-12-21']).body, 'The cleaning reports for the 21 Dec and 23 Dec check-outs are not in yet. You can send them from the cleaning checklist when you have a moment.');
  assertEquals(missingMessage(['2026-12-23', '2026-12-21']).url, './checklist/');
  // two stages and two dates for one cleaner: ONE push with the missing text
  const w = world([due('2026-12-21', { stage: 2, owed_dates: ['2026-12-21', '2026-12-23'] }), due('2026-12-23', { owed_dates: ['2026-12-21', '2026-12-23'] })], { message: missingMessage });
  assertEquals(await drain(w.deps), { groups: 1, sent: 1, failed: 0 });
  assertEquals(w.pushes.map((p) => p.title), ['Cleaning report not sent yet']);
  assertEquals(w.sents, ['2026-12-21', '2026-12-23']);
});
