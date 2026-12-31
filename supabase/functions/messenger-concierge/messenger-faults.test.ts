// Faults of the real Messenger test of 2026-12-31.
import { assert, assertEquals, assertFalse } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { cardWanted } from './book-card.ts';
import { answer, type Flow } from './booking.ts';
import { greetBack, houseRule, offersPet, petAsk, PET_OPTIONS, PET_RE } from './persona.ts';
import { lintReply } from './voice.ts';

const T = new Date('2026-12-31T05:30:00Z');
const offer = { step: 'offer', lang: 'en', checkin: '2027-01-09', checkout: '2027-01-11', pax: 2, started_at: T.toISOString(), updated_at: T.toISOString() } as unknown as Flow;
Deno.test('offer: a question that opens on "wala" or "hindi" is not a no; a real no still ends it', () => {
  for (const t of ['wala po bang mas malaking discount?', 'wala bang discount', 'hindi po ba pwede mas mura', 'no discount po?', 'wala na po bang promo', 'wala po kayong promo?', 'wala na po kayong discount?', 'no bigger discount?', 'no other promo?']) assertEquals(answer(offer, t, T, 'Ben').action, 'passthrough', t);
  for (const t of ['no', 'no po', 'hindi po', 'hindi na po', 'not yet', 'dili', 'wala pa', 'maybe later', 'later na lang po', 'no thank you, we found a cheaper place', 'hindi na po, may nakita kaming mas mura', 'no, sa iba na lang kami, mas mura', 'hindi po kami tuloy, mas mura sa iba', 'no, even with the discount it is too much', 'no thanks. ok?']) assertEquals(answer(offer, t, T, 'Ben').action, 'cancelled', t);
});
Deno.test('greetBack: by name, once', () => {
  assertEquals(greetBack('Our direct rate starts at PHP 1,780.', 'Ben Cruz'), "Hi Ben, it's good to hear from you again.\n\nOur direct rate starts at PHP 1,780.");
  assertEquals(greetBack('Ben, our direct rate starts at PHP 1,780.', 'Ben Cruz'), "Hi Ben, it's good to hear from you again.\n\nOur direct rate starts at PHP 1,780.");
  assertEquals(greetBack('Hi Ben, welcome back.', 'Ben'), 'Hi Ben, welcome back.');
  assertEquals(greetBack('Yes, parking is free.', null), "Hello, it's good to hear from you again.\n\nYes, parking is free.");
  assertEquals(greetBack('Ben, 2 nights is PHP 3,560.', 'Ben'), "Hi Ben, it's good to hear from you again.\n\n2 nights is PHP 3,560.");
  for (const r of ["It's lovely to hear from you again, Ben. Our rate starts at PHP 1,780.", 'Great to have you back, Ben! Yes, it is open.', '']) assertEquals(greetBack(r, 'Ben'), r);
});
Deno.test('pets: warmth, then the no, then what we can do', () => {
  for (const l of ['en', 'tl', 'bis'] as const) { const r = houseRule('pets', l); assert(/family/.test(r) && r.indexOf('family') < r.search(/pet-free/i) && /host/.test(r), r); assertEquals(lintReply(r, 'can we bring our dog?'), [], l); }
});
Deno.test('button: an earlier question about the home does not close it; an earlier word of a booked or staying guest does', () => {
  const Q = 'Our direct rate starts at PHP 1,780 per night. Which dates?', h = (text: string) => [{ role: 'guest', text, at: T.toISOString() }];
  for (const p of ['location?', 'may pool ba', 'do you allow pets?', 'may parking po ba?', 'wala po bang mas malaking discount?', 'do you have photos?', 'pwede po ba ang aso?', 'wala pong mas malaking discount']) assert(cardWanted('How much per night?', Q, h(p), T), p);
  for (const p of ['I booked your place', 'where is the key', 'wifi password po', 'do you have a towel', 'andito na kami', 'our dog is here', 'may booking po kami', 'not yet paid', 'where do i check in', 'you have my reservation', 'I have a room for tonight', 'I have a stay on Jan 5', 'yes i have the room for tonight', 'I have a reserve Jan 5 to 7', 'how do i open the bedroom?', 'where do i sleep tonight', 'guest for tonight, where is the location?', 'guest of Jan 5 to 7, what is the address?', 'where is the parking', 'the pool is dirty', 'our dog is allowed']) assertFalse(cardWanted('How much per night?', Q, h(p), T), p);
  assertFalse(cardWanted('may pool ba, how much per night?', Q, [], T), 'the message of now keeps the strict list');
});
Deno.test('pets: the host suggestions never offer an exception or a fee', async () => {
  for (const t of ['can I bring my dog?', 'pwede ba ang aso?', 'we have a puppy']) assert(PET_RE.test(t), t);
  for (const o of PET_OPTIONS) { assert(/pet-free/i.test(o), o); assertEquals(lintReply(o, 'can I bring my dog?'), [], o); }
  assert(offersPet('While our home is typically pet-free, we can make an exception if your pet is small. We would ask for an additional cleaning fee of PHP 500.', 'policy_exception'));
  assertFalse(offersPet('Our direct rate starts at PHP 1,780 per night.', 'policy_exception'));
  const src = await Deno.readTextFile(new URL('./index.ts', import.meta.url));
  for (const w of ['if (petAsk(text, risk)) return [...PET_OPTIONS];', 'filter((s) => s && !offersPet(s, risk))']) assert(src.includes(w), w);
});

