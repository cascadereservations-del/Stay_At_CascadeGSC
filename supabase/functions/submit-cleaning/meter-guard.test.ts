// deno test submit-cleaning/meter-guard.test.ts  (run from supabase/functions)
// Meter guard helpers: when the meter was read, and the notes the server keeps. Expected values are worked by hand.
import { assertEquals } from 'jsr:@std/assert@1';
import {
  clientNotesOf, deriveReadAt, isCountedFlag, insertMeterReading, isDatabaseErrorResponse, isMissingGuardColumn, mergeMeterNotes, prevReadingId, serverNotes, withoutGuardColumns,
} from './meter-guard.ts';

// Sunday 30 Nov 2026 09:00 Manila = 01:00Z
const NOW = new Date('2026-11-30T01:00:00Z');

Deno.test('readAt: earliest photo_exif beats a file time, even an earlier one', () => {
  const r = deriveReadAt([
    { takenAt: '2026-11-22T03:00:00Z', takenAtSource: 'photo_file' },
    { takenAt: '2026-11-23T04:00:00Z', takenAtSource: 'photo_exif' },
    { takenAt: '2026-11-23T03:30:00Z', takenAtSource: 'photo_exif' },
  ], '2026-11-23', NOW);
  assertEquals(r, { readAt: '2026-11-23T03:30:00.000Z', source: 'photo_exif' });
});

Deno.test('readAt: old client (takenAt, no source) counts as photo_file, earliest wins', () => {
  const r = deriveReadAt([{ takenAt: '2026-11-23T06:00:00Z' }, { takenAt: '2026-11-23T05:00:00Z' }], '2026-11-23', NOW);
  assertEquals(r, { readAt: '2026-11-23T05:00:00.000Z', source: 'photo_file' });
});

Deno.test('readAt: no usable photo time falls back to checkout day 12:00 Manila (04:00Z)', () => {
  assertEquals(deriveReadAt(undefined, '2026-11-23', NOW), { readAt: '2026-11-23T04:00:00.000Z', source: 'checkout' });
  assertEquals(deriveReadAt([{ takenAt: 'garbage' }, null, 5, { takenAt: null }], '2026-11-23', NOW), { readAt: '2026-11-23T04:00:00.000Z', source: 'checkout' });
});

Deno.test('readAt: a photo time in the future is ignored', () => {
  assertEquals(deriveReadAt([{ takenAt: '2026-12-05T00:00:00Z', takenAtSource: 'photo_exif' }], '2026-11-23', NOW).source, 'checkout');
});

Deno.test('readAt: no photo and no (or future, or bad) checkout = typed now', () => {
  assertEquals(deriveReadAt([], null, NOW), { readAt: NOW.toISOString(), source: 'typed' });
  assertEquals(deriveReadAt([], '2026-12-30', NOW).source, 'typed');   // checkout noon still ahead of now
  assertEquals(deriveReadAt([], 'not a date', NOW).source, 'typed');
});

const base = { readAt: '2026-11-23T04:00:00.000Z', source: 'photo_file' as const, checkoutDate: '2026-11-23', now: NOW,
  electricCurr: 4700, electricPrev: 4650, waterCurr: 120.5, waterPrev: 119.2, occupiedStay: true };

Deno.test('notes: a photo from checkout-1 to checkout+3 is fine; outside that span is photo_time_off (D-462)', () => {
  const at = (readAt: string, now: string) => serverNotes({ ...base, readAt, now: new Date(now) });
  assertEquals(at('2026-11-22T04:00:00.000Z', '2026-11-23T10:00:00Z'), []);                       // checkout-1
  assertEquals(at('2026-11-26T04:00:00.000Z', '2026-11-26T10:00:00Z'), []);                       // checkout+3
  assertEquals(at('2026-11-21T04:00:00.000Z', '2026-11-23T10:00:00Z'), ['photo_time_off']);       // checkout-2
  assertEquals(at('2026-11-27T04:00:00.000Z', '2026-11-27T10:00:00Z'), ['photo_time_off', 'late_entry']);   // checkout+4, sent 4 days after
});

Deno.test('notes: the Manila day decides, not the UTC day (photo at 23:30 Manila on the 23rd = 15:30Z)', () => {
  assertEquals(serverNotes({ ...base, readAt: '2026-11-23T15:30:00.000Z', now: new Date('2026-11-24T00:00:00Z') }), []);
});

