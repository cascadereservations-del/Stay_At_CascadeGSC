// inbox-airbnb-owner (owner Inbox Airbnb tab, Staff 3.4.68): every stored Airbnb guest message, for owner / admin only, shared by staff-inbox-recent
// (scope 'airbnb') and guest-reply-draft (full access, an 'a:<reservation uuid>' thread). It reads with the service role and checks NO caller: each
// function must have proved owner / admin with the caller's own token BEFORE calling this. Rows are built by the shared buildRow, unmasked here because
// the stored text (airbnb_guest_messages.body_masked) is already masked when it is written. Guest turns only. Read-only.
import { buildRow, INBOX_PROPERTY_ID, type RecentRow } from './inbox-recent.ts';

export const OWNER_MAX_MESSAGES = 400;
export const OWNER_MAX_STAYS = 50;
const TURNS_PER_STAY = 8;

/** A thread key that names one Airbnb stay; group 1 is the reservation id. */
export const OWNER_AIRBNB_KEY = /^a:([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i;

// deno-lint-ignore no-explicit-any
type Db = { from(table: string): any };

type Message = {
  reservation_id: string; sent_at: string; body_masked: string;
  airbnb_reservations: { guest_name: string | null; checkin_date: string | null; checkout_date: string | null };
};

/** One row per stay, newest last message first, at most 50. With `reservationId`: that stay only ([] = not found). Throws on a failed read. */
export async function loadAirbnbOwnerRows(db: Db, now: Date = new Date(), reservationId?: string): Promise<RecentRow[]> {
  let q = db.from('airbnb_guest_messages')
    .select('id,reservation_id,sent_at,body_masked,airbnb_reservations!inner(guest_name,checkin_date,checkout_date,status)')
    .eq('property_id', INBOX_PROPERTY_ID)
    .in('airbnb_reservations.status', ['confirmed', 'completed']);
  if (reservationId !== undefined) q = q.eq('reservation_id', reservationId);
  const { data, error } = await q.order('sent_at', { ascending: false }).order('id', { ascending: false }).limit(OWNER_MAX_MESSAGES);
  if (error || !Array.isArray(data)) throw new Error('inbox_airbnb_read_failed');

  // The messages arrive newest first, so the stays are met in newest-last-message order.
  const stays = new Map<string, Message[]>();
  for (const m of data as Message[]) {
    const list = stays.get(m.reservation_id);
    if (!list) {
      if (stays.size < OWNER_MAX_STAYS) stays.set(m.reservation_id, [m]);
    } else if (list.length < TURNS_PER_STAY) list.push(m);
  }
  const rows: RecentRow[] = [];
  for (const [id, newestFirst] of stays) {
    const r = newestFirst[0].airbnb_reservations;
    const turns = newestFirst.toReversed().map((m) => ({ from: 'guest', text: String(m.body_masked ?? '').slice(0, 2000), at: m.sent_at }));
    const row = await buildRow(
      { channel: 'airbnb', thread_ref: id, turns, has_booking: true },
      { first_name: r.guest_name, checkin_date: r.checkin_date, checkout_date: r.checkout_date },
      now,
      { mask: false },
    );
    if (row) rows.push(row);
  }
  return rows;
}
