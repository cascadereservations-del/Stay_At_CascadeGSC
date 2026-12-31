// Faults of the real Messenger test of 2026-12-31.
import { assert, assertEquals, assertFalse } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { cardWanted, CARD_ALLOWED, CARD_ASKED_BEFORE } from './book-card.ts';
import { answer, type Flow } from './booking.ts';
import { greetBack, houseRule } from './persona.ts';
import { lintReply } from './voice.ts';

const T = new Date('2026-12-31T05:30:00Z');
const offer = { step: 'offer', lang: 'en', checkin: '2027-01-09', checkout: '2027-01-11', pax: 2, started_at: T.toISOString(), updated_at: T.toISOString() } as unknown as Flow;
Deno.test('offer: a question that opens on "wala" or "hindi" is not a no; a real no still ends it', () => {
  for (const t of ['wala po bang mas malaking discount?', 'wala bang discount', 'hindi po ba pwede mas mura', 'no discount po?', 'wala na po bang promo']) assertEquals(answer(offer, t, T, 'Ben').action, 'passthrough', t);
  for (const t of ['no', 'no po', 'hindi po', 'hindi na po', 'not yet', 'dili', 'wala pa', 'maybe later', 'later na lang po']) assertEquals(answer(offer, t, T, 'Ben').action, 'cancelled', t);
});
Deno.test('greetBack: by name, once', () => {
  assertEquals(greetBack('Our direct rate starts at PHP 1,780.', 'Ben Cruz'), "Hi Ben, it's good to hear from you again.\n\nOur direct rate starts at PHP 1,780.");
  assertEquals(greetBack('Ben, our direct rate starts at PHP 1,780.', 'Ben Cruz'), "Hi Ben, it's good to hear from you again.\n\nOur direct rate starts at PHP 1,780.");
  assertEquals(greetBack('Hi Ben, welcome back.', 'Ben'), 'Hi Ben, welcome back.');
  assertEquals(greetBack('Yes, parking is free.', null), "Hello, it's good to hear from you again.\n\nYes, parking is free.");
  assertEquals(greetBack('', 'Ben'), '');
});
Deno.test('pets: warmth, then the no, then what we can do', () => {
  for (const l of ['en', 'tl', 'bis'] as const) { const r = houseRule('pets', l); assert(/family/.test(r) && r.indexOf('family') < r.indexOf('pet-free') && /host/.test(r), r); assertEquals(lintReply(r, 'can we bring our dog?'), [], l); }
});
Deno.test('button: an earlier question about the home does not close it; an earlier word of a booked or staying guest does', () => {
  const Q = 'Our direct rate starts at PHP 1,780 per night. Which dates?', h = (text: string) => [{ role: 'guest', text, at: T.toISOString() }];
  for (const p of ['location?', 'may pool ba', 'do you allow pets?', 'may parking po ba?', 'wala po bang mas malaking discount?', 'saan po ang location', 'do you have photos?']) assert(cardWanted('How much per night?', Q, h(p), T), p);
  for (const p of ['I booked your place', 'where is the key', 'wifi password po', 'do you have a towel', 'andito na kami', 'our dog is here', 'may booking po kami', 'not yet paid', 'where do i check in', 'you have my reservation']) assertFalse(cardWanted('How much per night?', Q, h(p), T), p);
  assertFalse(cardWanted('may pool ba, how much per night?', Q, [], T), 'the message of now keeps the strict list');
  for (const w of CARD_ASKED_BEFORE) assertFalse(CARD_ALLOWED.has(w), w);
  for (const w of 'we us our my kami kita mi na pa more another extra booked reserved booking reservation check out paid balance deposit arrive here inside andito wifi password towel key code'.split(' ')) assertFalse(CARD_ASKED_BEFORE.has(w), w);
});
