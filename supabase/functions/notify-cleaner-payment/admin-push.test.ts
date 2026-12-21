// deno test --no-check notify-cleaner-payment/admin-push.test.ts
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { type AdminPushDeps, type AdminSub, fallbackText, notifyAdmins, PAY_ASK_TITLE, payAskBody, replayStep, requesterName } from './admin-push.ts';
import type { PushResult } from '../_shared/C_webpush.ts';

const sub = (n: number): AdminSub => ({ id: `s${n}`, endpoint: `https://fcm.googleapis.com/fcm/send/zz${n}`, p256dh: 'k', auth: 'a' });
const OK: PushResult = { ok: true, status: 201, gone: false, transient: false };
const GONE: PushResult = { ok: false, status: 410, gone: true, transient: false };
const BUSY: PushResult = { ok: false, status: 503, gone: false, transient: true };
const DENIED: PushResult = { ok: false, status: 403, gone: false, transient: false };
const REQ = { id: '00000000-0000-4000-8000-00000000r5aa', ref: 'R5AA0001', name: 'Zz Supplies' };

function world(o: { claim?: boolean | null; subs?: AdminSub[] | null; answers?: Record<string, PushResult[]>; vapid?: boolean; tgOk?: boolean } = {}) {
  const calls: string[] = [];
  const answers = o.answers ?? {};
  const d: AdminPushDeps = {
    claim: async (k) => { calls.push(`claim:${k}`); return o.claim === undefined ? true : o.claim; },
    recipients: async () => { calls.push('recipients'); return o.subs === undefined ? [sub(1)] : o.subs; },
    push: o.vapid === false ? null : async (s, m) => {
      calls.push(`push:${s.id}:${m.title}|${m.body}|${m.url}|${m.tag}`);
      const q = answers[s.id] ?? [OK];
      return q.length > 1 ? q.shift()! : q[0];
    },
    deleteSub: async (id) => { calls.push(`delete:${id}`); },
    touchSub: async (id) => { calls.push(`touch:${id}`); },
    telegram: async (text) => { calls.push(`tg:${text}`); return o.tgOk !== false; },
    log: (m) => calls.push(`log:${m}`),
  };
  return { d, calls };
}

Deno.test('every owner/admin phone gets the push, claimed once by request id; no Telegram line when a phone got it', async () => {
  const w = world({ subs: [sub(1), sub(2)] });
  const out = await notifyAdmins(REQ, w.d);
  assertEquals(out, { claimed: 'yes', push: { sent: 2, gone: 0, failed: 0, subscriptions: 2 }, telegram: 'skipped' });
  assertEquals(w.calls[0], `claim:payreq:${REQ.id}`);
  assertEquals(w.calls.filter((c) => c.startsWith('push:')).length, 2);
  assertEquals(w.calls.includes('touch:s1') && w.calls.includes('touch:s2'), true);
  assertEquals(w.calls.some((c) => c.startsWith('tg:')), false);
});

Deno.test('the lock screen names the requester by display name and carries no amount', async () => {
  const w = world();
  await notifyAdmins(REQ, w.d);
  assertEquals(w.calls.find((c) => c.startsWith('push:')), `push:s1:${PAY_ASK_TITLE}|Zz Supplies sent a payment request. Open Cascade Staff to pay.|./#home|cascade-payreq-R5AA0001`);
  assertEquals(/₱|\d/.test(payAskBody('Zz Supplies')), false);
  assertEquals(requesterName('  Zz\n Supplies  '), 'Zz Supplies');
  assertEquals(requesterName(''), 'A staff member');
});

Deno.test('a retry of the same request (already claimed) sends nothing, not even the Telegram line', async () => {
  const w = world({ claim: false });
  const out = await notifyAdmins(REQ, w.d);
  assertEquals(out.claimed, 'already');
  assertEquals(out.telegram, 'skipped');
  assertEquals(w.calls, [`claim:payreq:${REQ.id}`]);
});

