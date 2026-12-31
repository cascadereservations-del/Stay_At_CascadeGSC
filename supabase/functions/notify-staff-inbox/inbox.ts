// Lane XS (s82/s84): tell the owner and admin phones that a guest needs them, so the Inbox in the Staff app is not something they have to remember to open.
// Called only by messenger-concierge (service-role bearer) or by the database (cron secret). Everything it needs arrives through `InboxDeps`, so the
// order of events is unit-tested without a network.
//   1. read the phones that turned the Inbox push on (staff_push_inbox_recipients_v1: active owner/admin only). None: nothing is claimed, nothing is sent.
//   2. claim the event once (staff_push_claim_v1): `handover:<handoff_id>`, `guest_wrote:<psid>:<15-minute bucket>`, or `guide_name:<15-minute bucket>`. A second ask sends nothing.
//   3. Web Push to every phone. One retry for a transient answer (429, 5xx, no answer), none after that; a 404 or 410 deletes that subscription.
// The lock-screen text carries no guest name, contact, message text or amount, ever. Same four keys as the paid notice: title, body, url, tag.
import type { PushResult } from '../_shared/C_webpush.ts';
import { ALERT_PUSH, alertClaimKey, validGuestAt, type AlertKind } from '../_shared/cascade-core/reply-alert.ts';
import { DOOR_CODE_URL, doorCodeBody, type DoorCodeEvent, doorCodeTag, parseDoorCodeEvent } from './door-code.ts';
import { ALERT_THINGS, type AlertThing, PLAIN_CODES, THING_CODES, UNIT_ALERT_TAG, unitAlertBody, type UnitAlertCode, UNIT_IN_TAG, unitInBody, UNIT_CHECK_BODY, UNIT_ZONES_BODY, OFF_THINGS, type OffThing, UNIT_OFF_TAG, unitOffBody, UNIT_ZONES_TAG, UNIT_READY_BODY, UNIT_READY_TAG, UNIT_READY_URL, unitAwayBody, UNIT_OUT_TAG, UNIT_OUT_URL, unitFresh, unitOutBody, dayLabel, hazardBody, hazardKey, HOUSE_PROPERTY_ID, type HazardNoticeRow, isHazardNotice, isImportant, isQuietHour, manilaDate, NOTICE_TAG, NOTICE_URL, noticeBody, rainBody, rainKey, type NoticeEvent, type NoticeRow, parseNoticeEvent } from './notices.ts';
// XS2 (s84): the same function also tells every active staff phone (topic `notices`) about a scheduled brownout or water interruption (kind `notice`)
// and about rain during a brownout (kind `rain`); see notices.ts. The inbox kinds above are unchanged.

export type Sub = { id: string; endpoint: string; p256dh: string; auth: string };
export type InboxKind = 'handover' | 'guest_wrote';

export const INBOX_TITLE = 'Cascade Staff';
export const INBOX_BODY: Record<InboxKind, string> = {
  guest_wrote: 'A guest wrote on Messenger',
  handover: 'Cassy needs you on a guest chat',
};
export const INBOX_URL = './#inbox';
export const INBOX_TAG = 'inbox';
export const BUCKET_MS = 15 * 60_000;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const PSID = /^[A-Za-z0-9_.:-]{1,64}$/;

