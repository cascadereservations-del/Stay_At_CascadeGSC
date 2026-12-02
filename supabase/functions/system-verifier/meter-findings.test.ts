// deno test system-verifier/meter-findings.test.ts  (run from supabase/functions)
// V24 meter guard: RPC rows become findings, and the cards say exactly what the contract says.
import { assertEquals, assertStringIncludes, assert } from 'jsr:@std/assert@1';
import { meterGuardFindings } from './meter-findings.ts';
import { buildCards, redCard } from './cards.ts';

const NOW = new Date('2026-12-02T00:00:00Z');
const row = (kind: string, severity: string, details: Record<string, unknown>) => ({ reading_id: 'r-1', kind, severity, details: { session_id: 's-1', ...details } });

Deno.test('rows become V24 findings keyed by kind and reading; junk rows are skipped', () => {
  const fs = meterGuardFindings([row('meter_spike', 'yellow', {}), row('meter_chain_broken', 'red', {}), { reading_id: 'x', kind: 'bogus' }, { kind: 'meter_spike' }, null]);
  assertEquals(fs.map((x) => [x.key, x.check_id, x.severity]), [['V24:meter_spike:r-1', 'V24', 'yellow'], ['V24:meter_chain_broken:r-1', 'V24', 'red']]);
  assertEquals(meterGuardFindings(null), []);
  assertEquals(meterGuardFindings('x'), []);
});

Deno.test('chain broken: red card, contract sentence, fix line and the meter card link', () => {
  const [x] = meterGuardFindings([row('meter_chain_broken', 'red', { checkout: '2026-11-07', prev: 4130, before: 4100 })]);
  const t = redCard(x, NOW).text;
  assertStringIncludes(t, 'Meter chain broken on the 7 Nov reading: it starts at 4130 but the reading before ended at 4100.');
  assertStringIncludes(t, 'set the start to 4100.');
  assertStringIncludes(t, 'Open meter card: https://cascadereservations-del.github.io/cascade-admin-dashboard/#/operations/cleaning/s-1');
});

Deno.test('yellow kinds: contract sentences, one card each with the link when alone', () => {
  const cases: [string, Record<string, unknown>, string][] = [
    ['meter_photo_date', { checkout: '2026-11-20', taken: '2026-11-17' }, "Photo date doesn't match: 20 Nov checkout, photo taken 17 Nov."],
    ['meter_same_number', { checkout: '2026-11-20', n: 600 }, "Electric reading didn't move (600) across the 20 Nov stay."],
    ['meter_late_entry', { checkout: '2026-11-23', days: 5 }, 'Reading sent 5 days after the 23 Nov checkout.'],
  ];
  for (const [kind, d, want] of cases) {
    const cards = buildCards({ new: meterGuardFindings([row(kind, 'yellow', d)]), remind: [], resolved: [] }, NOW, '2 Dec');
    assertEquals(cards.length, 1);
    assertStringIncludes(cards[0].text, want);
    assertStringIncludes(cards[0].text, 'Open meter card: ');
  }
});

Deno.test('a finding with empty details still renders a clean card', () => {
  for (const kind of ['meter_chain_broken', 'meter_photo_date', 'meter_same_number', 'meter_late_entry', 'meter_spike']) {
    const t = buildCards({ new: meterGuardFindings([{ reading_id: 'r', kind, severity: 'yellow', details: null }]), remind: [], resolved: [] }, NOW, '2 Dec')[0].text;
    for (const bad of ['undefined', 'null', 'NaN', 'Invalid']) assert(!t.includes(bad), `"${bad}" in ${t}`);
  }
});
