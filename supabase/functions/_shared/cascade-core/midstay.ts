// cascade-core midstay (D-451). The free mid-stay clean and its guest message. Pure: no env, no I/O.
// Owner rule: a stay of 5+ nights gets one free clean every 5 days. Offer day = stay start + 3, +8, +13 ... (Manila dates, check-in day = day 0);
// clean day = offer day + 1; only while the clean day is before the check-out date, so floor(nights / 5) cleans. A chained same-guest stay is ONE
// stay: the caller passes the chain's start and end (chainSpan). The guest message is no longer sent automatically: daily-digest posts it on an
// admin card on the offer day, and a Staff task reminds the cleaners on the clean day.

const daysBetween = (a: string, b: string) => Math.round((Date.parse(b + 'T00:00:00Z') - Date.parse(a + 'T00:00:00Z')) / 86_400_000);

export type MidstaySchedule = { offer: boolean; clean: boolean; n: number; of: number };

/** Where `today` falls in the stay's clean schedule. `n` is which clean (1-based) when today is an offer or clean day, else 0; `of` is how many the stay earns. */
export function midstaySchedule(i: { start: string; end: string; today: string; nights?: number | null }): MidstaySchedule {
  const nights = i.nights != null && Number.isFinite(Number(i.nights)) ? Number(i.nights) : daysBetween(i.start, i.end);
  const of = nights >= 5 ? Math.floor(nights / 5) : 0;
  const d = daysBetween(i.start, i.today);
  const none = { offer: false, clean: false, n: 0, of };
  if (!of || d < 3) return none;
  if ((d - 3) % 5 === 0) {
    const n = (d - 3) / 5 + 1;
    return n <= of ? { offer: true, clean: false, n, of } : none;
  }
  if ((d - 4) % 5 === 0) {
    const n = (d - 4) / 5 + 1;
    return n <= of ? { offer: false, clean: true, n, of } : none;
  }
  return none;
}

/** The mid-stay message (message 4). Moved here from guest-messages/templates.ts, byte for byte. */
export function midStayText(first: string): string {
  return `Good morning, ${first} 🌿

We hope you're settling in comfortably and enjoying your time at Cascade Hideaway.

As part of our complimentary service for long-stay guests, we're glad to offer a free mid-stay refresh tomorrow. This is completely optional and free of charge. You're welcome to avail of it, or simply let us know if you'd prefer to continue enjoying your privacy.

If you'd like the refresh, we can arrange a convenient time for you. It includes light housekeeping, fresh towels and linens, and replenished toiletries to keep your stay comfortable and refreshed. ✨

If you won't be around during the cleaning, we recommend securing any valuables and personal belongings beforehand, simply for your peace of mind.

Please let us know what works best for you. We're always just a message away, and we hope you enjoy the rest of your stay. 💚

Marifel & The Cascade Team
Hotel Comfort. Home Warmth. 🌿`;
}
