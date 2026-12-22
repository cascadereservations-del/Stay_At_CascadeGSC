// direct-ical (Dec 22, 2026): the calendar link Airbnb imports so it blocks confirmed direct stays by itself.
// Pure, so feed.test.ts reads every rule:
//   - only confirmed direct stays (source 'direct', status 'confirmed') from calendar_events; Airbnb's own rows never go back (no echo);
//   - dates only: SUMMARY "Not available", no guest name, code, amount or note. The UID is a hash of our row uid, so it names nobody;
//   - one event per stay with the same UID every time, so a moved stay shifts on Airbnb and a cancelled stay drops out and frees its nights
//     at Airbnb's next refresh (every 3 hours, Airbnb help article 99);
//   - SUMMARY "Not available" also means that if Airbnb ever passed our text through to its export, calendar-sync's ical.ts would still read
//     it as a block (status 'blocked'), never as a new Airbnb stay; blocks.ts then labels it 'direct' automatically (no question to staff),
//     and the missed-block alert (airbnb_block_gaps_v1) counts it as covering the stay.
export type StayRow = { uid: string; source: string; status: string; checkin_date: string; checkout_date: string };

const ISO = /^\d{4}-\d{2}-\d{2}$/;
const ymd = (iso: string) => iso.replace(/-/g, '');

export async function uidHash(uid: string): Promise<string> {
  const b = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode('cascade-direct:' + uid)));
  return Array.from(b.slice(0, 12), (x) => x.toString(16).padStart(2, '0')).join('');
}

export function stamp(now: Date): string {
  return now.toISOString().replace(/[-:]/g, '').replace(/\.\d{3}Z$/, 'Z');
}

/** The stays that go into the feed: confirmed direct stays that end on or after `today`, valid dates only, soonest first. */
export function staysFor(rows: StayRow[], today: string): StayRow[] {
  return rows
    .filter((r) => r && r.source === 'direct' && r.status === 'confirmed' && ISO.test(r.checkin_date) && ISO.test(r.checkout_date)
      && r.checkout_date > r.checkin_date && r.checkout_date >= today)
    .sort((a, b) => (a.checkin_date < b.checkin_date ? -1 : a.checkin_date > b.checkin_date ? 1 : 0));
}

export async function buildIcal(rows: StayRow[], today: string, now: Date): Promise<string> {
  const ts = stamp(now), out = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Cascade Hideaway//Direct stays//EN', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH'];
  for (const r of staysFor(rows, today)) {
    out.push('BEGIN:VEVENT', `UID:${await uidHash(r.uid)}@cascade-direct`, `DTSTAMP:${ts}`,
      `DTSTART;VALUE=DATE:${ymd(r.checkin_date)}`, `DTEND;VALUE=DATE:${ymd(r.checkout_date)}`, 'SUMMARY:Not available', 'TRANSP:OPAQUE', 'END:VEVENT');
  }
  out.push('END:VCALENDAR');
  return out.join('\r\n') + '\r\n';
}
