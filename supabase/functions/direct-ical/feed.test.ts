import { assertEquals, assert } from 'jsr:@std/assert@1';
import { buildIcal, staysFor, uidHash, type StayRow } from './feed.ts';
import { parseIcal } from '../calendar-sync/ical.ts';

const row = (uid: string, ci: string, co: string, over: Partial<StayRow> = {}): StayRow => ({ uid, source: 'direct', status: 'confirmed', checkin_date: ci, checkout_date: co, ...over });
const NOW = new Date('2026-12-22T09:00:00Z');

Deno.test('only confirmed direct stays that have not ended go in; Airbnb rows never echo back', () => {
  const rows = [row('direct:a', '2026-12-26', '2026-12-28'), row('direct:b', '2026-12-10', '2026-12-12'), row('direct:c', '2026-12-30', '2027-01-02', { status: 'cancelled' }),
    row('x', '2026-12-26', '2026-12-28', { source: 'airbnb', status: 'blocked' }), row('direct:d', '2026-12-21', '2026-12-22'), row('direct:e', 'bad', '2026-12-28')];
  assertEquals(staysFor(rows, '2026-12-22').map((r) => r.uid), ['direct:d', 'direct:a']);
});

Deno.test('the feed carries dates only: no guest name, code or amount', async () => {
  const ics = await buildIcal([row('direct:6f1c2e', '2026-12-26', '2026-12-28')], '2026-12-22', NOW);
  assert(ics.includes('DTSTART;VALUE=DATE:20261226\r\n') && ics.includes('DTEND;VALUE=DATE:20261228\r\n'));
  assert(ics.includes('SUMMARY:Not available'));
  assert(!ics.includes('6f1c2e'), 'our row uid is hashed, never shown');
  assert(!/DESCRIPTION|ATTENDEE|ORGANIZER|LOCATION/.test(ics));
});

Deno.test('a moved stay keeps its UID so Airbnb shifts it; a cancelled stay drops out', async () => {
  const before = await buildIcal([row('direct:a', '2026-12-26', '2026-12-28')], '2026-12-22', NOW);
  const moved = await buildIcal([row('direct:a', '2026-12-29', '2026-12-31')], '2026-12-22', NOW);
  const uid = `UID:${await uidHash('direct:a')}@cascade-direct`;
  assert(before.includes(uid) && moved.includes(uid));
  assert(moved.includes('DTSTART;VALUE=DATE:20261229'));
  const cancelled = await buildIcal([row('direct:a', '2026-12-26', '2026-12-28', { status: 'cancelled' })], '2026-12-22', NOW);
  assert(!cancelled.includes('BEGIN:VEVENT'));
});

Deno.test('read back by our own Airbnb parser, an event is a block, never a new Airbnb stay', async () => {
  const ics = await buildIcal([row('direct:a', '2026-12-26', '2026-12-28')], '2026-12-22', NOW);
  const ev = parseIcal(ics);
  assertEquals(ev.length, 1);
  assertEquals(ev[0].status, 'blocked');
  assertEquals([ev[0].checkin, ev[0].checkout], ['2026-12-26', '2026-12-28']);
});

Deno.test('an empty feed is still a valid calendar', async () => {
  const ics = await buildIcal([], '2026-12-22', NOW);
  assertEquals(ics, 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Cascade Hideaway//Direct stays//EN\r\nCALSCALE:GREGORIAN\r\nMETHOD:PUBLISH\r\nEND:VCALENDAR\r\n');
});
