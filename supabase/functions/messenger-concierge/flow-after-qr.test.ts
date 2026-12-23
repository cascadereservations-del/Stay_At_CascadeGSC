// deno test --no-check -A messenger-concierge/flow-after-qr.test.ts
// SPEC-31 (REVIEW-bot-2026-09-26 F1-F3, F16): every turn after the QR, through the real handle() with the probe effects and
// an in-memory db. No model is called on these paths - that is the point: code owns them.
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { paymentReply, type Flow } from './booking.ts';
import { lintReply } from './voice.ts';
import { SITE_URL } from '../_shared/cascade-core/facts.ts';

// index.ts serves on import; the test only needs handle().
(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, probeEffects } = await import('./index.ts');

const now = new Date('2026-09-26T04:00:00Z');
const ago = (h: number) => new Date(now.getTime() - h * 3_600_000).toISOString();
const flow = (over: Partial<Flow> = {}): Flow => ({ step: 'await_receipt', checkin: '2026-10-20', checkout: '2026-10-22', pax: 2, name: 'Ben Munez', phone: '09171234567', email: 'ben@example.com',
  lang: 'en', booking_id: 'b1', ref: 'DIR-1', deposit: 3382, total: 3382, hold: true, hold_expires_at: ago(-23), receipt_token: 't', receipt_expires_at: ago(-23), started_at: ago(2), updated_at: ago(1), ...over });

type Call = { fx: string; text?: string; detail?: any };
// deno-lint-ignore no-explicit-any
function fakeDb(row: any) {
  const writes: Array<{ table: string; op: string; v: any }> = [];
  const q = (table: string): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: [], error: null });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve({ data: table === 'concierge_threads' ? row : null, error: null });
    if (k === 'upsert' || k === 'insert' || k === 'update') return (v: any) => { writes.push({ table, op: String(k), v }); return q(table); };
    return () => q(table);
  } });
  return { db: { from: q }, writes };
}
async function turn(bf: Flow | null, message: Record<string, unknown>, history: string[] = ['Hi']) {
  const row = { psid: 'probe:t1', guest_name: 'Ben', human_until: null, bot_turns: 1, last_risk: null, last_mid: null, booking_flow: bf,
    history: history.flatMap((t, i) => [{ role: 'guest', text: t, at: ago(3 - i * 0.1) }, { role: 'bot', text: 'Thank you. I am Cassy, noted.', at: ago(3 - i * 0.1) }]) };
  const { db, writes } = fakeDb(row);
  const calls: Call[] = [];
  await handle(db as any, { sender: { id: 'probe:t1' }, recipient: { id: 'page' }, message: { mid: 'm-' + Math.random(), ...message } }, 'auto', probeEffects(calls as any, 'Ben', now), now);
  const saved = writes.find((w) => w.table === 'concierge_threads' && w.op === 'upsert')?.v;
  return { reply: calls.filter((c) => c.fx === 'send').map((c) => c.text).join('\n\n'), calls, saved };
}
const image = { attachments: [{ type: 'image', payload: { url: 'https://example.invalid/r.jpg' } }] };

