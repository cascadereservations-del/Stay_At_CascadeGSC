// Lane XS2 (s84): the notice kinds of notify-staff-inbox. Pure: no clock, no network (callers pass nowMs).
//   notice          a scheduled brownout or water interruption was added (any source: socoteco, gscwd, manual, system). Sent once per notice.
//   rain            rain is likely at the house within the next 3 hours (Lloyd 2026-10-14: whenever, brownout or not; during a brownout the sentence says so).
//                   One claim per rain episode: rain:<Manila date>:<hour the window starts>. rain-alert keeps it to one push per 3 hours.
//   hazard          a serious hazard notice that hazard-ingest wrote (type note, source system). Sent once per notice. Pushes 06:00-20:00 Manila only, unless the caller says urgent
//                   (tsunami, quake M6+, wind signal 3+). The lock-screen text is one fixed sentence: no place, no value, no notice text.
// Only today or later counts, never a past notice. The lock-screen text is plain: the day, the hours, nothing else (no money, no guest data, no free text).
export const NOTICE_URL = './#calendar/notices'; // the Notices tab of the Calendar screen in the Staff shell
export const NOTICE_TAG = 'notices';
export type NoticeKind = 'notice' | 'rain' | 'hazard';
export const HOUSE_PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
export type NoticeEvent =
  | { kind: 'notice'; noticeId: string }
  | { kind: 'hazard'; noticeId: string; urgent: boolean; template: HazardTemplate | null; signal: number | null }
  | { kind: 'rain'; from: string; peakPct: number; brownoutNoticeId: string | null }; // from = "YYYY-MM-DDTHH:MM", Manila local time

