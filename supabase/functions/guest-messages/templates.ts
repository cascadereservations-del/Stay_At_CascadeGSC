// guest-messages templates (session 54, SPEC-05 messages 1 and 2, D-174 / D-253 / D-257). Pure: no env, no I/O.
// The copy is DESIGN-direct-booking-scheduled-messages section 7 verbatim, with D-257's two changes: message 1's
// payment bullet reads "Due a day before check-in" (D-251) and message 2 gains the "Before You Arrive" paragraph.
// Session 56 adds messages 3-6 (section 7 verbatim): door_code is never sent - it is the Finance card's text with
// {{door_pin}} left literal for the host to type; mid_stay (D-451: no longer sent by the scheduler, the admin sends it from a daily-digest card; text in cascade-core/midstay.ts), checkout_reminder, after_departure.
// A missing on-ground contact drops that paragraph; a missing review URL drops its bullet, all three drop the list.

import { withHeader, groups } from '../_shared/cascade-core/format.ts';
import { hasMoney, maskMoney } from '../_shared/ops-money.ts';
import { SITE_URL } from '../_shared/cascade-core/facts.ts';
import { midStayText } from '../_shared/cascade-core/midstay.ts';
import { SECURITY_DEPOSIT_PHP, legacyBalance, nightsBetween } from '../_shared/cascade-core/pricing.ts';

export type BuiltinKey = 'confirmation' | 'pre_arrival' | 'door_code' | 'mid_stay' | 'checkout_reminder' | 'after_departure' | 'declined';
/** 3.4.70: a key for an editable template is 'tpl:' + reply_templates.id; its text is built by controls.ts, never by render(). */
export type Key = BuiltinKey | `tpl:${string}`;
export type Channel = 'messenger' | 'email' | 'card_only';
export type Fields = {
  guest_name: string; checkin_date: string; checkout_date: string; pax: number | null;
  total_amount: number | string | null; deposit_amount: number | string | null;
  onground_name?: string; onground_phone?: string;
  /** The refundable deposit is recorded as received (booking_payments): the messages thank the guest instead of asking for it. */
  security_deposit_paid?: boolean;
  security_deposit_required?: number | string | null;
  /** The guest's private booking page (stay.html#t=...), message 1 only. index.ts mints it when the message is really being sent. */
  stay_link?: string | null;
  /** Who still needs to send a name or an ID photo (stay.ts readMissing). null or absent: not read, so the message asks as for a new booking. */
  missing?: { me: boolean; co: number; named: boolean; names?: string[] } | null;
  /** House details (app_settings wifi_ssid, wifi_password). Only the template placeholders read them. */
  wifi_name?: string; wifi_password?: string;
  review_facebook_url?: string; review_google_url?: string; review_airbnb_url?: string;
  /** The declined message only (D-418): the staff's code and whether a receipt was sent. The staff's free-text note is never a field. */
  reason_code?: string; receipt_sent?: boolean;
};

const DOW = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
/** "Tue, Oct 20" from a yyyy-mm-dd date (UTC arithmetic, the date has no time). */
export function day(d: string, plusDays = 0): string {
  const x = new Date(String(d).slice(0, 10) + 'T00:00:00Z'); x.setUTCDate(x.getUTCDate() + plusDays);
  return `${DOW[x.getUTCDay()]}, ${MON[x.getUTCMonth()]} ${x.getUTCDate()}`;
}
export const peso = (n: number) => '₱' + n.toLocaleString('en-PH', { maximumFractionDigits: 2 });
/** The refundable deposit of this booking: the figure it was made with, else the house's (pricing.ts). */
export const depositOf = (f: Pick<Fields, 'security_deposit_required'>) => f.security_deposit_required == null ? SECURITY_DEPOSIT_PHP : Number(f.security_deposit_required);
const DEP = (f: Fields) => peso(depositOf(f));
export const firstName = (name: string) => String(name ?? '').trim().split(/\s+/)[0] || 'there';
export const replyChannel = (c: Channel) => c === 'email' ? 'by replying to this e-mail' : 'here in the chat';

/** Rule 8 (R2-1): the balance of a booking made under the old rule (amount due above 0 and below the total), else null. */
export const legacyOf = (f: Fields): number | null => legacyBalance({ total: f.total_amount, deposit: f.deposit_amount, nights: nightsBetween(f.checkin_date, f.checkout_date) });

