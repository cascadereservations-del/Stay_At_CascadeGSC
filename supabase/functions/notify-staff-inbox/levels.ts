// staff_alerts_20270207 (owner, 24 Dec 2026: "Build it as drawn"): which pushes of this function step aside while the staff-alerts job runs.
// Do now has them, with repeats: a guest who needs a person, the lock offline, a stay whose code is missing, unsent, gone or too short, and danger warnings.
// Only in the app now: answers already given, "the lock is connected again", the battery, codes that are days away, small wind signals.
// Everything else (a guest wrote, a name to check, the other door code reasons, brownouts, floods, volcano) is pushed as before.
import type { DoorCodeReason } from './door-code.ts';
import type { InboxEvent } from './inbox.ts';

const DOOR: readonly DoorCodeReason[] = ['airbnb_no_code', 'no_code_48h', 'no_code_24h', 'no_code_today', 'not_sent_24h', 'not_sent_today', 'lock_failed',
  'lock_code_missing', 'lock_code_ends_early', 'lock_unreachable', 'lock_back', 'battery_low'];

export function takenOver(e: InboxEvent): boolean {
  if (e.kind === 'handover' || e.kind === 'guest_answered' || e.kind === 'reply_twice') return true;
  if (e.kind === 'door_code') return DOOR.includes(e.reason);
  return e.kind === 'hazard' && (e.urgent || e.template === 'storm_warning');
}

/** Rain while the job runs: once a day, to the people who dry the linen and mop the floor (owner and admin see it on Today). */
export const RAIN_ROLES = ['cleaner', 'inspector', 'supplies'];
export const rainDayKey = (from: string): string => `rain-day:${from.slice(0, 10)}`;