export type GuestEvent = { kind: InboxKind; psid: string; handoffId: string | null };
/** s104: an admin asked the cleaner who submitted a report for a new photo of the meter (sent by admin_request_meter_resend_v1 through the database). */
export type ResendEvent = { kind: 'meter_resend'; userId: string; readingId: string; stay: string | null };
/** D-471: a guest entered a name that needs a check (no match, or a match that hit a limit). Carries nothing from the request: no name, phone or code. */
export type GuideNameEvent = { kind: 'guide_name' };
export const GUIDE_NAME_BODY = 'A guest name in the guide needs a check. Tap to open.';
export const GUIDE_NAME_URL = './#home';
export const GUIDE_NAME_TAG = 'guide-name';
/** D-472: a person answered a waiting guest (guest_answered) or answered twice within ten minutes (reply_twice). guestAt = epoch ms of the guest's last message; it keys the claim, so one push per waiting message. */
export type AnswerEvent = { kind: AlertKind; psid: string; guestAt: number };
/** pricing_part_two: a booking earned an extra discount (waiting for a yes, or to send back). Carries the booking id only as the claim. */
export type DiscountEvent = { kind: 'discount'; bookingId: string };
export const DISCOUNT_BODY = 'A guest discount needs you. Tap to open.';
export const DISCOUNT_URL = './#pricing/confirm';
export const DISCOUNT_TAG = 'discount';
/** unit_out_push: unit_out = the guest has left (early: not sure yet); unit_check = the check-out time has passed; unit_away = the guest is out for a long time in the stay; unit_ready = check-in is near and the room is not marked ready; unit_zones = the check-out day has started and staff can see the zones; unit_off = something is still on after the check-out; unit_in = the sensors saw the guest check in; unit_alert = something in the unit did not do what it must. at = epoch seconds; it keys the claim. */
export type UnitOutEvent = { kind: 'unit_alert'; propertyId: string; at: number; code: UnitAlertCode; things: AlertThing[] } | { kind: 'unit_in'; propertyId: string; at: number } | { kind: 'unit_out'; propertyId: string; at: number; early: boolean } | { kind: 'unit_check'; propertyId: string; at: number } | { kind: 'unit_away'; propertyId: string; at: number } | { kind: 'unit_ready'; propertyId: string; at: number } | { kind: 'unit_zones'; propertyId: string; at: number } | { kind: 'unit_off'; propertyId: string; at: number; on: OffThing[]; unknown: OffThing[]; air: boolean };
export type InboxEvent = DiscountEvent | GuestEvent | NoticeEvent | ResendEvent | GuideNameEvent | AnswerEvent | DoorCodeEvent | UnitOutEvent;
export const RESEND_TAG = 'meter-resend';
/** The lock-screen sentence: plain, no amount, no guest name, no admin note. The stay date is the checkout day ("Thu 22 Oct"). */
export const resendBody = (stay: string | null): string => stay ? `New meter photo needed for the ${dayLabel(stay)} stay.` : 'New meter photo needed.';