/** Message 1's payment bullet (D-257, s138): the stay is paid in full to confirm, so only the refundable security deposit
 *  is due a day before check-in (D-251). A booking made under the old rule still owes its balance (rule 8). A deposit already
 *  received is never asked for again. */
export function atCheckinLine(f: Fields): string {
  const bal = legacyOf(f);
  if (f.security_deposit_paid === true) return `${bal === null ? 'nothing more' : `only the ${peso(bal)} balance of your stay`}. Your ${DEP(f)} refundable security deposit is already with us, thank you`;
  return bal === null ? `the ${DEP(f)} refundable security deposit only` : `the ${peso(bal)} balance of your stay and the ${DEP(f)} refundable security deposit`;
}
/** Our two ways to pay, as the booking site says. Only the GCash number is written here; the bank details go out on request. */
const PAY_BY = 'by GCash to 0956 011 5744 (account name Cascades, Marifel Suzanne Boncales) or by UnionBank transfer (details on request)';
/** Message 2's "Before You Arrive" paragraph (D-257, s138). */
/** What is still missing, or, when it was not read, what a new booking needs: the main guest's ID and one name and ID per companion. */
export function missingOf(f: Fields) {
  return f.missing ?? { me: true, co: Math.max(0, (Number(f.pax) || 1) - 1), named: false, names: [] as string[] };
}
/** The companions' IDs by first name when the guest gave one or two names ("Ben's", "Ben's and Carla's"), else ''. */
function idsOf(m: ReturnType<typeof missingOf>): string {
  const n = m.named && m.names && m.names.length === m.co && m.co <= 2 ? m.names : [];
  return n.length ? n.map((x) => `${x}'s`).join(' and ') : '';
}
/** One thing to send (only the main guest's ID, or one companion's ID): "it", not "these details". */
export function oneThing(f: Fields): boolean {
  const m = missingOf(f);
  return (m.me && !m.co) || (!m.me && m.co === 1 && m.named);
}
/** Lloyd, Dec 25 18:38 and 18:40: "since you are coming with companions, may we have..." their details, so we can register them
 *  "for a smooth check-in and prepare for everyone's comfort on arrival". Only what is missing is asked; '' when nothing is. */
export function idAsk(f: Fields): string {
  const m = missingOf(f), one = m.co === 1, by = idsOf(m);
  if (!m.me && !m.co) return '';
  const theirs = m.named ? (one ? 'their ID' : 'their IDs') : (one ? 'their name and ID' : 'their names and IDs');
  /* one companion named: the name leads ("Since Ben is coming with you"), so the ask says "their"; two named: "Ben's and Carla's IDs" */
  const ask = !m.co ? 'a photo of your ID' : m.me ? (by && !one ? `your ID and ${by}` : m.named ? 'your ID and theirs' : `your ID and ${theirs}`) : by && !one ? `${by} IDs` : theirs;
  const since = !m.co ? 'For a smooth check-in' : by && one ? `Since ${m.names![0]} is coming with you` : one ? 'Since you\'re coming with a companion' : 'Since you\'re coming with companions';
  const who = !m.co ? 'you' : m.me ? (one ? 'you both' : 'everyone') : 'them';
  return `${since}, may we have ${ask}? We'll register ${who} at the gate${m.co ? ' for a smooth check-in' : ''} and prepare for ${m.co > 1 ? 'everyone\'s' : 'your'} comfort on arrival.`;
}
/** When the door code comes, in the same words as message 2 (owner, Dec 2026: normally one day before), naming what it waits on. */
function doorWhen(f: Fields): string {
  const m = missingOf(f), bal = legacyOf(f), wait = [m.me || m.co ? 'ids' : '', bal !== null ? 'balance' : '', f.security_deposit_paid === true ? '' : 'deposit'].filter(Boolean);
  const once = !wait.length ? '' : wait.length > 1 ? ', once these are in' : wait[0] === 'ids' ? `, once ${oneThing(f) && m.me ? 'your ID is' : 'the IDs are'} in` : `, once your ${wait[0]} is in`;
  return `Your door code arrives the day before check-in${once}.`;
}

/** Message 2's arrival note (Lloyd, Dec 25 18:05 "Message words are okay"): one warm block in place of the long "Before You Arrive" part.
 *  A line shows only while it is still needed; the door code line names what it waits on. */