Deno.test('notes: checkout and typed sources are never photo_time_off (no photo to judge)', () => {
  assertEquals(serverNotes({ ...base, source: 'checkout', readAt: '2026-11-23T04:00:00.000Z', now: new Date('2026-11-23T10:00:00Z') }), []);
  assertEquals(serverNotes({ ...base, source: 'typed', readAt: '2026-11-24T00:00:00.000Z', now: new Date('2026-11-24T00:00:00Z') }), []);
});

Deno.test('notes: same_as_last needs an occupied stay and a real previous value', () => {
  const t = { ...base, now: new Date('2026-11-23T10:00:00Z') };
  assertEquals(serverNotes({ ...t, electricCurr: 4650 }), ['same_as_last']);
  assertEquals(serverNotes({ ...t, waterCurr: 119.2 }), ['same_as_last']);
  assertEquals(serverNotes({ ...t, electricCurr: 4650, occupiedStay: false }), []);
  assertEquals(serverNotes({ ...t, electricCurr: 4650, electricPrev: null }), []);
  assertEquals(serverNotes({ ...t, electricCurr: 0, electricPrev: 0 }), []);   // 0 is unknown, never "the same"
});

Deno.test('notes: late_entry when sent more than 3 Manila days after the checkout, not at exactly 3', () => {
  assertEquals(serverNotes({ ...base, now: new Date('2026-11-27T04:00:00Z') }), ['late_entry']);   // 4 days
  assertEquals(serverNotes({ ...base, now: new Date('2026-11-26T15:00:00Z') }), []);               // 26 Nov Manila 23:00: exactly 3 days, not late
  assertEquals(serverNotes({ ...base, now: new Date('2026-11-26T16:00:00Z') }), ['late_entry']);   // 27 Nov 00:00 Manila: 4 days
  assertEquals(serverNotes({ ...base, checkoutDate: null, readAt: '2026-11-10T04:00:00.000Z', source: 'typed', now: NOW }), ['late_entry']);   // no checkout: the reading day stands in
});

Deno.test('merge: client notes are unioned, unknown and late_entry dropped, contract order, no repeats', () => {
  assertEquals(mergeMeterNotes(['late_entry'], ['back_to_back', 'photo_time_off', 'photo_time_off', 'late_entry', 'bogus', 7]),
    ['photo_time_off', 'back_to_back', 'late_entry']);
  assertEquals(mergeMeterNotes([], ['late_entry']), []);   // a client cannot claim late_entry
  assertEquals(mergeMeterNotes(['same_as_last'], undefined), ['same_as_last']);
  assertEquals(mergeMeterNotes([], 'photo_time_off'), []);
});

Deno.test('clientNotesOf: reads meterChecks.notes, anything else is empty', () => {
  assertEquals(clientNotesOf({ notes: ['same_as_last'] }), ['same_as_last']);
  assertEquals(clientNotesOf(null), []);
  assertEquals(clientNotesOf({ notes: 'x' }), []);
  assertEquals(clientNotesOf('x'), []);
});

Deno.test('prevReadingId: electric neighbour first, else water, else null', () => {
  assertEquals(prevReadingId({ prevElec: { row: { id: 'e' } }, prevWater: { row: { id: 'w' } } }), 'e');
  assertEquals(prevReadingId({ prevElec: null, prevWater: { row: { id: 'w' } } }), 'w');
  assertEquals(prevReadingId({ prevElec: { row: {} }, prevWater: null }), null);
});

Deno.test('isCountedFlag mirrors meter_counted_v1', () => {
  for (const f of [null, undefined, '', 'typed_accepted', 'estimated']) assertEquals(isCountedFlag(f), true);
  for (const f of ['first_reading', 're_entry', 'misread', 'duplicate', 'under_review', 'estimate_pending']) assertEquals(isCountedFlag(f), false);
});

Deno.test('old database: guard columns are stripped and the missing-column error is recognised', () => {
  const row = { session_id: 's', electric_curr: 1, read_at: 'x', read_at_source: 'typed', prev_reading_id: null, meter_notes: [] };
  assertEquals(withoutGuardColumns(row), { session_id: 's', electric_curr: 1 });
  assertEquals(isMissingGuardColumn({ code: '42703', message: 'column "read_at" of relation "meter_readings" does not exist' }), true);
  assertEquals(isMissingGuardColumn({ code: 'PGRST204', message: "Could not find the 'meter_notes' column of 'meter_readings' in the schema cache" }), true);
  assertEquals(isMissingGuardColumn({ code: '23505', message: 'duplicate key' }), false);
  assertEquals(isMissingGuardColumn({ code: '42703', message: 'column "foo" does not exist' }), false);
  assertEquals(isMissingGuardColumn(null), false);
});