/** Parses the request body; the reason is a short code, never an echo of the input. */
export function parseEvent(raw: unknown): { ok: true; value: InboxEvent } | { ok: false; reason: string } {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return { ok: false, reason: 'bad_request' };
  const b = raw as Record<string, unknown>;
  if (b.kind === 'notice' || b.kind === 'rain' || b.kind === 'hazard') return parseNoticeEvent(b);
  if (b.kind === 'door_code') return parseDoorCodeEvent(b); // door_codes_20270206: reason, count and batch key only
  if (b.kind === 'unit_in' || b.kind === 'unit_out' || b.kind === 'unit_check' || b.kind === 'unit_away' || b.kind === 'unit_ready' || b.kind === 'unit_zones' || b.kind === 'unit_off' || b.kind === 'unit_alert') {
    if (typeof b.property_id !== 'string' || b.property_id.toLowerCase() !== HOUSE_PROPERTY_ID) return { ok: false, reason: 'bad_property_id' };
    if (!Number.isSafeInteger(b.at)) return { ok: false, reason: 'bad_at' };
    const base = { propertyId: HOUSE_PROPERTY_ID, at: b.at as number };
    if (b.kind === 'unit_alert') {
      const named = THING_CODES.some((c) => c === b.code);
      if (!named && !PLAIN_CODES.some((c) => c === b.code)) return { ok: false, reason: 'bad_code' };
      const t = b.things;
      if (!Array.isArray(t) || new Set(t).size !== t.length || !t.every((k) => typeof k === 'string' && Object.hasOwn(ALERT_THINGS, k)) || named !== t.length > 0) return { ok: false, reason: 'bad_things' };
      return { ok: true, value: { kind: b.kind, ...base, code: b.code as UnitAlertCode, things: t as AlertThing[] } };
    }
    if (b.kind === 'unit_off') {
      const things = (v: unknown): v is OffThing[] => Array.isArray(v) && v.length <= 3 && new Set(v).size === v.length && v.every((k) => typeof k === 'string' && Object.hasOwn(OFF_THINGS, k));
      if (!things(b.on) || !things(b.unknown) || typeof b.air !== 'boolean' || !(b.on.length || b.unknown.length || b.air)) return { ok: false, reason: 'bad_things' };
      return { ok: true, value: { kind: b.kind, ...base, on: b.on, unknown: b.unknown, air: b.air } };
    }
    if (b.kind !== 'unit_out') return { ok: true, value: { kind: b.kind, ...base } };
    if (b.early !== undefined && typeof b.early !== 'boolean') return { ok: false, reason: 'bad_early' };
    return { ok: true, value: { kind: b.kind, ...base, early: b.early === true } };
  }
  if (b.kind === 'guide_name') return { ok: true, value: { kind: 'guide_name' } }; // extra fields are ignored, never carried (like the other kinds)
  if (b.kind === 'discount') return typeof b.booking_id === 'string' && UUID.test(b.booking_id) ? { ok: true, value: { kind: 'discount', bookingId: b.booking_id.toLowerCase() } } : { ok: false, reason: 'bad_booking_id' };
  if (b.kind === 'meter_resend') {
    if (typeof b.user_id !== 'string' || !UUID.test(b.user_id)) return { ok: false, reason: 'bad_user_id' };
    if (typeof b.reading_id !== 'string' || !UUID.test(b.reading_id)) return { ok: false, reason: 'bad_reading_id' };
    if (b.stay != null && (typeof b.stay !== 'string' || !/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(b.stay))) return { ok: false, reason: 'bad_stay' };
    return { ok: true, value: { kind: 'meter_resend', userId: b.user_id.toLowerCase(), readingId: b.reading_id.toLowerCase(), stay: typeof b.stay === 'string' ? b.stay : null } };
  }
  if (b.kind === 'guest_answered' || b.kind === 'reply_twice') {
    if (typeof b.psid !== 'string' || !PSID.test(b.psid)) return { ok: false, reason: 'bad_psid' };
    if (!validGuestAt(b.guest_at)) return { ok: false, reason: 'bad_guest_at' };
    return { ok: true, value: { kind: b.kind, psid: b.psid, guestAt: b.guest_at } }; // nothing else from the request is carried
  }
  if (b.kind !== 'handover' && b.kind !== 'guest_wrote') return { ok: false, reason: 'bad_kind' };
  if (typeof b.psid !== 'string' || !PSID.test(b.psid)) return { ok: false, reason: 'bad_psid' };
  const handoffId = typeof b.handoff_id === 'string' ? b.handoff_id : null;
  if (b.kind === 'handover' && (!handoffId || !UUID.test(handoffId))) return { ok: false, reason: 'bad_handoff_id' };
  return { ok: true, value: { kind: b.kind, psid: b.psid, handoffId: b.kind === 'handover' ? handoffId!.toLowerCase() : null } };
}

/** The claim key. A handover is one event per handoff; a guest writing is one per guest per 15 minutes; guide_name is one per 15 minutes for everyone. */
export function claimKey(e: InboxEvent, nowMs: number): string {
  if (e.kind === 'notice') return `notice:${e.noticeId}`;
  if (e.kind === 'rain') return rainKey(e.from);
  if (e.kind === 'hazard') return hazardKey(e.noticeId);
  if (e.kind === 'unit_out') return `unit_out:${e.propertyId}:${e.at}`; // one push per departure, early or not
  if (e.kind === 'unit_alert') return `unit_alert:${e.propertyId}:${e.code}:${e.at}`;
  if (e.kind === 'unit_in' || e.kind === 'unit_check' || e.kind === 'unit_away' || e.kind === 'unit_ready' || e.kind === 'unit_zones' || e.kind === 'unit_off') return `${e.kind}:${e.propertyId}:${e.at}`;
  if (e.kind === 'door_code') return `door_code:${e.key}`; // the door-codes function's batch key: one push per batch, ever
  if (e.kind === 'guide_name') return `guide_name:${Math.floor(nowMs / BUCKET_MS)}`; // one push per 15 minutes, any hour
  if (e.kind === 'discount') return `discount:${e.bookingId}`; // once a booking, however many lines it has
  if (e.kind === 'guest_answered' || e.kind === 'reply_twice') return alertClaimKey(e.kind, e.psid, e.guestAt);
  if (e.kind === 'meter_resend') return `meter_resend:${e.readingId}:${Math.floor(nowMs / BUCKET_MS)}`;
  return e.kind === 'handover' ? `handover:${e.handoffId}` : `guest_wrote:${e.psid}:${Math.floor(nowMs / BUCKET_MS)}`;
}