export function beforeYouArrive(f: Fields, c: Channel): string {
  const due = day(f.checkin_date, -1), bal = legacyOf(f), m = missingOf(f), depIn = f.security_deposit_paid === true;
  const here = f.stay_link ? 'here' : c === 'email' ? 'by replying to this e-mail' : 'here in the chat';
  const link = f.stay_link ? `:\n${f.stay_link}` : '.';
  const lines = ['🌿 Your home is almost ready'];
  const by = idsOf(m);
  if (m.co && by) lines.push(`May we have ${m.me ? `your ID and ${by}` : `${by} ${m.co === 1 ? 'ID' : 'IDs'}`}? Share ${oneThing(f) ? 'it' : 'them'} ${here}, and we'll let the gate know${link}`);
  else if (m.co) lines.push(`Who is coming with you? Share ${m.me ? 'your ID and ' : ''}${m.named ? (m.co === 1 ? 'their ID' : 'their IDs') : m.co === 1 ? 'their name and ID' : 'their names and IDs'} ${here}, and we'll let the gate know${link}`);
  else if (m.me) lines.push(`Share your ID ${here}, and we'll let the gate know${link}`);
  if (bal !== null) lines.push(`The ${peso(bal)} balance of your stay is due by ${due}.${depIn ? ` You may send it ${PAY_BY}, and share the receipt ${c === 'email' ? 'by replying to this e-mail' : 'in this chat'}.` : ''}`);
  if (!depIn) lines.push(`Your ${DEP(f)} deposit comes back to you after check-out. You can send it by ${due}, ${PAY_BY}, and share the receipt ${c === 'email' ? 'by replying to this e-mail' : 'in this chat'}.`);
  lines.push(doorWhen(f));
  return lines.join('\n');
}

export const SUBJECT: Record<BuiltinKey, string> = {
  confirmation: 'Your stay at Cascade Hideaway is confirmed',
  pre_arrival: 'Your arrival at Cascade Hideaway',
  door_code: '', // never e-mailed: the host sends it by hand after typing the PIN
  mid_stay: "A mid-stay refresh, if you'd like one",
  checkout_reminder: 'Your check-out today',
  after_departure: 'Thank you for staying with us',
  declined: 'About your request at Cascade Hideaway',
};

function confirmation(f: Fields, c: Channel): string {
  return `Welcome home to Cascade Hideaway, ${firstName(f.guest_name)} 🌿

We're happy to confirm your stay with us. Your booking is all set, and we're already looking forward to welcoming you.

🏡 Your Stay Details
• Check-in: ${day(f.checkin_date)} from 2:00 PM
• Check-out: ${day(f.checkout_date)} by 12:00 noon
• Guests: ${f.pax ?? ''}
• Due a day before check-in: ${atCheckinLine(f)}
• Address: Blk 47 Lot 39, Bria Homes, Conel Road, Brgy. San Isidro, General Santos City
• Google Maps: https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9
• Parking: Free for one car, on the shared roadside in front of the unit, first come, first served

${idAsk(f) ? `🌿 ${idAsk(f)}

${f.stay_link ? `You can share ${oneThing(f) ? 'it' : 'these details'} on your private booking page:
${f.stay_link}

Or you may send ${oneThing(f) ? 'it' : 'them'} ${replyChannel(c)}, whichever is easier for you.` : `You may send ${oneThing(f) ? 'it' : 'these details'} ${replyChannel(c)} whenever convenient.`} ` : ''}${doorWhen(f)}

Our goal is to make your arrival seamless, secure, and completely stress-free, so you can simply settle in and enjoy your time at Cascade Hideaway.

If there's anything we can prepare for you before your arrival, or if you need assistance at any time during your stay, please feel free to message us. We're always glad to help.

We're excited to welcome you soon and hope you have a relaxing stay at Cascade Hideaway.

With warm regards,
Marifel & The Cascade Team
Hotel Comfort. Home Warmth. 🌿`;
}

