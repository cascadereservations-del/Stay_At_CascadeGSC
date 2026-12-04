// D-472 (contract sections 4 and 5): Cassy's one booking card and the chat menu. Pure: the words, the Messenger bodies and the gate; the sends live in index.ts.
// The card is one Messenger button template after Cassy's own answer to a price, date or booking question, once per conversation, English only for every guest.
export const SITE_BOOK_URL = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/';
export const CARD_TEXT = 'You may view open dates and our direct rate here, whenever you are ready. 🌿';
export const CARD_BUTTON = 'View Dates & Reserve'; // 20 characters: Facebook's button title limit
export const CARD_URL = `${SITE_BOOK_URL}?utm_source=messenger`;
export const MENU_TITLE = '📅 View Open Dates & Reserve'; // under Facebook's 30-character menu title limit
export const MENU_URL = `${SITE_BOOK_URL}?utm_source=messenger_menu`;
export const GET_STARTED_PAYLOAD = 'GET_STARTED'; // priority.ts postbackText reads it as a plain "Hi"

/** The durable once-per-conversation marker: an app_settings row (key/value; no history, no thread column, so the history trim and every thread writer leave it alone). */
export const cardMarkerKey = (psid: string): string => `messenger_card:${psid}`;

/** The Send API body: a button template with one web_url button. RESPONSE window: it follows Cassy's reply to the guest's own message. */
export function cardPayload(psid: string) {
  return {
    recipient: { id: psid }, messaging_type: 'RESPONSE',
    message: { attachment: { type: 'template', payload: { template_type: 'button', text: CARD_TEXT, buttons: [{ type: 'web_url', url: CARD_URL, title: CARD_BUTTON }] } } },
  };
}

export type CardGate = {
  mode: string;                 // only 'auto' sends anything
  replySent: boolean | void;    // false = Messenger refused the reply; void = a probe (nothing is sent anywhere)
  text: string;                 // the guest's message
  asked: boolean;               // a price, date or booking question
  staying: boolean;             // staying now (stayingNow, which includes a verified stay)
  verified: boolean;
  hostHeld: boolean;            // a person holds the chat
  handoff: boolean;
  hostOpen: number;             // open host matters on this thread
  risk: string;
  flowStep: string | null;      // the active booking flow's step
  hasBooking: boolean;          // this thread already made a booking (lastRef)
  longStay: boolean;            // 28 nights or more: the host arranges it
};
/** The reason the card is NOT sent, or null when it may go. */
export function cardBlock(g: CardGate): string | null {
  if (g.mode !== 'auto') return 'mode';
  if (g.replySent === false) return 'reply_failed';
  if (!g.text || !g.asked) return 'not_asked';
  if (g.staying || g.verified) return 'staying';
  if (g.hostHeld) return 'host_held';
  if (g.handoff || g.hostOpen > 0) return 'handoff';
  if (g.risk !== 'routine') return 'risk';
  if (g.flowStep && g.flowStep !== 'dates' && g.flowStep !== 'checkout') return 'flow_past_dates';
  if (g.hasBooking) return 'booked';
  if (g.longStay) return 'long_stay';
  return null;
}

/** ?profile=set: get_started plus ONE persistent menu item. ?profile=clear (the rollback) deletes exactly these two fields. */
export const PROFILE_SET_BODY = {
  get_started: { payload: GET_STARTED_PAYLOAD },
  persistent_menu: [{ locale: 'default', composer_input_disabled: false, call_to_actions: [{ type: 'web_url', title: MENU_TITLE, url: MENU_URL }] }],
};
export const PROFILE_CLEAR_BODY = { fields: ['persistent_menu', 'get_started'] };

// deno-lint-ignore no-explicit-any
type MarkerDb = { from: (t: string) => any };
/** The once-per-conversation send. The marker row is claimed first (insert, ignore a duplicate: atomic, one row per conversation), then the card goes out.
 *  A marker that cannot be written sends nothing; a refused send releases the marker so a later answer can try again. Never throws: one log line per failure. */
export async function sendCardOnce(db: MarkerDb, psid: string, send: (psid: string) => Promise<boolean>, nowIso: string, log: (m: string) => void = () => {}): Promise<'sent' | 'skipped' | 'failed'> {
  const key = cardMarkerKey(psid);
  try {
    const { data, error } = await db.from('app_settings').upsert({ key, value: { at: nowIso }, updated_at: nowIso }, { onConflict: 'key', ignoreDuplicates: true }).select('key');
    if (error) { log(`book_card_marker_failed ${String(error.message ?? error).slice(0, 160)}`); return 'failed'; }
    if (!data?.length) return 'skipped';
    if (await send(psid)) return 'sent';
    await db.from('app_settings').delete().eq('key', key);
    log(`book_card_not_sent ${psid.slice(-6)}`);
    return 'failed';
  } catch (e) { log(`book_card_failed ${String(e).slice(0, 160)}`); return 'failed'; }
}
