// r5 (round 5, Staff app 3.9.0): every owner and admin hears about a new payment request in the app first, Telegram is the backup.
// After the Finance card is posted, notify-cleaner-payment calls notifyAdmins once per request (and again on a replay of a request that still
// waits, see replayStep; the claim keeps that from pushing twice):
//   1. claim "payreq:<request id>" once (staff_push_claim_v1): a retry of the same request never pushes twice;
//   2. Web Push to every owner/admin phone (staff_push_role_recipients_v1: phones holding the notices topic, or inbox for owner/admin),
//      never to the person who asked. One retry for a transient answer (429, 5xx, no answer), none after that; a 404 or 410 deletes the subscription.
//   3. no phone got it (no subscription, every push failed, or the claim could not be read): one Telegram line under the Finance card.
// The lock-screen text names the requester by account display name and carries no amount. Everything arrives through AdminPushDeps,
// so the order of events is unit-tested without a network.
import type { PushResult } from '../_shared/C_webpush.ts';

export type AdminSub = { id: string; endpoint: string; p256dh: string; auth: string };
export type PushMessage = { title: string; body: string; url: string; tag: string };

export type AdminPushDeps = {
  /** true the first time the key is claimed, false after, null when the claim could not be read. */
  claim: (key: string) => Promise<boolean | null>;
  /** owner/admin phones; null when the read failed. */
  recipients: () => Promise<AdminSub[] | null>;
  /** null when the VAPID secrets are not set: push is skipped and Telegram carries it. */
  push: ((s: AdminSub, m: PushMessage) => Promise<PushResult>) | null;
  deleteSub: (id: string) => Promise<void>;
  touchSub: (id: string) => Promise<void>;
  /** one plain-text Telegram line (no parse_mode); resolves true when Telegram accepted it. */
  telegram: (text: string) => Promise<boolean>;
  log: (msg: string) => void;
};

export type AdminPushOutcome = {
  claimed: 'yes' | 'already' | 'unknown';
  push: { sent: number; gone: number; failed: number; subscriptions: number };
  telegram: 'sent' | 'failed' | 'skipped';
};

export const PAY_ASK_TITLE = 'Payment request';

/** The account display name, cleaned to one short line; "A staff member" when there is none. */
export function requesterName(name: unknown): string {
  const n = typeof name === 'string' ? name.replace(/\s+/g, ' ').trim().slice(0, 60) : '';
  return n || 'A staff member';
}

/** Lock-screen line: who asked, never the amount. */
export function payAskBody(name: string): string {
  return `${requesterName(name)} sent a payment request. Open Cascade Staff to pay.`;
}

/** The Telegram backup line, posted under the Finance card when no owner/admin phone got the push. */
export function fallbackText(name: string, ref: string): string {
  return `No owner or admin phone got the app alert for ${requesterName(name)}'s payment request (Ref CASCADE-${ref}). The card above is the request.`;
}

/**
 * r5 review fix: what a create answer asks of the poster when it is a replay (the same idempotency key again).
 *   'continue' not a replay, or a replay whose Finance card was never posted: run the whole flow (card, OPS, admins).
 *   'notify'   a replay of a request that still waits (status 'requested') and whose card is up: tell the admins again. The payreq:<id>
 *              claim makes this a no-op when they were already told, and a push when the first try stopped before it.
 *   'done'     the request moved on (paying, paid, cancelled): nothing is sent.
 */
export function replayStep(c: { replay?: unknown; finance_message_id?: unknown; status?: unknown } | null | undefined): 'continue' | 'notify' | 'done' {
  if (!c || c.replay !== true) return 'continue';
  if (c.status !== 'requested') return 'done';
  return c.finance_message_id ? 'notify' : 'continue';
}

export async function notifyAdmins(r: { id: string; ref: string; name: string }, d: AdminPushDeps): Promise<AdminPushOutcome> {
  const push = { sent: 0, gone: 0, failed: 0, subscriptions: 0 };
  let claimed: AdminPushOutcome['claimed'] = 'unknown';
  try {
    const c = await d.claim(`payreq:${r.id}`);
    claimed = c === true ? 'yes' : c === false ? 'already' : 'unknown';
  } catch (e) {
    d.log(`pay ask push: claim threw (${String((e as Error)?.message ?? e).slice(0, 80)})`);
  }
  // Someone already told the admins about this request (a retry): nothing again, not even the Telegram line.
  if (claimed === 'already') return { claimed, push, telegram: 'skipped' };

  const send = d.push;
  if (claimed === 'yes' && send) {
    try {
      const subs = (await d.recipients()) ?? [];
      push.subscriptions = subs.length;
      const message: PushMessage = { title: PAY_ASK_TITLE, body: payAskBody(r.name), url: './#home', tag: `cascade-payreq-${r.ref}` };
      for (const s of subs) {
        try {
          let res = await send(s, message);
          if (!res.ok && res.transient) res = await send(s, message); // one retry, never more
          if (res.ok) { push.sent++; await d.touchSub(s.id); }
          else if (res.gone) { push.gone++; await d.deleteSub(s.id); }
          else push.failed++;
        } catch { push.failed++; }
      }
    } catch (e) {
      d.log(`pay ask push: push step threw (${String((e as Error)?.message ?? e).slice(0, 80)})`);
    }
  }

  let telegram: AdminPushOutcome['telegram'] = 'skipped';
  if (push.sent === 0) {
    try { telegram = (await d.telegram(fallbackText(r.name, r.ref))) ? 'sent' : 'failed'; }
    catch { telegram = 'failed'; }
    if (telegram === 'failed') d.log('pay ask push: no phone got it and the Telegram backup line failed');
  }
  return { claimed, push, telegram };
}
