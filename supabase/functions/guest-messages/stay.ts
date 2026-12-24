// What a stay's messages read from the database besides the booking row: is the refundable deposit in, and the guest's private
// booking page link. Both fail soft (false / null), so the message then goes out as it always did.
import { mintStatusToken, type TokenStore } from '../_shared/guest-access-token.ts';
import { SECURITY_DEPOSIT_PHP } from '../_shared/cascade-core/pricing.ts';

const PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
/** The token rides in the #fragment, so it is never sent to a web server. */
export const STAY_PAGE = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/stay.html#t=';
// deno-lint-ignore no-explicit-any
type Db = { from: (t: string) => any };

/** The whole deposit is recorded as received (booking_payments, voided rows left out). A part payment is not "paid". */
export async function depositPaid(db: Db, bookingId: string, required: unknown = null): Promise<boolean> {
  try {
    const { data, error } = await db.from('booking_payments').select('amount').eq('booking_id', bookingId).eq('kind', 'security_deposit').eq('direction', 'in').is('voided_at', null);
    if (error) throw new Error(error.message);
    return ((data ?? []) as { amount: unknown }[]).reduce((n, r) => n + Number(r.amount), 0) >= (required == null ? SECURITY_DEPOSIT_PHP : Number(required));
  } catch (e) { console.error('deposit_read_failed', String(e).slice(0, 200)); return false; }
}

/** A fresh link to stay.html for this booking, or null when it could not be made. The token itself is never logged. */
export async function mintStayLink(db: Db, bookingId: string, checkoutDate: string): Promise<string | null> {
  const token = await mintStatusToken(db.from('guest_access_tokens') as TokenStore, { propertyId: PROPERTY_ID, bookingId, checkoutDate }).catch(() => null);
  if (!token) console.error('stay_link_not_made');
  return token ? STAY_PAGE + token : null;
}
/** The staff card of a message that went out names the link instead of carrying it. */
export const hideStayLink = (text: string): string => text.replace(/https:\/\/\S+\/stay\.html#t=\S+/g, '(the guest\'s private link)');
