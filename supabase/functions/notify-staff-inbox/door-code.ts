// door_codes_20270206: the door-codes function asks for one push per alert reason (kind door_code). Owner/admin inbox phones only.
// The lock-screen words carry no guest name, stay, date or code: only what to look at, and how many.
export const DOOR_CODE_REASONS = ['airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed', 'test_failed', 'code_clash',
  'battery_low', 'lock_unreachable', 'lock_back', // these three: the lock itself (owner, 24 Dec 16:32), one lock so n is 1
  'booking_missing'] as const; // door_code_missing_guard_20270206: a booking dropped off the calendar; its door code is kept until someone removes it
export type DoorCodeReason = (typeof DOOR_CODE_REASONS)[number];
export type DoorCodeEvent = { kind: 'door_code'; reason: DoorCodeReason; n: number; key: string };
export const DOOR_CODE_URL = './#home';
export const DOOR_CODE_TAG = 'door-code';

const KEY = /^[a-z_]{1,20}:[0-9a-f]{16}$/;

export function parseDoorCodeEvent(b: Record<string, unknown>): { ok: true; value: DoorCodeEvent } | { ok: false; reason: string } {
  if (typeof b.reason !== 'string' || !(DOOR_CODE_REASONS as readonly string[]).includes(b.reason)) return { ok: false, reason: 'bad_reason' };
  if (typeof b.n !== 'number' || !Number.isInteger(b.n) || b.n < 1 || b.n > 99) return { ok: false, reason: 'bad_n' };
  if (typeof b.key !== 'string' || !KEY.test(b.key) || !b.key.startsWith(`${b.reason}:`)) return { ok: false, reason: 'bad_key' };
  return { ok: true, value: { kind: 'door_code', reason: b.reason as DoorCodeReason, n: b.n, key: b.key } };
}

export function doorCodeBody(reason: DoorCodeReason, n: number): string {
  const many = n > 1;
  switch (reason) {
    case 'airbnb_no_code': return many ? `${n} Airbnb stays need a door code.` : 'An Airbnb stay needs a door code.';
    case 'not_sent_24h': return many ? `${n} door codes are not sent yet. Check-in is tomorrow.` : 'A door code is not sent yet. Check-in is tomorrow.';
    case 'not_sent_today': return many ? `${n} guests arrive today and their door codes are not sent yet.` : 'A guest arrives today and the door code is not sent yet.';
    case 'lock_failed': return many ? `${n} door codes did not reach the lock. Tap to check.` : 'A door code did not reach the lock. Tap to check.';
    case 'test_failed': return many ? `${n} door code tests: the lock has not reported them yet.` : 'Door code test: the lock has not reported the code yet.';
    // both kinds: the lock refused a code and a new one was picked, or the digits are already on the lock under another name (nothing was changed)
    case 'code_clash': return many ? `${n} door codes clash with codes on the lock. Check them before sending.` : 'A door code clashes with a code on the lock. Check it before sending.';
    case 'battery_low': return 'The door lock battery is low. A to-do to replace the batteries is open for the team.';
    case 'lock_unreachable': return 'The door lock cannot be reached for half an hour. Check the gateway and its power.';
    case 'lock_back': return 'The door lock is connected again.';
    case 'booking_missing': return many ? `${n} bookings dropped off the calendar. Their door codes are kept. Tap Remove if cancelled.`
      : 'A booking dropped off the calendar. Its door code is kept. Tap Remove if it was really cancelled.';
  }
}
