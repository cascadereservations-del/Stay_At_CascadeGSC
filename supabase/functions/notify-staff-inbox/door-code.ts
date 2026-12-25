// door_codes_20270206: the door-codes function asks for one push per alert reason (kind door_code). Owner/admin inbox phones only.
// The lock-screen words carry no guest name, stay, date or code: only what to look at, and how many.
export const DOOR_CODE_REASONS = ['airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed', 'test_failed', 'code_clash',
  'battery_low', 'lock_unreachable', 'lock_back', // these three: the lock itself (owner, 24 Dec 16:32), one lock so n is 1
  // door_code_safeguards_20270206 (owner 25 Dec: nothing leaves without an admin): a booking missing or cancelled (code kept until Keep or Remove), a change
  // held (Apply or Keep), a later check-out not on the lock yet, no code yet (48 h, 24 h, arrival day), a code the pass skipped for an error
  'booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h', 'no_code_today', 'tick_error',
  // the owner's pick 1 (25 Dec 06:15 "Build with both picks"; 08:17 the 6-hour rule): a code used in the hour before check-out is kept up to six hours and
  // ends by itself when the guest is checked out, the room is ready or the next guest is in (Remove code in the app ends it now); said once, no repeat
  'checkout_recent_use',
  // review fix: a code used in the hour before check-out with the next guest arriving within the hour (no hold possible; it ended on time)
  'checkout_tight',
  // door_lock_codes_20270206 (owner 25 Dec: "What's in the lock is superior than any list"): from the lock's own passcode list, once then daily while true:
  // a stay's lock code with no end date, a code that still opens after check-out (and after the 6-hour hold), the lock and the app not agreeing for a stay
  // (two candidates, a past stay's leftover typed, or other digits than the ones sent), an old guest code left on the lock
  'lock_code_no_end', 'lock_code_still_open', 'lock_code_unclear', 'lock_code_leftover',
  // review fix: a guest staying or arriving within 24 hours whose code is no longer on the lock, or whose code ends on the lock before check-out
  'lock_code_missing', 'lock_code_ends_early'] as const;
export type DoorCodeReason = (typeof DOOR_CODE_REASONS)[number];
/** lockWrites: the door-codes job said lock writes are on (it moves a held end on the lock); absent = off or an older job, so the words promise nothing
 *  about the lock (review fix: with lock writes off the lock still ends the code at check-out). */
export type DoorCodeEvent = { kind: 'door_code'; reason: DoorCodeReason; n: number; key: string; lockWrites?: true };
export const DOOR_CODE_URL = './#home';
export const DOOR_CODE_TAG = 'door-code';
/** Reasons a person must act on soon (a guest could be locked out or let in wrongly): each has its own push tag, so a later alert of another reason never
 *  replaces it on the phone (one tag per reason; the same reason again replaces itself, its daily repeat included). The rest share 'door-code'. */
export const DOOR_CODE_CRITICAL: readonly DoorCodeReason[] = ['booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_today', 'lock_failed', 'lock_unreachable',
  'tick_error', 'checkout_recent_use', 'checkout_tight', 'lock_code_still_open', 'lock_code_missing', 'lock_code_ends_early'];
export function doorCodeTag(reason: DoorCodeReason): string {
  return DOOR_CODE_CRITICAL.includes(reason) ? `door-urgent-${reason.replace(/_/g, '-')}` : DOOR_CODE_TAG;
}

const KEY = /^[a-z0-9_]{1,20}:[0-9a-f]{16}$/; // reasons may carry digits (no_code_48h)

