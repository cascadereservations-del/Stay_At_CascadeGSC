// deno test --allow-read submit-booking/request.test.ts
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { cleanCompanions, cleanPhone, requestNotes } from './request.ts';
const src = await Deno.readTextFile(new URL('./index.ts', import.meta.url));

Deno.test('a country code or a leading 0 typed twice is put right; every other number stays as typed', () => {
  for (const v of ['+63 639175550114', '+63 +639175550114', '+63 09175550114', '+63 00639175550114', '+63 0917 555 0114']) assertEquals(cleanPhone(v), '+63 9175550114', v);
  for (const v of ['+63 917 555 0114', '09175550114', '+1 415 555 0117', '+63 63 221 1234', 'x']) assertEquals(cleanPhone(v), v);
});

Deno.test('companions: trimmed, 80 characters, at most 5, no repeats, never the booker, and only from a list of names', () => {
  assertEquals(cleanCompanions(['  Ben   Cruz ', 'ben cruz', '', null, 7, 'Tess O’Brien', "Tess O'Brien", 'ANA CRUZ'], 'Ana Cruz'), ['Ben Cruz', 'Tess O’Brien']);
  assertEquals(cleanCompanions(['A1', 'A2', 'A3', 'A4', 'A5', 'A6'], 'Ana').length, 5);
  assertEquals(cleanCompanions(['x'.repeat(200)], 'Ana')[0].length, 80);
  for (const v of [undefined, null, 'Ben Cruz', { 0: 'Ben' }]) assertEquals(cleanCompanions(v, 'Ana'), []);
});

Deno.test('the note keeps the site\'s own lines once, and is written for a caller that sends only the fields', () => {
  const site = 'With: Ben Cruz. Paying by GCash. ₱800 refundable deposit sent together';
  assertEquals(requestNotes(site, ['Ben Cruz'], true), site);
  assertEquals(requestNotes('Paying by GCash', ['Ben Cruz', 'Tess Tan'], true), 'With: Ben Cruz, Tess Tan. Paying by GCash. ₱800 refundable deposit sent together');
  assertEquals(requestNotes(null, [], true), '₱800 refundable deposit sent together');
  assertEquals(requestNotes(null, [], false), null);
});

Deno.test('a refusal never carries what check_availability knows about the other guest', () => {
  assert(!/conflicts: avail/.test(src));
  assertEquals([...src.matchAll(/error: 'dates_unavailable', conflicts: \[\]/g)].length, 2);
});

Deno.test('the companions are saved after the guest record, and a failure only logs', () => {
  const save = src.indexOf("rpc('set_direct_stay_people_v1', { p_booking_id: inquiryId, p_names: companions })");
  assert(save > src.indexOf("rpc('upsert_guest_for_booking'"));
  assert(/if \(error\) console\.error\('\[submit-booking\] set_direct_stay_people_v1 failed/.test(src));
});

Deno.test('more guests than the stored maximum is refused before anything is written, and only when one is stored', () => {
  const at = src.indexOf("error: 'too_many_guests'");
  assert(at > 0 && at < src.indexOf(".from('calendar_events').insert("));
  assert(/if \(maxGuests > 0 && pax > maxGuests\)/.test(src));
});
