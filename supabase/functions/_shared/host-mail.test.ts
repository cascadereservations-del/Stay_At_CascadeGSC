import { assert, assertEquals } from 'jsr:@std/assert@1';
import { arrivalMail, mailHost, receiptMail, type ReceiptFacts } from './host-mail.ts';

const ID = '7c41a9e2-1111-4111-8111-111111111111';
const base: ReceiptFacts = { bookingId: ID, guest: 'Ana\nCruz', checkin: '2027-01-03', checkout: '2027-01-06', expected: 5073, read: 5073, reference: '100234', channel: 'GCash', verdict: '⚖️ Amount matches', reused: false };

Deno.test('receipt mail: who, the stay, expected and read amounts, and one signed-in link; no image link', () => {
  const m = receiptMail(base);
  assertEquals(m.subject, 'Receipt from Ana Cruz, Jan 3 to Jan 6');
  assert(m.message.includes('Expected: ₱5,073') && m.message.includes('Amount on the receipt: ₱5,073 by GCash') && m.message.includes('Reference: 100234'));
  assert(m.message.includes(`#/bookings/direct/${ID}`) && m.message.includes('DIR-7C41A9E2'));
  assertEquals(m.message.match(/https?:/g)!.length, 1);
  assert(!/storage|token=|signed/i.test(m.message) && !m.message.includes('already used'));
});
Deno.test('receipt mail: an unreadable receipt says so; a reused one warns', () => {
  const m = receiptMail({ ...base, read: null, reference: null, channel: null, verdict: null, reused: true });
  assert(m.message.includes('could not be read') && m.message.includes('already used on another booking') && !m.message.includes('Reference:'));
});
Deno.test('arrival mail: names and which IDs came, never the photo, ID type or phone; nothing saved means no mail', () => {
  const f = { ref: 'E9200001', guest: 'Ben Cruz', checkin: '2026-10-17', checkout: '2026-10-19', people: [{ name: 'Ben Cruz', ok: true, photo: true }, { name: 'Ana Cruz', ok: true, photo: false }, { name: 'Cy', ok: false, photo: false }] };
  const m = arrivalMail(f)!;
  assert(m.subject.startsWith('IDs from Ben Cruz') && m.message.includes('sent 1 ID photo before') && m.message.includes('Ana Cruz: name only') && m.message.includes('Not saved: Cy'));
  assert(!/https?:|passport|licen[cs]e|(?:\+63|\b0)9\d{9}/i.test(m.message));
  assertEquals(arrivalMail({ ...f, people: [{ name: 'Cy', ok: false, photo: false }] }), null);
});
Deno.test('mailHost: first host address, never throws, a relay refusal is false', async () => {
  const real = globalThis.fetch, err = console.error, sent: Array<Record<string, string>> = []; console.error = () => {};
  const db = { from: () => ({ select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: { value: 'host@example.com, b@example.com' } }) }) }) }) };
  Deno.env.set('EMAIL_RELAY_URL', 'https://relay.test'); Deno.env.set('EMAIL_RELAY_TOKEN', 't');
  try {
    globalThis.fetch = ((_u: string, i: RequestInit) => { sent.push(JSON.parse(String(i.body))); return Promise.resolve(new Response('{"result":"success"}')); }) as typeof fetch;
    assertEquals(await mailHost(db, receiptMail(base), 't'), true); assertEquals([sent[0].action, sent[0].guest_email], ['guestMessage', 'host@example.com']);
    globalThis.fetch = (() => Promise.resolve(new Response('{"result":"error"}'))) as typeof fetch; assertEquals(await mailHost(db, receiptMail(base), 't'), false);
    globalThis.fetch = (() => Promise.reject(new Error('down'))) as typeof fetch; assertEquals(await mailHost(db, receiptMail(base), 't'), false);
    assertEquals(await mailHost(db, null, 't'), false);
  } finally { globalThis.fetch = real; console.error = err; Deno.env.delete('EMAIL_RELAY_URL'); Deno.env.delete('EMAIL_RELAY_TOKEN'); }
});