export function parseDoorCodeEvent(b: Record<string, unknown>): { ok: true; value: DoorCodeEvent } | { ok: false; reason: string } {
  if (typeof b.reason !== 'string' || !(DOOR_CODE_REASONS as readonly string[]).includes(b.reason)) return { ok: false, reason: 'bad_reason' };
  if (typeof b.n !== 'number' || !Number.isInteger(b.n) || b.n < 1 || b.n > 99) return { ok: false, reason: 'bad_n' };
  if (typeof b.key !== 'string' || !KEY.test(b.key) || !b.key.startsWith(`${b.reason}:`)) return { ok: false, reason: 'bad_key' };
  return { ok: true, value: { kind: 'door_code', reason: b.reason as DoorCodeReason, n: b.n, key: b.key, ...(b.lock_writes === true ? { lockWrites: true as const } : {}) } };
}

export function doorCodeBody(reason: DoorCodeReason, n: number, lockWrites = false): string {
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
    case 'booking_missing': return many ? `${n} bookings are missing or cancelled. Their door codes are kept: Keep or Remove.`
      : 'A booking is missing or cancelled. Its door code is kept: tap Keep or Remove.';
    case 'window_hold': return many ? `${n} bookings changed during a stay. The door codes are unchanged: Apply or Keep.`
      : 'A booking changed during the stay. The door code is unchanged: Apply or Keep.';
    case 'late_not_on_lock': return many ? `${n} late check-outs are not on the lock yet. Extend them in the TTLock app.`
      : 'A late check-out is not on the lock yet. The code still ends at the old time.';
    // the reminders count only a code that is on the lock (pick 2 makes Airbnb codes that wait for the lock while lock writes are off)
    case 'no_code_48h': return many ? `${n} guests arrive in 2 days without a door code on the lock.` : 'A guest arrives in 2 days without a door code on the lock.';
    case 'no_code_24h': return many ? `${n} guests arrive tomorrow without a door code on the lock.` : 'A guest arrives tomorrow without a door code on the lock.';
    case 'no_code_today': return many ? `${n} guests arrive today without a door code on the lock.` : 'A guest arrives today without a door code on the lock.';
    // under 100 characters for the lock screen: the Remove code button is on the card the push opens. With lock writes off the job never moves the end on
    // the lock (it still ends the code at check-out), so those words promise only the app's hold and say to extend it in TTLock if needed (review fix)
    case 'checkout_recent_use': return !lockWrites
      ? (many ? `${n} door codes used before check-out: held in the app up to six hours. Extend in TTLock if needed.`
        : 'Door code used before check-out: held in the app up to six hours. Extend in TTLock if needed.')
      : many ? `${n} door codes used before check-out: kept up to six hours, until checked out, ready or next guest.`
      : 'Door code used before check-out: kept up to six hours, until checked out, room ready or next guest.';
    case 'checkout_tight': return many ? `${n} door codes were used just before check-out, with the next guests right after. They ended on time.`
      : 'A door code was used just before check-out, with the next guest right after. It ended on time.';
    case 'tick_error': return many ? `${n} door codes could not be checked. Tap to look.` : 'A door code could not be checked. Tap to look.';
    case 'lock_code_no_end': return many ? `${n} door codes on the lock have no end date. They open after check-out too.`
      : 'A door code on the lock has no end date. It opens after check-out too.';
    case 'lock_code_still_open': return many ? `${n} guests checked out and their door codes still open the door. Delete them in TTLock.`
      : 'A guest checked out and the door code still opens the door. Delete it in TTLock.';
    case 'lock_code_unclear': return many ? `${n} door codes need you: the lock and the app don't agree. Tap to check.`
      : "A door code needs you: the lock and the app don't agree. Tap to check.";
    case 'lock_code_leftover': return many ? `${n} old guest codes are still on the lock. Delete them in TTLock.` : 'An old guest code is still on the lock. Delete it in TTLock.';
    case 'lock_code_missing': return many ? `${n} guests' door codes are no longer on the lock. Tap to check.` : "A guest's door code is no longer on the lock. Tap to check.";
    case 'lock_code_ends_early': return many ? `${n} guests' door codes end on the lock before check-out. Fix them in TTLock.`
      : "A guest's door code ends on the lock before check-out. Fix it in TTLock.";
  }
}