Deno.test('readAt: a photo time more than 400 days old is ignored and the next source wins', () => {
  const old = '2025-10-01T03:00:00Z';   // 425 days before NOW
  assertEquals(deriveReadAt([{ takenAt: old, takenAtSource: 'photo_exif' }], '2026-11-28', NOW),
    { readAt: '2026-11-28T04:00:00.000Z', source: 'checkout' });
  // an old exif time falls to a recent file time, not to the checkout
  assertEquals(deriveReadAt([{ takenAt: old, takenAtSource: 'photo_exif' }, { takenAt: '2026-11-27T03:00:00Z', takenAtSource: 'photo_file' }], '2026-11-28', NOW),
    { readAt: '2026-11-27T03:00:00.000Z', source: 'photo_file' });
  // 399 days old is still believed
  assertEquals(deriveReadAt([{ takenAt: '2025-10-27T03:00:00Z', takenAtSource: 'photo_exif' }], null, NOW).source, 'photo_exif');
});

Deno.test('insert retry: any database error response retries once without the guard columns; thrown and network errors never retry', async () => {
  const row = { session_id: 's', electric_curr: 5, read_at: 'x', read_at_source: 'typed', prev_reading_id: 'gone', meter_notes: [] };
  const calls: Record<string, unknown>[] = [];
  const fake = (errs: ({ code?: string; message?: string } | null)[]) => (r: Record<string, unknown>) => {
    calls.push(r);
    const error = errs[calls.length - 1] ?? null;
    return Promise.resolve({ data: error ? null : [{ id: 'new-1' }], error });
  };
  // FK violation on prev_reading_id (23503): retried without guard columns, the reading is kept
  let out = await insertMeterReading(fake([{ code: '23503', message: 'violates foreign key constraint "meter_readings_prev_reading_id_fkey"' }, null]), row);
  assertEquals([calls.length, out.retried, out.guardColumns, out.res.data?.[0]?.id], [2, true, true, 'new-1']);
  const { prev_reading_id: _p, ...kept } = row as Record<string, unknown>;
  assertEquals(calls[1], kept, 'only prev_reading_id is dropped');
  // still failing: all the guard columns go
  calls.length = 0;
  out = await insertMeterReading(fake([{ code: '23503', message: 'meter_readings_prev_reading_id_fkey' }, { code: '23514', message: 'check' }, null]), row);
  assertEquals([calls.length, out.retried, out.guardColumns], [3, true, false]);
  assertEquals(calls[2], { session_id: 's', electric_curr: 5 });
  // a network failure on the second try may have landed: no third try
  calls.length = 0;
  out = await insertMeterReading(fake([{ code: '23503', message: 'meter_readings_prev_reading_id_fkey' }, { code: '', message: 'fetch failed' }]), row);
  assertEquals(calls.length, 2);
  // missing column: same path
  calls.length = 0;
  out = await insertMeterReading(fake([{ code: '42703', message: 'column "read_at" does not exist' }, null]), row);
  assertEquals([calls.length, out.retried], [2, true]);
  // success first time: one call, guard columns kept
  calls.length = 0;
  out = await insertMeterReading(fake([null]), row);
  assertEquals([calls.length, out.retried, out.guardColumns, calls[0] === row], [1, false, true, true]);
  // network failure (supabase-js returns an error with no code): no retry
  calls.length = 0;
  out = await insertMeterReading(fake([{ code: '', message: 'TypeError: fetch failed' }]), row);
  assertEquals([calls.length, out.retried, out.res.error?.message], [1, false, 'TypeError: fetch failed']);
  assertEquals(isDatabaseErrorResponse({ message: 'x' }), false);
  // a thrown error propagates after exactly one attempt
  calls.length = 0;
  let threw = false;
  try { await insertMeterReading((r) => { calls.push(r); return Promise.reject(new Error('socket hang up')); }, row); } catch { threw = true; }
  assertEquals([threw, calls.length], [true, 1]);
});
