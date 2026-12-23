// The Airbnb rating the booking site shows ("4.97 from 70 Airbnb reviews"), kept in app_settings.airbnb_rating (public to read).
// Airbnb has no public feed and does not allow scraping, but it e-mails the host once per published review: "Ana left a 5-star review!".
// START is the figure on the listing on 23 Dec 2026: 70 reviews and 4.97 = 348 stars (checked: 64 on 24 Nov + 6 review e-mails = 70).
// Each later e-mail adds one review. `seen` holds the times of the counted e-mails, so an e-mail sent twice counts once.
// To correct the figure by hand: set count and sum to what the listing shows (sum = total stars).
export type Rating = { score: number; count: number; sum: number; since: string; seen: string[]; updated: string };
export const START: Rating = { score: 4.97, count: 70, sum: 348, since: '2026-12-23T00:00:00.000Z', seen: [], updated: '2026-12-23T00:00:00.000Z' };

export function starsOf(subject: string): number | null {
  const m = /\bleft an? ([1-5])-star review\b/i.exec(subject);
  return m ? Number(m[1]) : null;
}

/** The next rating, or null when this e-mail is no review, is from before the start figure, or was counted already. */
export function addReview(now: Rating | null, subject: string, emailDate: string): Rating | null {
  const stars = starsOf(subject), at = new Date(emailDate);
  if (!stars || Number.isNaN(at.getTime())) return null;
  const r = now && Number.isInteger(now.count) && now.count > 0 && Number.isInteger(now.sum) && Array.isArray(now.seen) ? now : START, key = at.toISOString();
  if (key < r.since || r.seen.includes(key)) return null;
  const count = r.count + 1, sum = r.sum + stars;
  // the oldest remembered time moves `since` forward, so the list stays short and nothing older can be counted again
  const all = [...r.seen, key].sort(), seen = all.slice(-60), since = all.length > 60 ? new Date(Date.parse(all[all.length - 61]) + 1).toISOString() : r.since;
  return { score: Math.round((sum / count) * 100) / 100, count, sum, since, seen, updated: key };
}