function preArrival(f: Fields, c: Channel): string {
  const onground = f.onground_name && f.onground_phone
    ? `\n\nFor anything urgent during your journey or upon arrival, please feel free to contact our on-ground support, ${f.onground_name} ${f.onground_phone}, who will be glad to assist you right away.`
    : '';
  return `Hello ${firstName(f.guest_name)}, 😊

Your stay is just around the corner, and we're very much looking forward to welcoming you to Cascade Hideaway. ✨

Your unit will be ready for you anytime after 2:00 PM on ${day(f.checkin_date)}. We've arranged a simple and secure self-check-in process, so your arrival will be smooth, private, and effortless.

${beforeYouArrive(f, c)}

📖 Your Welcome Guide Awaits
To help you feel at home even before you arrive, we've prepared a thoughtfully curated Welcome Guide, from check-in details to our favorite cafés and hidden gems around GenSan.

🌿 Cascade Hideaway Welcome Guide:
https://tinyurl.com/WelcomeToCascade

Many guests enjoy browsing it ahead of time, planning where to enjoy their first coffee, or deciding which local spot to explore after settling in.

📍 Helpful Details for Your Arrival
Address: Blk 47 Lot 39, Bria Homes, Conel Road, Brgy. San Isidro, General Santos City
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9
📍 Google Maps (Turn-by-Turn Navigation): https://www.google.com/maps/dir/?api=1&destination=6.1545469,125.1852321

If you have any questions or requests before your arrival, we're always just a message away. 🌿${onground}

Thank you once again for choosing Cascade Hideaway. We look forward to hosting you soon.

Warm regards,
Marifel & The Cascade Team
Hotel Comfort. Home Warmth. 🌿`;
}

/** Message 3 (door code). {{door_pin}} stays literal: the host types it when pasting; code never holds a PIN. */
function doorCode(f: Fields): string {
  const onground = f.onground_name && f.onground_phone
    ? `\n\nIf you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner, who will be glad to assist you:\n📞 ${f.onground_name} ${f.onground_phone}`
    : '';
  return `Hi ${firstName(f.guest_name)} ☀️

Thank you very much for sending the required details. Your stay is now fully verified. 🌿

Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:
🔑 Door code: {{door_pin}}
(You'll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): https://tinyurl.com/WelcomeToCascade

📍 Complete Address: Blk 47 Lot 39, Bria Homes, Conel Road, Brgy. San Isidro, General Santos City
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9
📍 Google Maps (Turn-by-Turn Navigation): https://www.google.com/maps/dir/?api=1&destination=6.1545469,125.1852321${onground}

For non-urgent concerns, you may message us anytime, and we'll respond as soon as possible. 💚

It's a pleasure to host you. We wish you a smooth and safe journey to General Santos City, and a truly relaxing stay here at Cascade Hideaway.

Marifel & The Cascade Team
Hotel Comfort. Home Warmth. 🌿`;
}

function midStay(f: Fields): string {
  return midStayText(firstName(f.guest_name)); // D-451: the text lives in cascade-core/midstay.ts (the admin card uses it too)
}

function checkoutReminder(f: Fields): string {
  return `Good morning, ${firstName(f.guest_name)} 🌿

We hope you had a restful night and a comfortable stay here at Cascade Hideaway.

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check-out time is 12:00 noon, so there's no rush. Please take your time and enjoy a relaxed morning.

As you gather your belongings, we'd be so grateful if you could put the trash in the bins, switch off the lights and AC, leave the key card with the remotes on the wooden tray, and close the door firmly behind you (it locks itself). This gives our team enough time to carefully clean and refresh the space for our next guest.

Once you've checked out, a quick message as you set off would be much appreciated. We truly appreciate having you with us.

It has been a privilege to host you. ☺️

Warmest regards,
Marifel & The Cascade Team 🌿`;
}

/** Message 5.2: a blank review URL drops its bullet; with none left the list and its lead-in go. */
function afterDeparture(f: Fields): string {
  const links = [
    f.review_facebook_url ? `• Facebook: ${f.review_facebook_url}` : '',
    f.review_google_url ? `• Google: ${f.review_google_url}` : '',
    f.review_airbnb_url ? `• Airbnb, if you have stayed with us there as well: ${f.review_airbnb_url}` : '',
  ].filter(Boolean);
  return `Hi ${firstName(f.guest_name)},

Thank you for choosing to stay with us at Cascade Hideaway 🌿

It was such a pleasure hosting you, and we hope your stay was relaxing, comfortable, and wonderfully worry-free.

When you have time, we'd truly appreciate it if you could leave a brief review and share what stood out for you during your stay (and any gentle suggestions, too). Your thoughtful feedback really matters to us and helps us keep improving. ✨
${links.length ? `\nWherever is easiest for you:\n${links.join('\n')}\n` : ''}
We look forward to welcoming you back. You'll always have a home at Cascade.

Warm regards,
Marifel & The Cascade Team 💚`;
}

