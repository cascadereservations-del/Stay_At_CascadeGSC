// D-451: mid-stay clean offer card (admin sends the message by hand) and the cleaners' Staff task. Synthetic fixtures only. deno test daily-digest/midstay.test.ts
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import type { Chain } from '../_shared/cascade-core/chains.ts';
import { midStayText } from '../_shared/cascade-core/midstay.ts';
import { autoKeyboard, templateOf } from '../_shared/cascade-core/format.ts';
import { midStayCleanTask, midStayOfferCard, midStayPlan, openMidStayCleanTasks } from './cards.ts';

const row = (uid: string, guest: string | null, checkin: string, checkout: string) => ({ uid, guest_name: guest, checkin_date: checkin, checkout_date: checkout });
const chain: Chain = {
  junction_date: '2026-12-04', guest_id: 'g-1', guest_name: 'Dina Cruz',
  first_uid: 'uid-a', first_source: 'airbnb', first_code: 'HMTEST0001', first_checkin: '2026-12-01',
  next_uid: 'uid-b', next_code: 'HMTEST0002', next_checkout: '2026-12-08',
};

Deno.test('plan: a 7-night stay offers on day 3 and cleans on day 4, nothing on the days between', () => {
  const rows = [row('u1', 'Ben Cruz', '2026-12-01', '2026-12-08')];
  const day = (d: string) => midStayPlan(rows, d, []);
  assertEquals(day('2026-12-03'), { offers: [], cleans: [] });
  assertEquals(day('2026-12-04').offers, [{ start: '2026-12-01', end: '2026-12-08', n: 1, of: 1, first: 'Ben', name: 'Ben Cruz' }]);
  assertEquals(day('2026-12-04').cleans, []);
  assertEquals(day('2026-12-05').cleans.map((c) => [c.n, c.of, c.first]), [[1, 1, 'Ben']]);
  assertEquals(day('2026-12-05').offers, []);
  assertEquals(day('2026-12-06'), { offers: [], cleans: [] });
});

Deno.test('plan: a stay of under 5 nights never offers', () => {
  assertEquals(midStayPlan([row('u1', 'Ben', '2026-12-01', '2026-12-05')], '2026-12-04', []), { offers: [], cleans: [] });
});

Deno.test('plan: a chain of 3 + 4 nights is one stay of 7; on the junction day both rows are in house but it is offered once', () => {
  const rows = [row('uid-a', 'Dina Cruz', '2026-12-01', '2026-12-04'), row('uid-b', 'Dina Cruz', '2026-12-04', '2026-12-08')];
  const p = midStayPlan(rows, '2026-12-04', [chain]);
  assertEquals(p.offers.map((o) => [o.start, o.end, o.n, o.of]), [['2026-12-01', '2026-12-08', 1, 1]]);
  assertEquals(midStayPlan([rows[1]], '2026-12-05', [chain]).cleans.map((o) => [o.start, o.n, o.of]), [['2026-12-01', 1, 1]]);
  assertEquals(midStayPlan([rows[1]], '2026-12-05', []), { offers: [], cleans: [] }, 'read as a lone 4-night booking it is nothing');
});

Deno.test('plan: a blank Airbnb name falls back to the guest wording, "Reserved" is not a name', () => {
  const o = midStayPlan([{ uid: 'u', guest_name: null, raw_summary: 'Reserved', checkin_date: '2026-12-01', checkout_date: '2026-12-08' }], '2026-12-04', []).offers[0];
  assertEquals([o.first, o.name], ['the guest', '']);
  assert(midStayOfferCard(o, '2026-12-04').text.includes('Good morning, there 🌿'));
});

Deno.test('offer card: the what line, the date, the whole message under a 📨 ⤵ block so Show as text and Revise appear', () => {
  const o = midStayPlan([row('u1', 'Ben Cruz', '2026-12-01', '2026-12-11')], '2026-12-09', []).offers[0];
  assertEquals([o.n, o.of], [2, 2]);
  const c = midStayOfferCard(o, '2026-12-09');
  assert(c.text.startsWith('💬 GUEST · mid-stay clean offer\n\nMid-stay clean offer: Ben, clean 2 of 2 would be tomorrow (Thu 10 Dec).'));
  // start 2026-12-01, offer day 2026-12-09 is day 8, so the clean is tomorrow, 2026-12-10
  assert(c.text.endsWith(`📨 ⤵\n${midStayText('Ben')}`), 'the full message is the last block');
  assertEquals(c.text.split('📨 ⤵').length - 1, 1);
  assert(templateOf(c.text) !== '', 'the card carries a template mark');
  assertEquals(autoKeyboard(c.text)?.inline_keyboard[0].map((b) => b.callback_data), ['tpl:copy', 'tpl:revise']);
  assertEquals([c.kind, c.ref], ['midstay_offer', '2026-12-01:2']);
  assert(!/₱|PHP|[0-9]{7,}|@/.test(c.text), 'OPS card: no money, phone or e-mail');
});

Deno.test('clean task: stable ref per stay and clean, first name only, due today', () => {
  const o = midStayPlan([row('u1', 'Ben Cruz', '2026-12-01', '2026-12-11')], '2026-12-05', []).cleans[0];
  const t = midStayCleanTask(o, '2026-12-05');
  assertEquals(t.ref, '2026-12-01:1');
  assertEquals(t.title, 'Mid-stay clean today: Ben (only if the guest said yes - check with Marifel)');
  assertEquals(t.due, '2026-12-05');
  assert(t.detail.includes('Clean 1 of 2') && !t.detail.includes('Cruz'), 'first name only');
  assertEquals(midStayCleanTask(midStayPlan([row('u9', 'Ben Cruz', '2026-12-01', '2026-12-11')], '2026-12-10', []).cleans[0], '2026-12-10').ref, '2026-12-01:2');
});

Deno.test('RPC: one midstay_clean_task_v1 call per clean with the exact args; a failing or throwing RPC never throws', async () => {
  const calls: Array<[string, Record<string, unknown>]> = [];
  const ok = { rpc: (n: string, a: Record<string, unknown>) => { calls.push([n, a]); return Promise.resolve({ data: { ok: true }, error: null }); } };
  const cleans = midStayPlan([row('u1', 'Ben Cruz', '2026-12-01', '2026-12-08')], '2026-12-05', []).cleans;
  assertEquals(await openMidStayCleanTasks(ok, 'prop-1', cleans, '2026-12-05'), 1);
  assertEquals(calls, [['midstay_clean_task_v1', {
    p_property_id: 'prop-1', p_source_ref: '2026-12-01:1',
    p_title: 'Mid-stay clean today: Ben (only if the guest said yes - check with Marifel)',
    p_detail: midStayCleanTask(cleans[0], '2026-12-05').detail, p_due: '2026-12-05',
  }]]);
  const bad = { rpc: () => Promise.resolve({ data: null, error: { message: 'function does not exist' } }) };
  assertEquals(await openMidStayCleanTasks(bad, 'prop-1', cleans, '2026-12-05'), 0);
  const boom = { rpc: () => Promise.reject(new Error('network')) };
  assertEquals(await openMidStayCleanTasks(boom, 'prop-1', cleans, '2026-12-05'), 0);
  assertEquals(await openMidStayCleanTasks(ok, 'prop-1', [], '2026-12-05'), 0);
});
