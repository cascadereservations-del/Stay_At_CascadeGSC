// door_codes_20270206: the door-codes function asks for one push per alert reason (kind door_code). Owner/admin inbox phones only.
// The lock alerts carry no guest name, stay, date or code: only what to look at, and how many.
// door_code_notices_20270206 (owner, 24 Dec 2026: "notify marifel & admin about the code updates as well as whenever there booking or guest that have no
// door codes"): two stay notices also name each stay by the guest's first name and its dates, never a code or any other number:
//   airbnb_no_code  any stay arriving in the next 7 days with no door code (the name is kept for the readers already live; Airbnb or direct)
//   code_update     a door code set, changed or removed for a stay
// Their own tag (door-code-update) keeps a code update from replacing a no-code reminder on the lock screen.
export const DOOR_CODE_REASONS = ['airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed', 'test_failed', 'code_clash',
  'battery_low', 'lock_unreachable', 'lock_back', 'code_update'] as const; // battery_low, lock_unreachable, lock_back: the lock itself (owner, 24 Dec 16:32)
export type DoorCodeReason = (typeof DOOR_CODE_REASONS)[number];
/** One stay in a stay notice: first name (letters only), check-in and check-out (YYYY-MM-DD), what happened (code_update only). */
export type DoorCodeStay = { first: string | null; from: string | null; to: string | null; what: DoorCodeWhat | null };
export type DoorCodeWhat = 'set' | 'changed' | 'removed' | 'cancelled';
export type DoorCodeEvent = { kind: 'door_code'; reason: DoorCodeReason; n: number; key: string; stays?: DoorCodeStay[] };
export const DOOR_CODE_URL = './#home';
export const DOOR_CODE_TAG = 'door-code';
export const DOOR_CODE_UPDATE_TAG = 'door-code-update';
export const doorCodeTag = (reason: DoorCodeReason): string => reason === 'code_update' ? DOOR_CODE_UPDATE_TAG : DOOR_CODE_TAG;

