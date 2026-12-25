import { assert, assertEquals, assertStringIncludes } from 'jsr:@std/assert@1';
import { type Alias, aliasNorm, loadAliases, recentDate, refNo, rememberedFor, SUPPLY_KEYS, withToday } from './facts.ts';

const NOW = Date.parse('2026-12-25T03:02:00Z'); // 25 Dec 2026, 11:02 AM in Manila

Deno.test('the model is told today in Manila', () => {
  assertStringIncludes(withToday('BASE', NOW), 'BASE\nToday is 2026-12-25');
  assertStringIncludes(withToday('BASE', Date.parse('2026-12-31T17:00:00Z')), 'Today is 2027-01-01');
  assertStringIncludes(SUPPLY_KEYS, '"tracking_no"');
});

Deno.test('recentDate: the 25 Dec receipt read as 2023 is 24 Dec 2026; good dates stay; the read date is kept for the note', () => {
  assertEquals(recentDate('2023-12-24', NOW), { date: '2026-12-24', read: '2023-12-24' });
  assertEquals(recentDate('2026-12-24', NOW), { date: '2026-12-24' });
  assertEquals(recentDate('2026-01-02', NOW), { date: '2026-01-02' });
  assertEquals(recentDate('2025-12-25', NOW), { date: '2025-12-25' }, 'a year ago to the day may be true');
  assertEquals(recentDate('2025-12-24', NOW).date, '2026-12-24');
  assertEquals(recentDate('2023-12-28', NOW).date, '2025-12-28', 'never a day to come');
  assertEquals(recentDate('2023-12-31', Date.parse('2027-01-02T03:00:00Z')).date, '2026-12-31', 'over New Year');
  assertEquals(recentDate('2024-02-29', NOW), { date: null, read: '2024-02-29' });
  assertEquals(recentDate(null, NOW), { date: null });
});

Deno.test('refNo: capitals and digits; no words, no short bits, no card numbers', () => {
  assertEquals(refNo(' PH-9900 00000001z '), 'PH990000000001Z');
  assertEquals([refNo(null), refNo('N/A'), refNo('none'), refNo('A1'), refNo('X'.repeat(50) + '1')], [null, null, null, null, null]);
  assertEquals(refNo('4111 1111 1111 1111'), null);
  assertEquals(refNo('257158'), '257158');
});

const A = new Map<string, Alias>([
  ['dove deeply nourish body wash 1 1 650', { item_id: 'wash', pack_factor: 2 }],
  ['breeze 6 1 sachet', { item_id: 'breeze', pack_factor: 7 }],
  ['joy lemon 250ml', { item_id: 'joy-small', pack_factor: 1 }],
]);
Deno.test('rememberedFor: the same text, and nearly the same text with the same numbers', () => {
  assertEquals(rememberedFor('DOVE Deeply Nourish Body Wash 1 + 1 650...', A)?.alias, 'dove deeply nourish body wash 1 1 650');
  assertEquals(rememberedFor('DOVE Deeply Nourish Body Wash 1 + 1 650ml', A)?.item_id, 'wash', 'the two reads of the 25 Dec receipt');
  assertEquals(rememberedFor('DOVE Deeply Nourish Body Wash 1 + 1 1000ml', A), null, 'another size is asked');
  assertEquals(rememberedFor('DOVE Deeply Nourish Body Wash 650ml', A), null, 'without the 1 + 1 it is asked');
  assertEquals(rememberedFor('Joy lemon 500ml', A), null);
  assertEquals(rememberedFor('Safeguard bar', A), null);
  assertEquals(rememberedFor('', A), null);
  const two = new Map(A); two.set('dove deeply nourish body wash 1 1 650g', { item_id: 'other', pack_factor: 1 });
  assertEquals(rememberedFor('DOVE Deeply Nourish Body Wash 1 + 1 650ml', two), null, 'two different matches that near: asked');
});

Deno.test('loadAliases: active items only, undone matches skipped, a read error costs the memory only', async () => {
  const seen: unknown[] = [];
  // deno-lint-ignore no-explicit-any
  const db = (r: unknown): any => ({ from: () => ({ select: () => ({ eq: () => ({ is: (...a: unknown[]) => { seen.push(a); return Promise.resolve(r); } }) }) }) });
  const m = await loadAliases(db({ data: [{ alias_norm: 'a', item_id: '1', pack_factor: '2.0000', pack_read: '2' }, { alias_norm: 'b', item_id: '2', pack_factor: null, pack_read: null }], error: null }), 'p', new Set(['1']));
  assertEquals([...m], [['a', { item_id: '1', pack_factor: 2, pack_read: 2 }]]);
  assertEquals(seen, [['forgotten_at', null]]);
  assertEquals((await loadAliases(db({ data: null, error: { message: 'x' } }), 'p', new Set(['1']))).size, 0);
  assert(aliasNorm('  Breeze  6+1 Sachet!! ') === 'breeze 6 1 sachet');
});