export type InboxDeps = {
  nowMs: () => number;
  recipients: () => Promise<Sub[] | null>; // null = the read failed
  /** XS2: phones holding the notices topic, for active staff of the property. null = the read failed. */
  noticeRecipients: (propertyId: string, zones?: boolean) => Promise<Sub[] | null>;
  /** s104: the phones of ONE staff member (the cleaner a resend request is for). null = the read failed. Optional so older callers still type-check. */
  userRecipients?: (userId: string) => Promise<Sub[] | null>;
  /** XS2: the notice row; undefined = no such notice; null = the read failed. */
  notice: (id: string) => Promise<NoticeRow | null | undefined>;
  /** The notice row a hazard push is for; undefined = no such notice; null = the read failed. Optional so older callers still type-check (absent = read failed). */
  hazardNotice?: (id: string) => Promise<HazardNoticeRow | null | undefined>;
  claim: (key: string) => Promise<boolean | null>; // null = the claim failed
  /** Give a claim back when no phone got the push. Optional so older callers still type-check. */
  unclaim?: (key: string) => Promise<void>;
  deleteSub: (id: string) => Promise<void>;
  touchSub: (id: string) => Promise<void>;
  /** null when the VAPID secrets are not set: nothing is sent. */
  push: ((s: Sub, m: { title: string; body: string; url: string; tag: string }) => Promise<PushResult>) | null;
  log: (msg: string) => void;
};

export type InboxOutcome = {
  ok: boolean; skipped?: string; reason?: string;
  push: { sent: number; gone: number; failed: number; subscriptions: number };
};
const none = { sent: 0, gone: 0, failed: 0, subscriptions: 0 };

/** The admin phones plus the staff phones, each phone once; staff only 06:00 to 20:00. A failed admin read stays a failure, a failed staff read still tells the admins. */
async function withStaff(d: InboxDeps, admins: Sub[] | null): Promise<Sub[] | null> {
  if (!admins || isQuietHour(d.nowMs())) return admins;
  const seen = new Set(admins.map((s) => s.id));
  return admins.concat((await d.noticeRecipients(HOUSE_PROPERTY_ID) ?? []).filter((s) => !seen.has(s.id)));
}