const KEY = /^[a-z_]{1,20}:[0-9a-f]{16}$/;
const NAME = /^[\p{L}][\p{L}'.-]{0,19}$/u;  // no digit can pass
const DAY = /^(\d{4})-(\d{2})-(\d{2})$/;
const WHATS: readonly string[] = ['set', 'changed', 'removed', 'cancelled'];
const STAY_REASONS: readonly string[] = ['airbnb_no_code', 'code_update'];
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** A stay line from the request: each part kept only when well formed (anything else is dropped, never echoed). Null when nothing usable is left. */
function parseStay(x: unknown): DoorCodeStay | null {
  if (!x || typeof x !== 'object' || Array.isArray(x)) return null;
  const o = x as Record<string, unknown>;
  const day = (v: unknown) => typeof v === 'string' && DAY.test(v) && !Number.isNaN(Date.parse(`${v}T00:00:00Z`)) ? v : null;
  const s: DoorCodeStay = {
    first: typeof o.first === 'string' && NAME.test(o.first) ? o.first : null,
    from: day(o.from), to: day(o.to),
    what: typeof o.what === 'string' && WHATS.includes(o.what) ? o.what as DoorCodeWhat : null,
  };
  return s.first || s.from || s.what ? s : null;
}

export function parseDoorCodeEvent(b: Record<string, unknown>): { ok: true; value: DoorCodeEvent } | { ok: false; reason: string } {
  if (typeof b.reason !== 'string' || !(DOOR_CODE_REASONS as readonly string[]).includes(b.reason)) return { ok: false, reason: 'bad_reason' };
  if (typeof b.n !== 'number' || !Number.isInteger(b.n) || b.n < 1 || b.n > 99) return { ok: false, reason: 'bad_n' };
  if (typeof b.key !== 'string' || !KEY.test(b.key) || !b.key.startsWith(`${b.reason}:`)) return { ok: false, reason: 'bad_key' };
  const value: DoorCodeEvent = { kind: 'door_code', reason: b.reason as DoorCodeReason, n: b.n, key: b.key };
  if (STAY_REASONS.includes(b.reason) && Array.isArray(b.stays)) {
    const stays = b.stays.slice(0, 20).map(parseStay).filter((s): s is DoorCodeStay => s !== null);
    if (stays.length) value.stays = stays;
  }
  return { ok: true, value };
}

/** "26 to 27 Dec", "29 Dec to 8 Jan", "26 Dec"; '' without dates. Day numbers and month names only: never a year, never another number. */
export function stayDates(from: string | null, to: string | null): string {
  const p = (v: string | null) => { const m = v ? DAY.exec(v) : null; return m ? { d: Number(m[3]), mo: MONTHS[Number(m[2]) - 1] } : null; };
  const a = p(from), b = p(to);
  if (!a || !a.mo) return '';
  if (!b || !b.mo) return `${a.d} ${a.mo}`;
  return a.mo === b.mo ? `${a.d} to ${b.d} ${b.mo}` : `${a.d} ${a.mo} to ${b.d} ${b.mo}`;
}
const who = (s: DoorCodeStay) => s.first ?? 'a guest';
const whoDates = (s: DoorCodeStay, sep: string) => { const d = stayDates(s.from, s.to); return d ? `${who(s)}${sep}${d}` : who(s); };
const UPDATE_ONE: Record<DoorCodeWhat, (s: DoorCodeStay) => string> = {
  set: (s) => `Door code set for ${whoDates(s, ', ')}.`,
  changed: (s) => `Door code changed for ${whoDates(s, ', ')}.`,
  removed: (s) => `Door code removed at check-out for ${whoDates(s, ', ')}.`,
  cancelled: (s) => `Door code removed for ${whoDates(s, ', ')}: booking cancelled.`,
};
const UPDATE_WORD: Record<DoorCodeWhat, string> = { set: 'set', changed: 'changed', removed: 'removed at check-out', cancelled: 'removed (cancelled)' };
/** The first three stays, then "and N more" (N counts every stay in the batch, also those the request did not describe). */
function list(stays: DoorCodeStay[], n: number, one: (s: DoorCodeStay) => string): string {
  const shown = stays.slice(0, 3).map(one).join('; ');
  const more = Math.max(n, stays.length) - Math.min(stays.length, 3);
  return more > 0 ? `${shown}; and ${more} more` : shown;
}

export function doorCodeBody(reason: DoorCodeReason, n: number, stays?: DoorCodeStay[]): string {
  const many = n > 1, s = stays ?? [];
  switch (reason) {
    case 'airbnb_no_code':
      if (!s.length) return many ? `${n} stays in the next 7 days need a door code.` : 'A stay in the next 7 days needs a door code.';
      return !many && s.length === 1 ? `Door code needed for ${whoDates(s[0], ', ')}.` : `${Math.max(n, s.length)} stays need a door code: ${list(s, n, (x) => whoDates(x, ' '))}.`;
    case 'code_update':
      if (!s.length) return many ? `${n} door codes were set, changed or removed. Tap to see.` : 'A door code was set, changed or removed. Tap to see.';
      if (!many && s.length === 1 && s[0].what) return UPDATE_ONE[s[0].what](s[0]);
      return `${Math.max(n, s.length)} door code updates: ${list(s, n, (x) => `${x.what ? UPDATE_WORD[x.what] : 'updated'} for ${whoDates(x, ' ')}`)}.`;
    case 'not_sent_24h': return many ? `${n} door codes are not sent yet. Check-in is tomorrow.` : 'A door code is not sent yet. Check-in is tomorrow.';
    case 'not_sent_today': return many ? `${n} guests arrive today and their door codes are not sent yet.` : 'A guest arrives today and the door code is not sent yet.';
    case 'lock_failed': return many ? `${n} door codes did not reach the lock. Tap to check.` : 'A door code did not reach the lock. Tap to check.';
    case 'test_failed': return many ? `${n} door code tests: the lock has not reported them yet.` : 'Door code test: the lock has not reported the code yet.';
    // both kinds: the lock refused a code and a new one was picked, or the digits are already on the lock under another name (nothing was changed)
    case 'code_clash': return many ? `${n} door codes clash with codes on the lock. Check them before sending.` : 'A door code clashes with a code on the lock. Check it before sending.';
    case 'battery_low': return 'The door lock battery is low. A to-do to replace the batteries is open for the team.';
    case 'lock_unreachable': return 'The door lock cannot be reached for half an hour. Check the gateway and its power.';
    case 'lock_back': return 'The door lock is connected again.';
  }
}