Deno.test('404/410 prunes the subscription; a transient answer is retried once; a refusal counts as failed', async () => {
  const w = world({ subs: [sub(1), sub(2), sub(3)], answers: { s1: [GONE], s2: [BUSY, OK], s3: [BUSY, BUSY] } });
  const out = await notifyAdmins(REQ, w.d);
  assertEquals(out.push, { sent: 1, gone: 1, failed: 1, subscriptions: 3 });
  assertEquals(w.calls.includes('delete:s1'), true);
  assertEquals(w.calls.filter((c) => c.startsWith('push:s2')).length, 2);
  assertEquals(w.calls.filter((c) => c.startsWith('push:s3')).length, 2);
  assertEquals(out.telegram, 'skipped');
  const v = world({ subs: [sub(4)], answers: { s4: [DENIED] } });
  assertEquals((await notifyAdmins(REQ, v.d)).push.failed, 1);
});

Deno.test('no phone got it: the Telegram backup line goes under the Finance card', async () => {
  for (const o of [{ subs: [] as AdminSub[] }, { subs: [sub(1)], answers: { s1: [GONE] } }, { vapid: false }, { subs: null }]) {
    const w = world(o);
    const out = await notifyAdmins(REQ, w.d);
    assertEquals(out.telegram, 'sent');
    assertEquals(w.calls.filter((c) => c.startsWith('tg:')), [`tg:${fallbackText('Zz Supplies', 'R5AA0001')}`]);
  }
});

Deno.test('a claim that cannot be read pushes nothing (no double push risk) and Telegram carries it', async () => {
  const w = world({ claim: null });
  const out = await notifyAdmins(REQ, w.d);
  assertEquals(out.claimed, 'unknown');
  assertEquals(w.calls.some((c) => c.startsWith('push:') || c === 'recipients'), false);
  assertEquals(out.telegram, 'sent');
});

Deno.test('a failed Telegram line is reported, never thrown', async () => {
  const w = world({ subs: [], tgOk: false });
  const out = await notifyAdmins(REQ, w.d);
  assertEquals(out.telegram, 'failed');
  assertEquals(w.calls.some((c) => c.startsWith('log:')), true);
});

Deno.test('review fix: a replay of a request that still waits tells the admins; one that moved on, or never got its card, does not take this path', () => {
  assertEquals(replayStep({ replay: true, status: 'requested', finance_message_id: 4242 }), 'notify');
  assertEquals(replayStep({ replay: true, status: 'requested', finance_message_id: null }), 'continue'); // the card was never posted: whole flow
  assertEquals(replayStep({ replay: true, status: 'paying', finance_message_id: 4242 }), 'done');
  assertEquals(replayStep({ replay: true, status: 'paid', finance_message_id: 4242 }), 'done');
  assertEquals(replayStep({ replay: true, status: 'cancelled', finance_message_id: null }), 'done');
  assertEquals(replayStep({ status: 'requested', finance_message_id: null }), 'continue'); // a new request
  assertEquals(replayStep(null), 'continue');
});

Deno.test('review fix: replay after a first try that stopped before the push still pushes once; a second replay sends nothing', async () => {
  let claimed = false;
  const w = world({ subs: [sub(1)] });
  w.d.claim = async (k) => { w.calls.push(`claim:${k}`); if (claimed) return false; claimed = true; return true; };
  assertEquals(replayStep({ replay: true, status: 'requested', finance_message_id: 4242 }), 'notify');
  const first = await notifyAdmins(REQ, w.d);
  assertEquals(first, { claimed: 'yes', push: { sent: 1, gone: 0, failed: 0, subscriptions: 1 }, telegram: 'skipped' });
  const again = await notifyAdmins(REQ, w.d);
  assertEquals(again, { claimed: 'already', push: { sent: 0, gone: 0, failed: 0, subscriptions: 0 }, telegram: 'skipped' });
  assertEquals(w.calls.filter((c) => c.startsWith('push:')).length, 1);
  assertEquals(w.calls.some((c) => c.startsWith('tg:')), false);
});