/** The four reasons that send a message; 'duplicate' sends nothing (the SQL never posts it), anything else reads as 'other'. */
export type DeclineReason = 'dates' | 'payment' | 'guest_cancel' | 'other';
export const declineReason = (code: unknown): DeclineReason => code === 'dates' || code === 'payment' || code === 'guest_cancel' ? code : 'other';
const replyHere = (c: Channel) => c === 'email' ? 'to this e-mail' : 'here in the chat';

/** The decline message (PLAN-confirm-flow R1.6, golden strings). {site} is SITE_URL from cascade-core/facts.ts (no new address). Never the staff's note. */
function declined(f: Fields, c: Channel): string {
  const dates = `${day(f.checkin_date)} to ${day(f.checkout_date)}`, here = replyHere(c), code = declineReason(f.reason_code), sent = f.receipt_sent === true;
  const refund = sent ? `If you already sent a payment, please reply ${here} with the GCash or bank account name and number it came from, and we will return it in full.` : '';
  const again = `We would still love to host you. Please reply ${here} with other dates that suit you, or see what is open at ${SITE_URL}, and we will gladly check them for you.`;
  const paras: string[] = code === 'dates'
    ? [`Thank you for choosing Cascade Hideaway. We are sorry: ${dates} are no longer available, so we could not confirm this request.`, refund, again]
    : code === 'payment' && !sent
    ? [`Thank you for choosing Cascade Hideaway. We held ${dates} for you, but the payment did not reach us in time, so the hold has ended and this request is closed.`,
       `Still planning to come? Please reply ${here} and, if the dates are still open, we will gladly hold them for you again. You can also check dates at ${SITE_URL}.`]
    : code === 'payment'
    ? [`Thank you for choosing Cascade Hideaway. We could not find the payment for ${dates} in our account, so we could not confirm this request.`,
       `If the payment did leave your account, please reply ${here} with the GCash or bank account name and number it came from. We will trace it and return it in full.`,
       'Once that is sorted, we would be glad to hold the dates for you again if they are still open.']
    : code === 'guest_cancel'
    ? [`As you asked, we have cancelled your request for ${dates}. Nothing more is needed from you.`, refund, `You are welcome any time. When new dates come up, reply ${here} or visit ${SITE_URL}.`]
    : [`Thank you for choosing Cascade Hideaway. We are sorry, we could not confirm your request for ${dates}.`, refund, again];
  return `Hello ${firstName(f.guest_name)},\n\n${paras.filter(Boolean).join('\n\n')}\n\nWarm regards,\nCascade Hideaway\nHotel Comfort. Home Warmth. 🌿`;
}

export function render(key: BuiltinKey, f: Fields, c: Channel): string {
  switch (key) {
    case 'confirmation': return confirmation(f, c);
    case 'pre_arrival': return preArrival(f, c);
    case 'door_code': return doorCode(f);
    case 'mid_stay': return midStay(f);
    case 'checkout_reminder': return checkoutReminder(f);
    case 'after_departure': return afterDeparture(f);
    case 'declined': return declined(f, c);
  }
}

/** The Finance card that offers message 3 (DESIGN-host-fraud-protection section 4). s138 decision E: the security deposit
 *  has no stored receipt (the one-tap confirm records evidence only on a PENDING booking, and the deposit arrives after
 *  confirmation), so the card asks the host to check it by hand and states the policy. The 📨 ⤵ block runs to the end. */
export function doorCodeCard(ref: string, f: Fields): string {
  const bal = legacyOf(f);
  return [
    `🔑 DOOR CODE READY TO SEND · ${ref}`,
    '',
    `${f.guest_name} · ${day(f.checkin_date)} → ${day(f.checkout_date)} · ${f.pax ?? '?'} guest${f.pax === 1 ? '' : 's'}`,
    `✅ Booking confirmed · ${peso(Number(f.deposit_amount ?? 0))} received`,
    '✅ ID on file',
    ...(bal !== null ? [`⚠️ Balance ${peso(bal)} not recorded yet (booked before the full-payment rule, due a day before check-in): confirm it is received before sending the PIN.`] : []),
    f.security_deposit_paid === true ? `✅ ${DEP(f)} deposit received` : `⚠️ ${DEP(f)} deposit: confirm received before sending the PIN. Policy: the PIN follows full payment, IDs and the ${DEP(f)} deposit.`,
    '',
    'Set a fresh PIN in the lock app for this stay. After checkout, delete this guest\'s PIN in the lock app.',
    'Do: Show as text, paste it to the guest and type the PIN where it says {{door_pin}}.',
    '',
    `📨 ⤵\n${render('door_code', f, 'card_only')}`,
  ].join('\n');
}


