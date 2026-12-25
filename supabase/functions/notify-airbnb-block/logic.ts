// notify-airbnb-block (Dec 22, 2026): the phone alert for a confirmed direct stay still not blocked on Airbnb 6 hours after booking.
// Order of events (every step behind BlockDeps, so it is tested without a network):
//   1. read the open gaps (airbnb_block_gaps_v1: the same rule as the Staff app's amber Today line).
//   2. read the owner and admin phones (staff_push_inbox_recipients_v1). None: nothing is claimed, so the next hour tries again.
//   3. claim each gap once (staff_push_claim_v1 with its key). A gap already claimed is never pushed again; new open nights after a date change make a new key.
//   4. one Web Push per new gap to every phone. One retry for a transient answer; a 404 or 410 deletes that subscription.
// The lock screen carries the dates only, never a guest name or an amount.
import type { PushResult } from '../_shared/C_webpush.ts';

export type Sub = { id: string; endpoint: string; p256dh: string; auth: string };
export type Gap = { uid: string; nights: string[]; key: string };
export type Message = { title: string; body: string; url: string; tag: string };
export type BlockDeps = {
  gaps: () => Promise<Gap[] | null>;
  recipients: () => Promise<Sub[] | null>;
  /** staff_alerts: the staff-alerts job is running; it has the stays that arrive within 7 days (Do now). Optional: absent = false. */
  alertsLive?: () => Promise<boolean>;
  /** Today in Manila, YYYY-MM-DD. */
  today?: () => string;
  claim: (key: string) => Promise<boolean | null>;
  push: ((s: Sub, m: Message) => Promise<PushResult>) | null;
  deleteSub: (id: string) => Promise<void>;
  log: (m: string) => void;
};

const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const ISO = /^\d{4}-\d{2}-\d{2}$/;
const day = (iso: string) => `${MON[+iso.slice(5, 7) - 1]} ${+iso.slice(8, 10)}`;
const next = (iso: string) => new Date(Date.parse(iso + 'T00:00:00Z') + 86_400_000).toISOString().slice(0, 10);

/** Runs of consecutive nights as "Dec 26 to 28" (check-in to check-out day), joined with "and". */
export function nightsWords(nights: string[]): string {
  const ns = nights.filter((n) => ISO.test(n)).sort();
  const runs: Array<[string, string]> = [];
  for (const n of ns) { const r = runs[runs.length - 1]; if (r && r[1] === n) r[1] = next(n); else runs.push([n, next(n)]); }
  return runs.map(([a, b]) => (a.slice(0, 7) === b.slice(0, 7) ? `${day(a)} to ${+b.slice(8, 10)}` : `${day(a)} to ${day(b)}`)).join(' and ');
}

export function message(g: Gap): Message {
  const n = g.nights.length;
  return {
    title: 'Block nights on Airbnb',
    body: `A direct stay, ${nightsWords(g.nights)}, is still open on Airbnb. Block ${n === 1 ? 'that night' : 'those nights'} there.`,
    url: './#home', tag: 'airbnb-block:' + g.uid,
  };
}

export async function run(d: BlockDeps): Promise<{ gaps: number; pushed: number; skipped: string }> {
  const gaps = await d.gaps();
  if (gaps === null) return { gaps: 0, pushed: 0, skipped: 'gaps_unreadable' };
  if (!gaps.length) return { gaps: 0, pushed: 0, skipped: 'no_gaps' };
  if (!d.push) return { gaps: gaps.length, pushed: 0, skipped: 'push_not_configured' };
  const subs = await d.recipients();
  if (!subs || !subs.length) return { gaps: gaps.length, pushed: 0, skipped: subs ? 'no_recipients' : 'recipients_unreadable' };
  const soon = d.today && (await d.alertsLive?.() ?? false) ? new Date(Date.parse(d.today() + 'T00:00:00Z') + 7 * 86_400_000).toISOString().slice(0, 10) : null;
  let pushed = 0;
  for (const g of gaps) {
    if (!g || typeof g.key !== 'string' || !Array.isArray(g.nights) || !g.nights.length) continue;
    if (soon && g.nights[0] <= soon) continue; // Do now has it, with repeats
    if ((await d.claim(g.key)) !== true) continue; // already told, or the claim could not be made: no push either way
    const m = message(g);
    for (const s of subs) {
      let r = await d.push(s, m);
      if (!r.ok && r.transient) r = await d.push(s, m);
      if (r.gone) await d.deleteSub(s.id);
      else if (!r.ok) d.log(`airbnb_block push failed: ${r.status}`);
    }
    pushed++;
  }
  return { gaps: gaps.length, pushed, skipped: '' };
}