export type NoticeRow = {
  id: string; property_id: string; notice_type: string; effective_date: string; effective_time: string | null;
  duration_hours: number | string | null; is_active: boolean;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/** The notice row a hazard push reads (a separate read from NoticeRow, so the brownout and water read is unchanged). */
export type HazardNoticeRow = { id: string; property_id: string; notice_type: string; source: string | null; is_active: boolean; expires_at: string | null };

export function parseNoticeEvent(b: Record<string, unknown>): { ok: true; value: NoticeEvent } | { ok: false; reason: string } {
  if (b.kind === 'hazard') {
    if (typeof b.notice_id !== 'string' || !UUID.test(b.notice_id)) return { ok: false, reason: 'bad_notice_id' };
    if (typeof b.urgent !== 'boolean') return { ok: false, reason: 'bad_urgent' };
    const template = HAZARD_TEMPLATES.find((t) => t === b.template) ?? null; // unknown or absent: the generic sentence
    const signal = Number.isInteger(b.signal) && (b.signal as number) >= 1 && (b.signal as number) <= 5 ? (b.signal as number) : null;
    return { ok: true, value: { kind: 'hazard', noticeId: b.notice_id.toLowerCase(), urgent: b.urgent, template, signal } };
  }
  if (b.kind === 'notice') {
    if (typeof b.notice_id !== 'string' || !UUID.test(b.notice_id)) return { ok: false, reason: 'bad_notice_id' };
    return { ok: true, value: { kind: 'notice', noticeId: b.notice_id.toLowerCase() } };
  }
  const peak = Number(b.peak_pct);
  if (typeof b.peak_pct === 'boolean' || b.peak_pct === null || !Number.isInteger(peak) || peak < 0 || peak > 100) return { ok: false, reason: 'bad_peak_pct' };
  if (typeof b.from !== 'string' || !/^\d{4}-\d{2}-\d{2}T([01]\d|2[0-3]):[0-5]\d/.test(b.from)) return { ok: false, reason: 'bad_from' };
  const bn = b.brownout_notice_id;
  if (bn != null && (typeof bn !== 'string' || !UUID.test(bn))) return { ok: false, reason: 'bad_notice_id' };
  return { ok: true, value: { kind: 'rain', from: b.from.slice(0, 16), peakPct: peak, brownoutNoticeId: typeof bn === 'string' ? bn.toLowerCase() : null } };
}

/** One claim per rain episode: the Manila date and the hour the rain window starts. */
export const rainKey = (from: string): string => `rain:${from.slice(0, 10)}:${from.slice(11, 13)}`;

/** One claim per hazard notice. */
export const hazardKey = (noticeId: string): string => `hazard:${noticeId}`;

export const HAZARD_BODY = 'A serious hazard was reported. Open the app to read it.';
/** The template ids hazard-ingest sends (hazard-ingest/templates.ts). A closed map: no free text reaches the lock screen. */
export const HAZARD_TEMPLATES = ['storm_warning', 'tsunami_warning', 'quake_strong', 'flood_red', 'volcano_raised'] as const;
export type HazardTemplate = (typeof HAZARD_TEMPLATES)[number];
export function hazardBody(template: HazardTemplate | null, signal: number | null): string {
  switch (template) {
    case 'storm_warning': return signal ? `Wind Signal ${signal} for General Santos.` : 'Wind signal for General Santos.';
    case 'quake_strong': return 'Strong earthquake reported near the Philippines.';
    case 'tsunami_warning': return 'Tsunami alert reported. Open the app now.'; // not "warning": the source can be GDACS
    case 'flood_red': return 'Red rainfall warning for the area.';
    case 'volcano_raised': return 'Volcano alert level 3 or higher.';
    default: return HAZARD_BODY;
  }
}
/** Staff pushes run 06:00 to 20:00 Manila (D-483 Q9). */
export const isQuietHour = (nowMs: number): boolean => { const h = new Date(nowMs + 8 * 3_600_000).getUTCHours(); return h < 6 || h >= 20; };

/** Only a notice that hazard-ingest wrote: type note, source system, still active, not past its end. */
export function isHazardNotice(n: HazardNoticeRow, nowMs: number): boolean {
  return n.notice_type === 'note' && n.source === 'system' && n.is_active === true && n.expires_at !== null && Date.parse(n.expires_at) > nowMs;
}

export const manilaDate = (nowMs: number): string => new Date(nowMs + 8 * 3_600_000).toISOString().slice(0, 10);

/** A brownout or a water notice, still active, dated today (Manila) or later. */
export function isImportant(n: NoticeRow, nowMs: number): boolean {
  return (n.notice_type === 'brownout' || n.notice_type === 'water') && n.is_active === true && /^\d{4}-\d{2}-\d{2}$/.test(n.effective_date) && n.effective_date >= manilaDate(nowMs);
}

const DOW = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** "2026-10-16" -> "Thu 16 Oct". */
export function dayLabel(iso: string): string {
  const [y, m, d] = iso.split('-').map(Number);
  return `${DOW[new Date(Date.UTC(y, m - 1, d)).getUTCDay()]} ${d} ${MON[m - 1]}`;
}
const clock = (min: number): { h: number; m: string; ap: string } => {
  const x = ((min % 1440) + 1440) % 1440, h = Math.floor(x / 60);
  return { h: h % 12 === 0 ? 12 : h % 12, m: String(x % 60).padStart(2, '0'), ap: h >= 12 ? 'pm' : 'am' };
};
/** "13:00:00" + 3 hours -> "1:00 to 4:00 pm"; across noon "11:00 am to 2:00 pm"; no hours -> "". */
export function hoursLabel(time: string | null, hours: number | string | null): string {
  const mm = /^(\d{1,2}):(\d{2})/.exec(String(time ?? ''));
  if (!mm) return '';
  const start = Number(mm[1]) * 60 + Number(mm[2]);
  const a = clock(start), len = Number(hours);
  if (!Number.isFinite(len) || len <= 0) return `from ${a.h}:${a.m} ${a.ap}`;
  const b = clock(start + Math.round(len * 60));
  return a.ap === b.ap ? `${a.h}:${a.m} to ${b.h}:${b.m} ${b.ap}` : `${a.h}:${a.m} ${a.ap} to ${b.h}:${b.m} ${b.ap}`;
}

// unit_out, unit_check and unit_away: departure, check-out reminder and a long absence in the stay (public.unit_out_push_trg). No name, ever.
export const UNIT_OUT_URL = './#unit';
export const UNIT_OUT_TAG = 'unit-out';
/** Only an event of the last `hours` (5 minutes of clock drift ahead). A departure gets 12: the unit may report it much later than the door time. */
export const unitFresh = (atSec: number, nowMs: number, hours: number): boolean => atSec * 1000 >= nowMs - hours * 3_600_000 && atSec * 1000 <= nowMs + 5 * 60_000;
export const UNIT_CHECK_BODY = 'Check-out time has passed. Please check, then tap Guest has left.';
// unit_ready: two hours before check-in and again at check-in (public.unit_ready_push_v1). It opens Today, where the button is.
export const UNIT_READY_BODY = 'The room is not marked ready for the next guest. If it is ready, please mark it in the app.';
export const UNIT_READY_URL = './#home';
export const UNIT_READY_TAG = 'unit-ready';
// unit_zones: 6 am on the check-out day, when the zone plan shows on Today (public.unit_ready_push_v1). The guest is still inside.
export const UNIT_ZONES_BODY = 'Check-out is today. You can now see the zones in the app. Do not go in until the guest has left.';
export const UNIT_ZONES_TAG = 'unit-zones';
// unit_off: something is still on after the check-out (public.unit_off_due_v1). It opens the Unit page, which names each device.
export const UNIT_OFF_TAG = 'unit-off';
export const OFF_THINGS = { tv: 'TV', lamp: 'floor lamp', stove: 'stove' } as const;
export type OffThing = keyof typeof OFF_THINGS;
/** on = still on, unknown = no signal, air = the room is still cool. An alert older than 2 hours (sent in the morning) says "since". */
export function unitOffBody(e: { at: number; on: OffThing[]; unknown: OffThing[]; air: boolean }, nowMs: number): string {
  const when = nowMs - e.at * 1000 > 2 * 3_600_000 ? 'since check-out' : 'after check-out';
  const names = (e.on.length ? e.on : e.unknown).map((k) => `the ${OFF_THINGS[k]}`);
  const what = names.length > 2 ? `${names.length} things` : names.join(' and ');
  if (e.on.length) return `${what[0].toUpperCase()}${what.slice(1)} ${e.on.length > 1 ? 'are' : 'is'} still on ${when}. Please switch ${e.on.length > 1 ? 'them' : 'it'} off.${e.air ? ' Please also check the aircon.' : ''}`;
  if (e.air) return `The room is still cool ${when}. Please check the aircon.`;
  return `Could not check ${what} after check-out. Please look when you are in the room.`;
}
const manilaTime = (atSec: number): string => { const c = clock((Math.floor(atSec / 60) + 8 * 60) % 1440); return `${c.h}:${c.m} ${c.ap}`; };
// unit_in: the guest has checked in (public.unit_out_push_trg). It opens Today, where the cards change.
export const UNIT_IN_TAG = 'unit-in';
export const unitInBody = (atSec: number): string => `Guest checked in ${manilaTime(atSec)}. Knock before you go in.`;
// unit_alert: the result check on the server found that something did not do what it must (public.unit_alert_v1). A closed map of codes and things: no free text reaches the lock screen.
export const UNIT_ALERT_TAG = 'unit-alert';
export const ALERT_THINGS = { tv: 'TV', stove: 'stove', kettle: 'kettle plug', exhaust: 'exhaust', lamp: 'lamp', purifier: 'purifier', aircon: 'aircon' } as const;
export type AlertThing = keyof typeof ALERT_THINGS;
/** The codes that name things, and the codes that do not. */
export const THING_CODES = ['still_on', 'came_on', 'not_on', 'not_off'] as const;
export const PLAIN_CODES = ['stove', 'fridge', 'plugs', 'air_warm', 'air_cool', 'no_ready'] as const;
export type UnitAlertCode = (typeof THING_CODES)[number] | (typeof PLAIN_CODES)[number];
export function unitAlertBody(e: { at: number; code: UnitAlertCode; things: AlertThing[] }): string {
  const what = e.things.map((k) => ALERT_THINGS[k]).join(', ');
  switch (e.code) {
    // "seems": one guest can leave and the other can sleep, so look before you switch off
    case 'still_on': return `The guest seems to be out since ${manilaTime(e.at)}. Still on: ${what}. Check first, then switch off in the app.`;
    case 'came_on': return `Came on with the guest out: ${what}. Last at ${manilaTime(e.at)}. Please check.`;
    case 'not_on': return `Did not switch on: ${what}. Please check.`;
    case 'not_off': return `Did not switch off: ${what}. Please check.`;
    case 'stove': return 'The stove is on and nobody is seen in the kitchen. Please ask the guest.';
    case 'fridge': return 'The fridge plug is off. Please switch it on.';
    case 'plugs': return 'Three or more plugs went off in a stay. Please check the unit.';
    case 'air_warm': return 'The aircon is on, but the room does not cool. Please check it.';
    case 'no_ready': return 'A guest may be arriving and the room has no Ready mark. Please check the room and mark it Ready.';
    case 'air_cool': return 'The aircon still cools after the check-out. Please check it.';
  }
}
export const unitAwayBody = (atSec: number): string => `Guest out since ${manilaTime(atSec)}. This is still a stay. Do not go in.`;
export function unitOutBody(atSec: number, early: boolean): string {
  const at = manilaTime(atSec);
  return early ? `Guest may have left ${at}. Knock first.` : `Guest left ${at}. Knock first, then start.`;
}

/** "2026-10-14T15:00" -> "3 pm". */
const hourWord = (from: string): string => { const c = clock(Number(from.slice(11, 13)) * 60 + Number(from.slice(14, 16))); return `${c.h}${c.m === '00' ? '' : ':' + c.m} ${c.ap}`; };

/** The rain sentence. A window that has already begun reads "in the next 3 hours"; one still ahead reads "from about 3 pm". */
export function rainBody(e: Extract<NoticeEvent, { kind: 'rain' }>, duringBrownout: boolean, nowMs: number): string {
  const started = e.from <= new Date(nowMs + 8 * 3_600_000).toISOString().slice(0, 16);
  const when = started ? 'in the next 3 hours' : `from about ${hourWord(e.from)}`;
  return duringBrownout ? `Rain likely ${when} during the brownout.` : `Rain likely ${when} (${e.peakPct}%).`;
}

/** The lock-screen sentence for a new notice. Plain English, no exclamation mark, no title or description of the notice (free text stays in the app). */
export function noticeBody(_e: Extract<NoticeEvent, { kind: 'notice' }>, n: NoticeRow): string {
  const what = n.notice_type === 'water' ? 'Water interruption' : 'Brownout';
  const hrs = hoursLabel(n.effective_time, n.duration_hours);
  return `${what} scheduled ${dayLabel(n.effective_date)}${hrs ? `, ${hrs}` : ''}`;
}
