import { assert, assertEquals } from 'jsr:@std/assert@1';
import { asksToChange, sourcesOf } from './index.ts';
import { TOOL_DECLS } from '../_shared/cascade-core/tools.ts';

Deno.test('change requests are refused without a model call', () => {
  for (const q of ['log 500 for gas', 'Delete the booking', 'please cancel Sat stay', 'send the guest a message', 'change checkout to 2pm']) assert(asksToChange(q), q);
  for (const q of ['Who checks in next?', "What's low on stock?", 'This month\'s figures', 'Any returning guests soon?', 'how many nights booked in Jan']) assert(!asksToChange(q), q);
});
Deno.test('sources name the screen each tool reads', () => {
  assertEquals(sourcesOf(['stays', 'guest_stays', 'low_stock']), ['Bookings', 'Inventory']);
  assertEquals(sourcesOf([]), []);
});
Deno.test('only read tools are offered', () => {
  const names = TOOL_DECLS.map((t) => t.name).sort();
  assertEquals(names, ['guest_history', 'guest_stays', 'inventory_report', 'low_stock', 'period_metrics', 'stays']);
});
