// deno test airbnb-email-sync/payout-split.test.ts (invented codes only)
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { payoutByStay } from './payout-split.ts';
const home = (confirmation_code: string | undefined, amount: number) => ({ line_type: 'Home', confirmation_code, amount });
const run = (total: number, lines: Parameters<typeof payoutByStay>[1]) => [...payoutByStay(total, lines)];

Deno.test('two stays get their own line amounts, not half each', () =>
  assertEquals(run(12125.92, [home('HMTEST0001', 1594.12), home('HMTEST0002', 10531.80)]), [['HMTEST0001', 1594.12], ['HMTEST0002', 10531.8]]));
Deno.test('one stay keeps the whole payout, adjustment line included', () =>
  assertEquals(run(900, [home('HMTEST0001', 1000), { line_type: 'Adjustment', confirmation_code: 'HMTEST0001', amount: -100 }]), [['HMTEST0001', 900]]));
Deno.test('two lines for one stay count once; with another stay they are added up in centavos', () => {
  assertEquals(run(30.3, [home('HMTEST0001', 10.1), home('HMTEST0001', 20.2)]), [['HMTEST0001', 30.3]]);
  assertEquals(run(35.3, [home('HMTEST0001', 10.1), home('HMTEST0001', 20.2), home('HMTEST0002', 5)]), [['HMTEST0001', 30.3], ['HMTEST0002', 5]]);
});
Deno.test('an unreadable amount gives null; no Home line gives nothing', () => {
  assertEquals(run(10, [home('HMTEST0001', null as unknown as number), home('HMTEST0002', 5)]), [['HMTEST0001', null], ['HMTEST0002', 5]]);
  assertEquals(run(10, [home(undefined, 10), { line_type: 'Co-host', confirmation_code: 'HMTEST0001', amount: 10 }]), []);
});
