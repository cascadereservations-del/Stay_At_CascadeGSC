// D-451: the free mid-stay clean schedule and the mid-stay message text. Synthetic dates only. deno test _shared/cascade-core/midstay.test.ts
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { midStayText, midstaySchedule } from './midstay.ts';

const addDays = (d: string, n: number) => { const x = new Date(d + 'T00:00:00Z'); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };
const START = '2026-12-01';
/** Every day of a stay of `nights`, as "d<index>:offer n/of" or "d<index>:clean n/of", for the days that are one. */
function days(nights: number, start = START): string[] {
  const end = addDays(start, nights), out: string[] = [];
  for (let d = -1; d <= nights + 1; d++) {
    const s = midstaySchedule({ start, end, today: addDays(start, d) });
    if (s.offer) out.push(`d${d}:offer ${s.n}/${s.of}`);
    if (s.clean) out.push(`d${d}:clean ${s.n}/${s.of}`);
  }
  return out;
}

Deno.test('schedule: under 5 nights nothing is offered', () => {
  for (const n of [1, 2, 3, 4]) assertEquals(days(n), [], `${n} nights`);
});

Deno.test('schedule boundary table: 5, 6, 9, 10, 14, 15 nights', () => {
  assertEquals(days(5), ['d3:offer 1/1', 'd4:clean 1/1']);
  assertEquals(days(6), ['d3:offer 1/1', 'd4:clean 1/1']);
  assertEquals(days(9), ['d3:offer 1/1', 'd4:clean 1/1'], '9 nights: the second clean day would be the check-out day, so none');
  assertEquals(days(10), ['d3:offer 1/2', 'd4:clean 1/2', 'd8:offer 2/2', 'd9:clean 2/2']);
  assertEquals(days(14), ['d3:offer 1/2', 'd4:clean 1/2', 'd8:offer 2/2', 'd9:clean 2/2'], '14 nights: clean 3 would be on the check-out day');
  assertEquals(days(15), ['d3:offer 1/3', 'd4:clean 1/3', 'd8:offer 2/3', 'd9:clean 2/3', 'd13:offer 3/3', 'd14:clean 3/3']);
});

Deno.test('schedule: the number of cleans is floor(nights / 5) and a clean day is never on or after check-out', () => {
  for (let nights = 1; nights <= 40; nights++) {
    const d = days(nights);
    assertEquals(d.filter((x) => x.includes(':clean')).length, Math.floor(nights / 5), `${nights} nights`);
    assertEquals(d.filter((x) => x.includes(':offer')).length, Math.floor(nights / 5), `${nights} nights`);
    for (const x of d) assert(Number(x.slice(1, x.indexOf(':'))) < nights, `${nights} nights: ${x} is before check-out`);
  }
});

Deno.test('schedule: returns exactly {offer, clean, n, of}; n and of are 0 on an ordinary day', () => {
  assertEquals(midstaySchedule({ start: START, end: addDays(START, 7), today: '2026-12-04' }), { offer: true, clean: false, n: 1, of: 1 });
  assertEquals(midstaySchedule({ start: START, end: addDays(START, 7), today: '2026-12-05' }), { offer: false, clean: true, n: 1, of: 1 });
  assertEquals(midstaySchedule({ start: START, end: addDays(START, 7), today: '2026-12-06' }), { offer: false, clean: false, n: 0, of: 1 });
  assertEquals(midstaySchedule({ start: START, end: addDays(START, 3), today: '2026-12-04' }), { offer: false, clean: false, n: 0, of: 0 });
});

Deno.test('schedule: a chain of 3 + 4 nights is one stay of 7 (chain-aware inputs), not two short ones', () => {
  // the caller passes the chain's start and end; the junction day (Dec 4) is day 3 of the whole stay
  assertEquals(midstaySchedule({ start: '2026-12-01', end: '2026-12-08', today: '2026-12-04' }), { offer: true, clean: false, n: 1, of: 1 });
  assertEquals(midstaySchedule({ start: '2026-12-01', end: '2026-12-08', today: '2026-12-05' }), { offer: false, clean: true, n: 1, of: 1 });
  // read as the 4-night second booking alone it would be nothing at all
  assertEquals(midstaySchedule({ start: '2026-12-04', end: '2026-12-08', today: '2026-12-07' }), { offer: false, clean: false, n: 0, of: 0 });
});

Deno.test('schedule: an explicit nights value wins over the dates; dates before check-in or after check-out give nothing', () => {
  assertEquals(midstaySchedule({ start: START, end: addDays(START, 7), nights: 4, today: '2026-12-04' }).offer, false);
  assertEquals(midstaySchedule({ start: START, end: addDays(START, 7), today: '2026-11-30' }), { offer: false, clean: false, n: 0, of: 1 });
  assertEquals(midstaySchedule({ start: START, end: addDays(START, 7), today: '2026-12-20' }), { offer: false, clean: false, n: 0, of: 1 });
});

Deno.test('message text: opens Good morning with the first name and keeps every line', () => {
  const t = midStayText('Ben');
  assert(t.startsWith('Good morning, Ben 🌿\n\nWe hope you\'re settling in comfortably'));
  assert(t.includes('a free mid-stay refresh tomorrow'));
  assert(t.endsWith('Marifel & The Cascade Team\nHotel Comfort. Home Warmth. 🌿'));
});