Deno.test('pets audit: every word for a pet is seen', () => {
  for (const t of ['asong maliit', 'pusang gala', 'irong gamay', 'my doggy', 'my doggie', 'a pup', 'my furry friend', 'our fur baby', 'may tuta', 'may kuting']) assert(PET_RE.test(t), t);
  for (const t of ['carpet', 'petsa', 'vacation', 'category', 'location']) assertFalse(PET_RE.test(t), t);
});
Deno.test('pets audit: on a house-rule question no model option that names a pet survives; elsewhere only a welcome or a fee is dropped', () => {
  for (const o of ['Our home is pet-free, but your small dog is welcome this time.', 'We are usually pet-free, but we can allow your dog for an extra PHP 500.', 'We cannot wait to welcome your dog!', 'We can welcome your small dog this time.', 'For your furry friend we could make an exception with a cleaning fee of PHP 500.']) {
    assert(offersPet(o, 'policy_exception'), o); assert(offersPet(o, 'complaint'), o);
  }
  assertFalse(offersPet('We are sorry about the dog hair on the bed. We will send our team.', 'complaint'));
  for (const r of ['policy_exception', 'complaint']) assertFalse(offersPet('Our direct rate starts at PHP 1,780 per night.', r));
});
Deno.test('pets audit: an ordinary pet question gets the fixed options, a non-request does not', () => {
  for (const t of ['bawal ba ang aso?', 'tumatanggap ba kayo ng aso?', 'pwedeng may aso?', 'isasama namin ang aso namin', 'I have a small dog, is it fine?', 'what is your pet policy?', 'is there a pet fee?', 'pets?', 'pwede magdala ng asong maliit?', 'can we bring our doggie', 'pwede ba ang iro?']) assert(petAsk(t, 'policy_exception'), t);
  for (const t of ['we have no pets, can we get 1500 per night?', 'we dont have pets, can we get 1500 per night?', 'wala kaming pets, pwede ba 1500 per night?', 'the neighbor dog is barking, can we change rooms?', 'a dog bit my child', 'the unit is dirty, there is dog hair on the bed', 'pwede ba late check out?']) assertFalse(petAsk(t, 'policy_exception'), t);
  for (const r of ['complaint', 'refund', 'safety']) assertFalse(petAsk('can I bring my dog?', r), r);
});