export async function runInbox(e: InboxEvent, d: InboxDeps): Promise<InboxOutcome> {
  if (!d.push) return { ok: true, skipped: 'push_not_configured', push: none };
  let subs: Sub[] | null, message: { title: string; body: string; url: string; tag: string };
  if (e.kind === 'notice' || e.kind === 'rain') {
    if (e.kind === 'notice') {
      const n = await d.notice(e.noticeId);
      if (n === null) return { ok: false, reason: 'rpc_failed', push: none };
      if (n === undefined) return { ok: true, skipped: 'not_found', push: none };
      if (!isImportant(n, d.nowMs())) return { ok: true, skipped: 'not_important', push: none };
      subs = await d.noticeRecipients(n.property_id);
      message = { title: INBOX_TITLE, body: noticeBody(e, n), url: NOTICE_URL, tag: NOTICE_TAG };
    } else {
      // rain within 3 hours at the house: always told; the sentence mentions the brownout when the caller named one that is still real
      if (e.from.slice(0, 10) < manilaDate(d.nowMs())) return { ok: true, skipped: 'not_important', push: none };
      let brownout = false;
      if (e.brownoutNoticeId) {
        const n = await d.notice(e.brownoutNoticeId); // a failed read only drops the brownout mention; the rain is still told
        brownout = n != null && n.notice_type === 'brownout' && isImportant(n, d.nowMs());
      }
      subs = await d.noticeRecipients(HOUSE_PROPERTY_ID);
      message = { title: INBOX_TITLE, body: rainBody(e, brownout, d.nowMs()), url: NOTICE_URL, tag: NOTICE_TAG };
    }
  } else if (e.kind === 'hazard') {
    // Only a notice hazard-ingest wrote. An urgent hazard pushes at any hour; the rest wait for 06:00 and are not claimed, so a later ask can still send them.
    const n = d.hazardNotice ? await d.hazardNotice(e.noticeId) : null;
    if (n === null) return { ok: false, reason: 'rpc_failed', push: none };
    if (n === undefined) return { ok: true, skipped: 'not_found', push: none };
    if (!isHazardNotice(n, d.nowMs())) return { ok: true, skipped: 'not_important', push: none };
    if (!e.urgent && isQuietHour(d.nowMs())) return { ok: true, skipped: 'quiet_hours', push: none };
    subs = await d.noticeRecipients(n.property_id);
    message = { title: INBOX_TITLE, body: hazardBody(e.template, e.signal), url: NOTICE_URL, tag: NOTICE_TAG };
  } else if (e.kind === 'unit_in') {
    // Lloyd 2026-12-29: everyone is told that the guest is in. Owner and admin at any hour, staff phones 06:00 to 20:00. A failed staff read still tells the admins.
    if (!unitFresh(e.at, d.nowMs(), 12)) return { ok: true, skipped: 'not_important', push: none };
    subs = await withStaff(d, await d.recipients());
    message = { title: INBOX_TITLE, body: unitInBody(e.at), url: UNIT_READY_URL, tag: UNIT_IN_TAG };
  } else if (e.kind === 'unit_alert') {
    // Owner and admin act on it in the app; the stove and a missing Ready mark are for the staff phones too. 06:00 to 20:00 (a room that does not cool, or a stove with nobody near: at any hour, at night to owner and admin only), and never older than 2 hours: after that the lead chat reads it in the check.
    if (!unitFresh(e.at, d.nowMs(), 2)) return { ok: true, skipped: 'not_important', push: none };
    if (e.code !== 'air_warm' && e.code !== 'stove' && isQuietHour(d.nowMs())) return { ok: true, skipped: 'quiet_hours', push: none };
    subs = await d.recipients();
    if (e.code === 'stove' || e.code === 'no_ready') subs = await withStaff(d, subs);
    message = { title: INBOX_TITLE, body: unitAlertBody(e), url: UNIT_OUT_URL, tag: `${UNIT_ALERT_TAG}-${e.code}` };
  } else if (e.kind === 'unit_out' || e.kind === 'unit_check' || e.kind === 'unit_away' || e.kind === 'unit_ready' || e.kind === 'unit_zones' || e.kind === 'unit_off') {
    // not claimed when stale or quiet: nothing was sent
    if (!unitFresh(e.at, d.nowMs(), { unit_out: 12, unit_check: 1, unit_away: 24, unit_ready: 1, unit_zones: 1, unit_off: 12 }[e.kind])) return { ok: true, skipped: 'not_important', push: none };
    if (isQuietHour(d.nowMs())) return { ok: true, skipped: 'quiet_hours', push: none };
    subs = await d.noticeRecipients(e.propertyId, e.kind === 'unit_zones'); // zones: only the people who can see them
    message = e.kind === 'unit_ready' ? { title: INBOX_TITLE, body: UNIT_READY_BODY, url: UNIT_READY_URL, tag: UNIT_READY_TAG }
      : e.kind === 'unit_zones' ? { title: INBOX_TITLE, body: UNIT_ZONES_BODY, url: UNIT_READY_URL, tag: UNIT_ZONES_TAG }
      : e.kind === 'unit_off' ? { title: INBOX_TITLE, body: unitOffBody(e, d.nowMs()), url: UNIT_OUT_URL, tag: UNIT_OFF_TAG }
      : { title: INBOX_TITLE, body: e.kind === 'unit_out' ? unitOutBody(e.at, e.early) : e.kind === 'unit_away' ? unitAwayBody(e.at) : UNIT_CHECK_BODY, url: UNIT_OUT_URL, tag: UNIT_OUT_TAG };
  } else if (e.kind === 'door_code') {
    subs = await withStaff(d, await d.recipients()); // the inbox topic phones: active owner/admin. Lloyd 2026-12-27: staff phones too, 06:00 to 20:00 only.
    message = { title: INBOX_TITLE, body: doorCodeBody(e.reason, e.n, e.lockWrites === true), url: DOOR_CODE_URL, tag: doorCodeTag(e.reason) }; // critical reasons: their own tag
  } else if (e.kind === 'guide_name') {
    subs = await d.recipients(); // the inbox topic phones: active owner/admin
    message = { title: INBOX_TITLE, body: GUIDE_NAME_BODY, url: GUIDE_NAME_URL, tag: GUIDE_NAME_TAG };
  } else if (e.kind === 'discount') {
    subs = await d.recipients(); // active owner/admin
    message = { title: INBOX_TITLE, body: DISCOUNT_BODY, url: DISCOUNT_URL, tag: DISCOUNT_TAG };
  } else if (e.kind === 'meter_resend') {
    subs = d.userRecipients ? await d.userRecipients(e.userId) : null;
    message = { title: INBOX_TITLE, body: resendBody(e.stay), url: NOTICE_URL, tag: RESEND_TAG };
  } else if (e.kind === 'guest_answered' || e.kind === 'reply_twice') {
    subs = await d.recipients(); // D-472: the inbox phones, with the lock-screen words from reply-alert.ts
    message = { title: ALERT_PUSH[e.kind].title, body: ALERT_PUSH[e.kind].body, url: INBOX_URL, tag: INBOX_TAG };
  } else {
    subs = await d.recipients();
    message = { title: INBOX_TITLE, body: INBOX_BODY[e.kind], url: INBOX_URL, tag: INBOX_TAG };
  }
  if (subs === null) return { ok: false, reason: 'rpc_failed', push: none };
  if (!subs.length) return { ok: true, skipped: 'no_recipients', push: none };
  const key = claimKey(e, d.nowMs());
  const claimed = await d.claim(key);
  if (claimed === null) return { ok: false, reason: 'rpc_failed', push: none };
  if (!claimed) return { ok: true, skipped: 'already_sent', push: { ...none, subscriptions: subs.length } };

  const push = { ...none, subscriptions: subs.length };
  for (const s of subs) {
    try {
      let r = await d.push(s, message);
      if (!r.ok && r.transient) r = await d.push(s, message); // one retry, never more
      if (r.ok) { push.sent++; await d.touchSub(s.id); }
      else if (r.gone) { push.gone++; await d.deleteSub(s.id); }
      else push.failed++;
    } catch (err) {
      push.failed++;
      d.log(`inbox push: a send threw (${String((err as Error)?.message ?? err).slice(0, 80)})`);
    }
  }
  // Audit B4 A8: no phone got it, so it is not told. The claim goes back and a second ask can send it. One phone is enough to keep it.
  if (!push.sent && push.failed) {
    d.log(`inbox push: 0 sent, ${push.failed} failed`);
    await d.unclaim?.(key);
    return { ok: false, reason: 'push_failed', push };
  }
  return { ok: true, push };
}

export const CORS_H = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, x-client-info, content-type, x-cascade-cron-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const reply = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status, headers: { ...CORS_H, 'Content-Type': 'application/json' } });

/** The whole request: preflight, method, caller (cron secret or the service-role bearer, both constant-time), body, then runInbox. */
export async function handle(
  req: Request,
  o: { authorized: (req: Request) => boolean; deps: InboxDeps },
): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_H });
  if (req.method !== 'POST') return reply({ ok: false, reason: 'method_not_allowed' }, 405);
  if (!o.authorized(req)) return reply({ ok: false, reason: 'unauthorized' }, 401);
  const parsed = parseEvent(await req.json().catch(() => null));
  if (!parsed.ok) return reply({ ok: false, reason: parsed.reason }, 400);
  const out = await runInbox(parsed.value, o.deps);
  return reply(out, out.ok ? 200 : 502);
}