Deno.test('SPEC-31 s1: "cancel po" during the hold - host card with the ref, flow cancel_requested, no link', async () => {
  const r = await turn(flow(), { text: 'cancel po, change of plans' });
  assertEquals(r.saved.booking_flow.step, 'cancel_requested');
  const h = r.calls.filter((c) => c.fx === 'handoff');
  assertEquals(h.length, 1);
  assertEquals(h[0].detail.risk, 'cancellation');
  assertEquals(h[0].detail.note.includes('DIR-1'), true);
  assertEquals(/release the hold|ire-release|i-release/.test(r.reply), true);
  assertEquals(r.reply.includes(SITE_URL), false);
  assertEquals(/we'?ll cancel|cancelled for you/i.test(r.reply), false);
});

Deno.test('SPEC-31 s1: a date in the cancel message is a change request', async () => {
  const r = await turn(flow(), { text: 'change of plans, can we do Oct 28 to 30 instead?' });
  assertEquals(/passed the change/.test(r.reply), true);
  assertEquals(lintReply(r.reply, 'change of plans, can we do Oct 28 to 30 instead?'), []);
  assertEquals(r.calls.find((c) => c.fx === 'handoff')!.detail.note.includes('change requested'), true);
});

Deno.test('SPEC-31 s1: after the receipt the cancel line never says nothing is charged', async () => {
  const r = await turn(flow({ step: 'receipt_sent' }), { text: 'cancel my booking po' });
  assertEquals(/nothing is charged/.test(r.reply), false);
  assertEquals(/go over your payment/.test(r.reply), true);
});

Deno.test('SPEC-31 s2: "paid na po?" after the receipt - Yes po (D-258: English), the receipt, one payment card, lint clean', async () => {
  const r = await turn(flow({ step: 'receipt_sent', lang: 'tl' }), { text: 'Paid na po, received niyo na po ba?' });
  assertEquals(/^(Yes|Opo)( po)?, Ben/.test(r.reply), true, r.reply); // 2026-12-16: a Taglish guest's leading "Yes," reads "Opo," (taglishTouch). 2026-12-15: English-first; a Taglish turn now settles to English
  assertEquals(/receipt/.test(r.reply), true);
  assertEquals(/personally verify/.test(r.reply), false);
  assertEquals(lintReply(r.reply, 'Paid na po, received niyo na po ba?'), []);
  assertEquals(r.calls.filter((c) => c.fx === 'handoff').map((c) => c.detail.risk), ['payment']);
});

Deno.test('SPEC-31 s2: a paid claim with no image yet asks for the screenshot and names the ref', async () => {
  const r = await turn(flow(), { text: 'I sent the GCash payment already, please confirm' });
  assertEquals(/screenshot/.test(r.reply) && r.reply.includes('DIR-1'), true);
  assertEquals(lintReply(r.reply, 'I sent the GCash payment already, please confirm'), []);
});

Deno.test('SPEC-33 s2: after a decline a "paid na" gets the await_receipt line, not "your receipt is with us"; the decline lines are clean', async () => {
  const r = await turn(flow({ step: 'receipt_declined', photo_at: ago(2) }), { text: 'I sent the GCash payment already, please confirm' });
  assertEquals(/screenshot/.test(r.reply) && r.reply.includes('DIR-1'), true);
  assertEquals(/is with us/.test(r.reply), false);
  assertEquals(r.calls.filter((c) => c.fx === 'handoff').map((c) => c.detail.risk), ['payment']);
  assertEquals(r.saved?.booking_flow?.step, 'receipt_declined'); // the slot flow never restarts on a declined booking
  const { declineLine } = await import('../_shared/cascade-core/messenger.ts');
  for (const l of ['en', 'tl', 'bis']) {
    const t = declineLine('Ben Munez', 'DIR-1', l);
    assertEquals(t.startsWith('Ben, ') && t.includes('DIR-1'), true);
    assertEquals(lintReply(t), []);
  }
});

Deno.test('SPEC-31 s3: a photo after the hold lapsed is a receipt for the host to match, not the sales link', async () => {
  const lapsed = flow({ updated_at: ago(25), hold_expires_at: ago(1), receipt_expires_at: ago(1) });
  const r = await turn(lapsed, image);
  assertEquals(/match it|ima-match|i-match/.test(r.reply), true);
  assertEquals(r.reply.includes(SITE_URL), false);
  const h = r.calls.find((c) => c.fx === 'handoff')!;
  assertEquals([h.detail.risk, h.detail.note.includes('DIR-1'), /lapsed/.test(h.detail.note)], ['payment', true, true]);
  assertEquals([r.saved.booking_flow.step, !!r.saved.booking_flow.photo_at, r.saved.booking_flow.updated_at], ['await_receipt', true, lapsed.updated_at]);
  // ...and a "paid na" after it hears that the photo is with us
  const again = await turn(r.saved.booking_flow, { text: "nabayaran ko na po kahapon" });
  assertEquals(/^Yes( po)?, Ben, your receipt/.test(again.reply), true);
});

Deno.test('SPEC-31 s3: a photo with no booking but payment talk gets the stray line; any other photo keeps the brochure', async () => {
  const paid = await turn(null, image, ['Hi', 'nasend ko na po yung bayad']);
  assertEquals(/match it|ima-match/.test(paid.reply), true);
  assertEquals(paid.calls.find((c) => c.fx === 'handoff')!.detail.note.startsWith('No booking'), true);
  const plain = await turn(null, image, ['Hi']);
  assertEquals(plain.reply.includes(SITE_URL), true);
  assertEquals(plain.calls.some((c) => c.fx === 'handoff'), false);
  assertEquals(plain.calls.find((c) => c.fx === 'ops')!.text!.includes('attachment'), true);
});

Deno.test('SPEC-31 s6: a request with no hold is yours as soon as the payment arrives, far ahead or inside 5 days (s138: never "near")', () => {
  const at = new Date('2026-09-26T04:00:00Z');
  const far = paymentReply(flow({ checkin: '2026-11-05', checkout: '2026-11-07', deposit: 3382, hold: false, hold_expires_at: null }), 'Ben', SITE_URL, at);
  assertEquals(/near|Malapit na|Duol na/.test(far), false);
  assertEquals(far.includes('yours as soon as your payment arrives'), true);
  const soon = paymentReply(flow({ checkin: '2026-09-28', checkout: '2026-09-30', deposit: 3382, hold: false, hold_expires_at: null }), 'Ben', SITE_URL, at);
  assertEquals([/As your stay is near|near/.test(soon), soon.includes('yours as soon as your payment arrives')], [false, true]);
});

Deno.test('SPEC-31 s6 / s138: the probe submit mirrors submit-booking - a hold only 5+ days out, the full amount either way, 24 h upload', async () => {
  const calls: Call[] = [];
  const fx = probeEffects(calls as any, 'Ben', now);
  const base = { step: 'confirm', checkin: '2026-11-05', checkout: '2026-11-07', pax: 2, lang: 'en', started_at: ago(1), updated_at: ago(1) } as Flow;
  const far = (await fx.submit({ ...base, pay_full: true }, { guest_name: 'Ben' } as any, 'p')).flow;
  const near = (await fx.submit({ ...base, checkin: '2026-09-28', checkout: '2026-09-30', pay_full: true }, { guest_name: 'Ben' } as any, 'p')).flow;
  assertEquals([far.hold, !!far.hold_expires_at, far.deposit, far.total], [true, true, 3382, 3382]);
  assertEquals([near.hold, near.hold_expires_at, near.deposit, Date.parse(near.receipt_expires_at!) - now.getTime()], [false, null, near.total, 24 * 3_600_000]);
});

Deno.test('D-258: "How do I pay?" before any dates gets the GCash QR and one line, the name once, no promise of a later QR', async () => {
  const r = await turn(flow({ step: 'dates', checkin: undefined, checkout: undefined, booking_id: undefined, ref: undefined, deposit: undefined, total: undefined, hold: undefined, hold_expires_at: undefined, receipt_token: undefined, receipt_expires_at: undefined }), { text: 'How do I pay?' });
  assertEquals(r.calls.filter((c) => c.fx === 'qr').length, 1);
  assertEquals((r.reply.match(/\bBen\b/g) ?? []).length, 1);
  assertEquals(/QR below/.test(r.reply) && /check-in and check-out dates/.test(r.reply), true);
  assertEquals(/will send you a QR/i.test(r.reply), false);
  assertEquals(/Cascades, registered to Marifel/.test(r.reply), true); // the promise line rides under the QR
  assertEquals(lintReply(r.reply.split('\n\n')[0], 'How do I pay?'), []);
});

Deno.test('D-258: "paano magbayad?" with dates held gets the QR, English with one po, and only the next ask of the flow', async () => {
  const r = await turn(flow({ step: 'offer', lang: 'tl', booking_id: undefined, ref: undefined, deposit: undefined, total: undefined, hold: undefined, hold_expires_at: undefined, receipt_token: undefined, receipt_expires_at: undefined }), { text: 'paano po magbayad?' });
  assertEquals(r.calls.filter((c) => c.fx === 'qr').length, 1);
  assertEquals(/^Ben, you may pay po by GCash/.test(r.reply), true);
  assertEquals(/I-hold na po ba namin ang dates/.test(r.reply), true);
  assertEquals((r.reply.match(/\bBen\b/g) ?? []).length, 1);
});

Deno.test('D-258: the pay-how lines pass the golden voice rules (R3 care, R6 contracted, at most 2 po with the promise line)', async () => {
  const { isCold } = await import('./voice.ts');
  const { payHowReply, paymentPromise } = await import('./booking.ts');
  const a = payHowReply(null, 'Ben', 'en');
  const t = payHowReply(flow({ step: 'offer', lang: 'tl' }), 'Ben', 'tl');
  // golden-score UNCONTRACTED_RE, over the line AND the account-name line that rides under the QR (both are one scored reply)
  const UNCONTRACTED = /(?<!\b(?:for|to|of|with|from) )\b(we|you|they) (will|are|would)\b|\b(it|that|there) is\b|\bdo not\b|\bdoes not\b|\bcannot\b/i;
  for (const x of [a, t]) { assertEquals(isCold(x), false); assertEquals(UNCONTRACTED.test(x + '\n\n' + paymentPromise('en')), false); }
  assertEquals(((t + '\n\n' + paymentPromise('tl')).match(/\bpo\b/g) ?? []).length <= 2, true);
});

Deno.test('D-258: a new booking on a thread the bot answered minutes ago does not greet again', async () => {
  const r = await turn(null, { text: 'Can I book Dec 1 to 3 for 2 guests?' }, ['paid na po?']);
  assertEquals(/thank you for reaching out/i.test(r.reply), false);
  assertEquals(/^Hi\b/.test(r.reply), false);
});

Deno.test('D-269: "Is party allowed?" is answered from FACTS and the host still gets the card (live 2026-09-27: handoff line only)', async () => {
  const r = await turn(null, { text: 'Is party allowed?' });
  assertEquals(/parties or events/.test(r.reply), true);
  assertEquals(/request our host would love/.test(r.reply), false);
  assertEquals(r.calls.filter((c) => c.fx === 'handoff').length, 1);
});

// ---- SPEC-39 (session 72): the one-step card and QR (3.6b), the signed initial message (D-300.1), D-300.2 under a thanks ----
Deno.test('SPEC-39 3.6b: the details turn sends the card with the hold, then the QR for the full amount, then the account line - one step', async () => {
  const at = flow({ step: 'contact', name: 'Ben Munez', phone: '09171234567', email: undefined, booking_id: undefined, ref: undefined, deposit: undefined, total: undefined, hold: undefined, hold_expires_at: undefined, receipt_token: undefined, receipt_expires_at: undefined });
  const r = await turn(at, { text: 'ben@example.com' });
  assertEquals(r.calls.map((c) => c.fx), ['submit', 'send', 'qr', 'send']);
  assertEquals(r.calls.find((c) => c.fx === 'qr')!.detail.amount, 3382); // s138: the whole stay
  const card = r.calls.filter((c) => c.fx === 'send')[0].text!;
  for (const k of ['👤 Ben Munez', 'reference DIR-PROBE', '⏳ Held for you for 24 hours', '0956 011 5744', 'QR below']) assertEquals(card.includes(k), true, k);
  assertEquals(/fee" or "full|Cassy, Cascade Concierge/.test(card), false);
  assertEquals(/Cascades, registered to Marifel/.test(r.calls.filter((c) => c.fx === 'send')[1].text!), true);
  assertEquals(r.saved.booking_flow.step, 'await_receipt');
  assertEquals(['brisk', 'warm', 'gentle'].includes(r.saved.booking_flow.tone), true);
});

Deno.test('SPEC-39 3.6b: after the QR there is no fee or full choice - no second QR, no amend; "ok" is acknowledged (s138)', async () => {
  const r = await turn(flow(), { text: 'full na lang po' });
  assertEquals([r.calls.some((c) => c.fx === 'qr'), r.calls.some((c) => c.fx === 'amend')], [false, false]);
  const ok = await turn(flow(), { text: 'ok' });
  assertEquals([ok.calls.some((c) => c.fx === 'qr'), /already carries the ₱3,382 payment/.test(ok.reply)], [false, true]);
  // a corrected count re-shows the card, reaches the booking, and sends no QR
  const pax = await turn(flow(), { text: 'make it 3 guests po' });
  assertEquals([pax.calls.some((c) => c.fx === 'qr'), pax.calls.find((c) => c.fx === 'amend')?.detail.pax, /3 guests/.test(pax.reply)], [false, 3, true]);
});

Deno.test('SPEC-39 D-300.1: the flow first reply of a new conversation is signed; inside 12 h nothing is', async () => {
  const fresh = await turn(null, { text: 'Hi, is Nov 17 to 19 available? 2 adults' }, []);
  assertEquals(fresh.reply.endsWith('\n\nCassy, Cascade Concierge'), true, fresh.reply);
  assertEquals(/digital concierge|I'?m Cassy/.test(fresh.reply), false);
  assertEquals(fresh.reply.includes(SITE_URL), false);
  const later = await turn(null, { text: 'Hi, is Nov 17 to 19 available? 2 adults' });
  assertEquals(later.reply.includes('Cassy, Cascade Concierge'), false);
  // "are you a bot?" as the very first message is the initial message, so it is signed too (D-300.1, no exception)
  const bot = await turn(null, { text: 'are you a bot?' }, []);
  assertEquals([/our host and the team/.test(bot.reply), bot.reply.endsWith('Cassy, Cascade Concierge')], [true, true]);
  assertEquals((await turn(null, { text: 'are you a bot?' })).reply.includes('Cascade Concierge'), false);
});

Deno.test('SPEC-39 D-300.2: a thanks is closed with no link and no dates nudge', async () => {
  const r = await turn(null, { text: 'Thanks and God bless' });
  assertEquals(r.reply.includes(SITE_URL) || /preferred dates/i.test(r.reply), false);
  assertEquals(/pleasure|welcome|Salamat/i.test(r.reply), true);
});

// ---- SPEC-39 audit fixes (session 72) ----
Deno.test('SPEC-39 audit: a returning guest after 12 h is signed on the flow path; inside 12 h not', async () => {
  const back = await turn(null, { text: 'Hi, is Nov 17 to 19 available? 2 adults' }, ['Hi']);
  assertEquals(back.reply.includes('Cassy, Cascade Concierge'), false); // the bot replied 3 h ago
  const row = { psid: 'probe:t1', guest_name: 'Ben', human_until: null, bot_turns: 1, last_risk: null, last_mid: null, booking_flow: null,
    history: [{ role: 'guest', text: 'Hi', at: ago(14) }, { role: 'bot', text: 'Hello, Ben.', at: ago(14) }] };
  const { db } = fakeDb(row);
  const calls: Call[] = [];
  await handle(db as any, { sender: { id: 'probe:t1' }, recipient: { id: 'page' }, message: { mid: 'm-back', text: 'Hi, is Nov 17 to 19 available? 2 adults' } }, 'auto', probeEffects(calls as any, 'Ben', now), now);
  const reply = calls.filter((c) => c.fx === 'send').map((c) => c.text).join('\n\n');
  assertEquals(reply.endsWith('\n\nCassy, Cascade Concierge'), true, reply);
});

Deno.test('SPEC-39 audit: the children split follows the Messenger marker, so the cards show it', async () => {
  const { submitNotes } = await import('./index.ts');
  const { siteNotes } = await import('../_shared/cascade-core/inquiry.ts');
  const n = submitNotes('p1', flow({ pax: 3, children: 1 }));
  assertEquals(n, 'via Messenger (psid p1) · 2 adults, 1 child');
  assertEquals(siteNotes(n), '2 adults, 1 child'); // the separator is not shown
  const { financeCard } = await import('../_shared/cascade-core/inquiry.ts');
  const view = { id: '00000000-1111-4222-8333-444455556666', ref: 'DIR-T1', guest_name: 'Ana Cruz', guest_email: 'ana@example.com', guest_phone: '09171234567', checkin_date: '2026-11-17', checkout_date: '2026-11-19',
    nights: 2, pax: 3, total_amount: 3382, deposit_amount: 1691, notes: n, submitted_at: '2026-10-04T14:40:00Z', status: 'pending', has_receipt: false, hold_expires_at: null, held_by: null, held_at: null, conflict: false };
  // deno-lint-ignore no-explicit-any
  const text = financeCard(view as any, { lastMessage: siteNotes(n) });
  assertEquals(text.includes('Guest wrote: "2 adults, 1 child"'), true, text);
  assertEquals(/"·|psid/.test(text), false, text);
  assertEquals(submitNotes('p1', flow()), 'via Messenger (psid p1)');
});
