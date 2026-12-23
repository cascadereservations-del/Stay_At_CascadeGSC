// deno test --no-check _shared/contact.test.ts
// Lloyd 2026-09-28: the on-ground contact is edited on the dashboard and reaches every guest-facing surface from one row.
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { contactFrom, currentRating, DEFAULT_CONTACT, loadContact, phDisplay, ratingFrom, SEED_RATING } from './cascade-core/contact.ts';
import { factsFor, voiceFor } from './cascade-core/facts.ts';
import { SEED_CARD } from './cascade-core/pricing.ts';
import { accessVerify } from '../messenger-concierge/persona.ts';

Deno.test('app_settings wins, then the env fallback, then the default - field by field', () => {
  assertEquals(contactFrom([{ key: 'onground_name', value: 'Mia' }, { key: 'onground_phone', value: '0917 111 2222' }]), { name: 'Mia', phone: '+63 917 111 2222' }); // stored local form reads in the one tappable format
  assertEquals(contactFrom([{ key: 'onground_phone', value: ' 0917 111 2222 ' }], (k) => (k === 'CASCADE_ONGROUND_NAME' ? 'Env Name' : undefined)), { name: 'Env Name', phone: '+63 917 111 2222' });
  assertEquals(contactFrom(null), DEFAULT_CONTACT);
  assertEquals(contactFrom([{ key: 'onground_name', value: '' }]), DEFAULT_CONTACT); // a cleared field falls back
});

Deno.test('one contact, every surface: FACTS and the door-ask line carry the same name and number', () => {
  const c = { name: 'Mia', phone: '0917 111 2222' };
  const facts = factsFor(SEED_CARD, new Date('2026-09-28T00:00:00Z'), c);
  assertEquals(facts.includes('our on-ground partner Mia, 0917 111 2222'), true);
  assertEquals(facts.includes('{{ONGROUND}}'), false);
  for (const l of ['en', 'tl', 'bis'] as const) assertEquals(accessVerify(l, c).includes('Mia') && accessVerify(l, c).includes('0917 111 2222'), true, l);
});

// SPEC-41 2c (D-296.3): one tappable contact format, "+63 9XX XXX XXXX"; payment numbers are not run through it.
Deno.test('phDisplay: every way the number is typed reads +63 9XX XXX XXXX; a landline or junk is left alone', () => {
  const want = '+63 917 111 2222';
  for (const raw of ['09171112222', '0917 111 2222', '0917-111-2222', ' 0917 111 2222 ', '+63 917 111 2222', '+639171112222', '639171112222', '63 917 111 2222']) assertEquals(phDisplay(raw), want, raw);
  assertEquals(phDisplay('(083) 552 0000'), '(083) 552 0000');
  assertEquals(phDisplay(' ask us '), 'ask us');
  assertEquals(phDisplay('0917 111 222'), '0917 111 222'); // one digit short is never "fixed"
  assertEquals(phDisplay(want), want); // idempotent
});

Deno.test('no name or number is typed in code: the default is empty and FACTS then gives no phone', () => {
  assertEquals(DEFAULT_CONTACT, { name: '', phone: '' });
  assertEquals(/\+63 9\d\d|on-ground partner , /.test(factsFor(SEED_CARD, new Date('2026-12-23T00:00:00Z'), DEFAULT_CONTACT)), false);
});

Deno.test('the Airbnb rating follows app_settings.airbnb_rating, the row the booking site shows; 4.97 from 70 without it', async () => {
  assertEquals(ratingFrom({ score: 4.9, count: 71, sum: 348 }), { stars: '4.90', reviews: 71 });
  assertEquals(ratingFrom('{"score":4.96,"count":72}'), { stars: '4.96', reviews: 72 });
  for (const bad of [undefined, null, 'x', {}, { score: 9, count: 70 }, { score: 4.9, count: 0 }]) assertEquals(ratingFrom(bad), SEED_RATING);
  assertEquals(factsFor(SEED_CARD).includes('4.97 stars from 70 reviews'), true);
  const db = { from: () => ({ select: () => ({ in: () => Promise.resolve({ data: [{ key: 'airbnb_rating', value: { score: 4.95, count: 80 } }] }) }) }) };
  await loadContact(db);
  assertEquals(currentRating(), { stars: '4.95', reviews: 80 });
  const facts = factsFor(SEED_CARD), voice = voiceFor(SEED_CARD);
  assertEquals([facts.includes('4.95 stars from 80 reviews'), voice.includes('verified 4.95-star Airbnb Guest Favorite'), /4\.97/.test(facts + voice)], [true, true, false]);
});

Deno.test('D-478 fix: a reader who is not a verified guest gets no on-ground phone (FACTS and public house rows)', async () => {
  const { factsFor: ff } = await import('./cascade-core/facts.ts');
  const { SEED_CARD: card } = await import('./cascade-core/pricing.ts');
  const { matchHouse } = await import('./cascade-core/house.ts');
  const { ONGROUND_HIDDEN } = await import('./cascade-core/contact.ts');
  const hidden = ff(card, new Date('2026-12-16T00:00:00Z'), null);
  if (/\+63 9\d\d/.test(hidden) || !hidden.includes(ONGROUND_HIDDEN)) throw new Error('phone in FACTS for an unverified reader');
  const row = { topic: 'emergency', title: 'Emergency', body: 'Call Mia (+63 917 111 2222).', publicBody: `Call ${ONGROUND_HIDDEN}.`, keywords: ['emergency'], tier: 'public' as const };
  if (matchHouse([row], 'emergency please', 'public').rows[0].body.includes('+63')) throw new Error('phone in a public row');
  if (!matchHouse([row], 'emergency please', 'guest').rows[0].body.includes('+63')) throw new Error('verified guest lost the phone');
});