/** The channel rule (design section 2): Messenger when the guest wrote in the last 23 h; the tapped confirmation may use
 *  HUMAN_AGENT inside Meta's 7 days (a person just tapped Confirm), never a scheduled message; else e-mail; else card only. */
export function channelFor(key: Key, lastGuestAt: number, hasThread: boolean, hasEmail: boolean, tapped: boolean, now: number): { channel: Channel; humanAgent: boolean } {
  const age = now - lastGuestAt, H = 3_600_000;
  if (hasThread && age < 23 * H) return { channel: 'messenger', humanAgent: false };
  if (hasThread && (key === 'confirmation' || key === 'declined') && tapped && age < 167 * H) return { channel: 'messenger', humanAgent: true };
  return { channel: hasEmail ? 'email' : 'card_only', humanAgent: false };
}

/** Messenger takes 2,000 characters a message: split at paragraph breaks, never inside one. */
export function chunks(text: string, max = 2000): string[] {
  const out: string[] = []; let cur = '';
  for (const p of text.split('\n\n')) {
    const next = cur ? `${cur}\n\n${p}` : p;
    if (next.length <= max) { cur = next; continue; }
    if (cur) out.push(cur);
    cur = p;
  }
  if (cur) out.push(cur);
  return out;
}

export const LABEL: Record<BuiltinKey, string> = {
  confirmation: 'Message 1 (confirmation)', pre_arrival: 'Message 2 (arrival and deposit)', door_code: 'Message 3 (door code)',
  mid_stay: 'Message 4 (mid-stay refresh)', checkout_reminder: 'Message 5.1 (check-out reminder)', after_departure: 'Message 5.2 (thank you and reviews)',
  declined: 'Decline message',
};

/** The card(s) after a scheduled message: always one for OPS, with the guest text below it (📨 ⤵, so Show as text works).
 *  Lloyd 2026-10-02 (hide guest money): when the text holds an amount or the payment number, OPS gets a preview with those
 *  parts masked and no 📨 (no Show as text of a masked text), and Finance gets the full card. The sent text is never changed. */
export function messageCards(a: { key: Key; ref: string; name: string; checkin: string; checkout: string; outcome: string; status: string;
  hold: boolean; phone?: string | null; email?: string | null; psid?: string | null; text: string; hostHolds?: boolean;
  /** 3.4.70: the title line of a template message (LABEL covers the built-ins only). */ label?: string }): { ops: string; finance: string | null } {
  const head = a.key.startsWith('tpl:') ? 'template' : a.key, label = a.label ?? LABEL[a.key as BuiltinKey] ?? a.key;
  const card = (byHand: string, forRef: string, block: string) => withHeader('guest', `${head} ${a.ref}`, groups(
    [`${label} for ${a.name} · ${day(a.checkin)} → ${day(a.checkout)}`, a.outcome],
    [`👤 ${a.phone ?? ''}${a.email ? ` · ${a.email}` : ''}`, a.psid ? `💬 https://www.facebook.com/messages/t/${a.psid}` : null],
    [a.status === 'sent' ? 'Do: nothing; the text is below for your record.'
      : a.hostHolds ? `Do: nothing unless it still helps - you are handling this chat, so it was not sent; ${forRef}`
      : a.hold ? `Do: write to the guest yourself once the concern is settled; ${forRef}`
      : byHand],
  )) + `\n\n${block}`;
  const full = card('Do: send it by hand (Show as text, then long-press to copy).', 'the usual text is below for reference.', `📨 ⤵\n${a.text}`);
  if (!hasMoney(a.text)) return { ops: full, finance: null };
  return {
    ops: card('Do: send it by hand from the Finance group, where the full text is.', 'the full text is in the Finance group for reference.', `📄 Preview, payment details hidden here ⤵\n${maskMoney(a.text)}`),
    finance: full,
  };
}
