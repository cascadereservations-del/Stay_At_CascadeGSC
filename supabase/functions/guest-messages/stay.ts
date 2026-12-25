// What a stay's messages read from the database besides the booking row: is the refundable deposit in, and the guest's private
// booking page link. Both fail soft (false / null), so the message then goes out as it always did.
import { hashGuestAccessToken, mintStatusToken, type TokenStore } from '../_shared/guest-access-token.ts';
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

/** Who still needs to send a name or an ID photo, read the same way as the guest's booking page (stay.html people()).
 *  me: the main guest's own ID; co: companions still missing; named: every missing companion already has a name.
 *  null when it could not be read: the messages then ask as they would for a new booking. The token is never logged. */
export type Missing = { me: boolean; co: number; named: boolean; names?: string[] };
type Person = { name?: string | null; has_id?: boolean; saved?: boolean };
const words = (s: unknown) => String(s ?? '').toLowerCase().replace(/[\u2018\u2019]/g, "'").replace(/\s+/g, ' ').trim().split(' ').filter(Boolean);
const exactName = (a: unknown, b: unknown) => { const x = words(a).join(' '); return !!x && x === words(b).join(' '); };
const sameName = (a: unknown, b: unknown) => {
  if (exactName(a, b)) return true;
  const x = words(a), y = words(b), s = x.length <= y.length ? x : y, l = x.length <= y.length ? y : x;
  return s.length >= 2 && s.every((w) => l.includes(w));
};
export function missingFrom(ctx: { guest_name?: string; pax?: number | null; people?: Person[] } | null): Missing | null {
  if (!ctx || !Array.isArray(ctx.people)) return null;
  const src = ctx.people;
  let at = src.findIndex((p) => exactName(p.name, ctx.guest_name));
  if (at < 0 && ctx.guest_name) at = src.findIndex((p) => sameName(p.name, ctx.guest_name));
  const list = src.map((p) => ({ name: String(p.name ?? '').trim(), has: p.saved !== false && p.has_id === true }));
  if (at < 0) { list.unshift({ name: String(ctx.guest_name ?? ''), has: false }); at = 0; }
  while (list.length < Math.max(1, Number(ctx.pax) || 1)) list.push({ name: '', has: false });
  const co = list.slice(0, 12).filter((p, i) => i !== at && !p.has);
  const named = co.length > 0 && co.every((p) => !!p.name);
  return { me: !list[at].has, co: co.length, named, names: named ? co.map((p) => p.name.split(/\s+/)[0]) : [] };
}
// deno-lint-ignore no-explicit-any
export async function readMissing(db: { rpc: (fn: string, args: Record<string, unknown>) => any }, link: string | null): Promise<Missing | null> {
  const token = link ? link.slice(link.indexOf('#t=') + 3) : '';
  if (!token) return null;
  try {
    const { data, error } = await db.rpc('intake_guest_context_v1', { p_token_hash: await hashGuestAccessToken(token) });
    if (error) throw new Error(error.message);
    return missingFrom(data);
  } catch (e) { console.error('missing_read_failed', String(e).slice(0, 200)); return null; }
}
