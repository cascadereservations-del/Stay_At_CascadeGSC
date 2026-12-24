// The on-ground contact guests are given (Lloyd 2026-09-28: "the number provided is the number of the on ground partner -
// Honey which should also be an editable option in the dashboard ... sync across all"). One source: app_settings keys
// `onground_name` / `onground_phone`, edited on the admin dashboard (Settings > Guest contact). FACTS, the door-ask line
// and the scheduled guest messages all read it here. The old CASCADE_ONGROUND_* Edge secrets are only a fallback.
// ponytail: 60 s per-instance cache like loadCard, so an edit reaches guests within a minute.
export type Contact = { name: string; phone: string };
/** One tappable format (Lloyd 2026-10-04, D-296.3, SPEC-41 2c): a Philippine mobile number reads "+63 9XX XXX XXXX" (phones, Messenger
 *  and Airbnb turn it into tap-to-call, and it dials from a foreign SIM). Anything else (a landline, a typo) is left as typed.
 *  Payment numbers (GCash, Maya) are NOT run through this: wallet apps take the 11-digit local form. */
export function phDisplay(raw: string): string {
  const d = raw.replace(/\D/g, '').replace(/^63(?=9\d{9}$)/, '0');
  return /^09\d{9}$/.test(d) ? `+63 ${d.slice(1, 4)} ${d.slice(4, 7)} ${d.slice(7)}` : raw.trim();
}
/** What a reader who is not a verified guest reads in place of the on-ground name and phone (Guide v9.3: staff send it to confirmed stays). */
export const ONGROUND_HIDDEN = 'our on-ground partner (our team sends the number once a stay is confirmed; give no phone number here)';
/** No name or number is typed here: with no setting (or no phone) every message simply leaves the on-ground line out. */
export const DEFAULT_CONTACT: Contact = { name: '', phone: '' };
/** The Airbnb rating as the booking site shows it (app_settings.airbnb_rating {score, count}); the seed is the listing on 2026-12-23. */
export type Rating = { stars: string; reviews: number };
export const SEED_RATING: Rating = { stars: '4.97', reviews: 70 };
type Db = { from: (t: string) => any };

let current: Contact = DEFAULT_CONTACT;
let rating: Rating = SEED_RATING;
let cached: { c: Contact; at: number } | null = null;

/** The contact loaded last on this instance (the default until loadContact runs). */
export const currentContact = (): Contact => current;
/** The rating loaded with it (the seed until then). */
export const currentRating = (): Rating => rating;
/** Pure: the rating from its app_settings row (an object, or the same as JSON text), checked as the site checks it; else the seed. */
export function ratingFrom(value: unknown): Rating {
  let v = value as { score?: unknown; count?: unknown } | null;
  if (typeof value === 'string') try { v = JSON.parse(value); } catch { v = null; }
  const score = Number(v?.score), count = Number(v?.count);
  return score >= 1 && score <= 5 && Number.isInteger(count) && count > 0 ? { stars: score.toFixed(2), reviews: count } : SEED_RATING;
}

/** Pure: the contact from app_settings rows, then the env fallback, then the default - each field on its own. */
export function contactFrom(rows: { key: string; value: unknown }[] | null, env: (k: string) => string | undefined = () => undefined): Contact {
  const get = (k: string) => { const v = (rows ?? []).find((r) => r.key === k)?.value; return typeof v === 'string' ? v.trim() : ''; };
  return {
    name: get('onground_name') || env('CASCADE_ONGROUND_NAME')?.trim() || DEFAULT_CONTACT.name,
    phone: phDisplay(get('onground_phone') || env('CASCADE_ONGROUND_PHONE')?.trim() || DEFAULT_CONTACT.phone),
  };
}

export async function loadContact(db: Db, nowMs = Date.now()): Promise<Contact> {
  if (cached && nowMs - cached.at < 60_000) return (current = cached.c);
  try {
    const { data } = await db.from('app_settings').select('key, value').in('key', ['onground_name', 'onground_phone', 'airbnb_rating']);
    rating = ratingFrom(((data ?? []) as { key: string; value: unknown }[]).find((r) => r.key === 'airbnb_rating')?.value);
    cached = { c: contactFrom(data, (k) => Deno.env.get(k)), at: nowMs };
  } catch (e) {
    console.error('contact_load_failed', String(e).slice(0, 200));
    cached = { c: contactFrom(null, (k) => Deno.env.get(k)), at: nowMs };
  }
  return (current = cached.c);
}
