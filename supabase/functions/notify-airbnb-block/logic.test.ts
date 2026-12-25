import { assertEquals, assert } from 'jsr:@std/assert@1';
import { message, nightsWords, run, type BlockDeps, type Gap, type Sub } from './logic.ts';

const sub = (id: string): Sub => ({ id, endpoint: 'https://push.example/' + id, p256dh: 'k', auth: 'a' });
const gap = (uid: string, nights: string[]): Gap => ({ uid, nights, key: `airbnb_block:${uid}:${nights.join(',')}` });
function deps(over: Partial<BlockDeps> & { claimed?: Set<string> } = {}) {
  const sent: Array<[string, string]> = [], deleted: string[] = [], claimed = over.claimed ?? new Set<string>();
  const d: BlockDeps = {
    gaps: async () => [gap('direct:A', ['2026-12-26', '2026-12-27'])],
    recipients: async () => [sub('p1'), sub('p2')],
    claim: async (k) => { if (claimed.has(k)) return false; claimed.add(k); return true; },
    push: async (s, m) => { sent.push([s.id, m.body]); return { ok: true, status: 201, gone: false, transient: false }; },
    deleteSub: async (id) => { deleted.push(id); },
    log: () => {},
    ...over,
  };
  return { d, sent, deleted, claimed };
}

Deno.test('dates read as runs of nights, check-in to check-out day', () => {
  assertEquals(nightsWords(['2026-12-26', '2026-12-27']), 'Dec 26 to 28');
  assertEquals(nightsWords(['2027-01-21', '2027-01-23']), 'Jan 21 to 22 and Jan 23 to 24');
  assertEquals(nightsWords(['2026-12-31']), 'Dec 31 to Jan 1');
});

Deno.test('the lock screen names the dates only, never a guest', () => {
  const m = message(gap('direct:A', ['2026-12-26', '2026-12-27']));
  assertEquals(m.title, 'Block nights on Airbnb');
  assertEquals(m.body, 'A direct stay, Dec 26 to 28, is still open on Airbnb. Block those nights there.');
  assertEquals(m.url, './#home');
  assertEquals(message(gap('direct:B', ['2026-12-26'])).body, 'A direct stay, Dec 26 to 27, is still open on Airbnb. Block that night there.');
});

Deno.test('one push per gap to every admin phone, and only once per stay and nights', async () => {
  const t = deps();
  assertEquals((await run(t.d)).pushed, 1);
  assertEquals(t.sent.map((s) => s[0]), ['p1', 'p2']);
  const again = await run(t.d);
  assertEquals(again.pushed, 0, 'the next hour does not push the same gap again');
  assertEquals(t.sent.length, 2);
});

Deno.test('a date change that leaves new open nights alerts again', async () => {
  const t = deps();
  await run(t.d);
  t.d.gaps = async () => [gap('direct:A', ['2026-12-28'])];
  assertEquals((await run(t.d)).pushed, 1);
});

Deno.test('no phones, no claim: the next hour tries again', async () => {
  const t = deps({ recipients: async () => [] });
  assertEquals((await run(t.d)).skipped, 'no_recipients');
  assertEquals(t.claimed.size, 0);
});

Deno.test('nothing open or nothing readable sends nothing', async () => {
  assertEquals((await run(deps({ gaps: async () => [] }).d)).skipped, 'no_gaps');
  assertEquals((await run(deps({ gaps: async () => null }).d)).skipped, 'gaps_unreadable');
  assertEquals((await run(deps({ push: null }).d)).skipped, 'push_not_configured');
});

Deno.test('a dead phone is removed; a transient failure is tried once more', async () => {
  let tries = 0;
  const t = deps({ push: async (s) => { tries++; return s.id === 'p1' ? { ok: false, status: 410, gone: true, transient: false } : { ok: tries > 2, status: tries > 2 ? 201 : 503, gone: false, transient: tries <= 2 }; } });
  await run(t.d);
  assertEquals(t.deleted, ['p1']);
  assert(tries === 3, 'p2 was retried once');
});

Deno.test('while the staff-alerts job runs, a stay that arrives within 7 days is left to Do now, unclaimed; a later one still gets its one push', async () => {
  const gaps = async () => [gap('direct:A', ['2026-12-26']), gap('direct:B', ['2027-01-20'])];
  const on = deps({ gaps, today: () => '2026-12-20', alertsLive: async () => true });
  assertEquals((await run(on.d)).pushed, 1);
  assertEquals([...on.claimed], ['airbnb_block:direct:B:2027-01-20']);
  assertEquals((await run(deps({ gaps, today: () => '2026-12-20', alertsLive: async () => false }).d)).pushed, 2);
});
