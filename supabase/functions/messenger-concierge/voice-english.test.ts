// deno test --no-lock --node-modules-dir=auto --allow-env --allow-read messenger-concierge/voice-english.test.ts
// 2026-12-15 (Lloyd): a Taglish inquiry got stiff Tagalog plus "Inaayos na namin ang unit ... bago kayo dumating". Invented text only.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { claimsPreparation, dropPreparation, offRegister } from './voice.ts';
import { VOICE } from '../_shared/cascade-core/facts.ts';
import { bareDayRange, datesOf, guestLang } from './booking.ts';

const REAL_PATTERN = 'Hi Ana! Salamat sa pag-message sa Cascade Hideaway.\n\nYes po, available ang Dec 17 to 18. For 1 night, our direct rate po is PHP 1,780.\n\nInaayos na namin ang unit para ready na ang soft linens at cold aircon bago kayo dumating, so you can settle in right away.';

Deno.test('preparation claims before a booking are caught, in Tagalog and in English', () => {
  assert(claimsPreparation(REAL_PATTERN));
  assert(claimsPreparation('We are getting the unit ready for you.'));
  assert(claimsPreparation('The unit is being prepared for your stay.'));
});
Deno.test('true statements are not claims', () => {
  assertEquals(claimsPreparation('Check-in is from 2:00 PM, and the host messages you if the unit is ready earlier.'), false);
  assertEquals(claimsPreparation('Stays of 5 nights or more include a complimentary mid-stay refresh with fresh linens and towels.'), false);
  assertEquals(claimsPreparation('Yes, Dec 17 to 18 is available. Shall we hold that night for you?'), false);
  // Lloyd 2026-12-15 later: the future, conditional warm close is on-brand
  assertEquals(claimsPreparation("We'll have everything prepared before you arrive. 🌿"), false);
  assertEquals(claimsPreparation('Fresh linens will be waiting before you arrive.'), false);
});
Deno.test('dropPreparation removes only the claim and keeps the facts', () => {
  const out = dropPreparation(REAL_PATTERN);
  assert(out.includes('PHP 1,780') && out.includes('available'));
  assertEquals(claimsPreparation(out), false);
});
Deno.test('an English-register check flags a Tagalog-heavy draft for a Taglish guest', () => {
  assert(offRegister('Salamat po sa pag-message. Available po ang dates na iyon at ang rate namin ay PHP 1,780 para sa inyo.', 'en'));
  assertEquals(offRegister('Thank you for reaching out. Yes po, Dec 17 to 18 is available at PHP 1,780 for the night. Shall we hold it for you?', 'en'), false);
});
Deno.test('the voice rules say English-first, a next step and no preparation claims', () => {
  assert(/warm, natural, polished ENGLISH/.test(VOICE));
  assert(/WARMTH: an availability or price answer first acknowledges the guest/.test(VOICE) && /NO PRESENT PREPARATION CLAIMS/.test(VOICE));
});
Deno.test('the three registers of the 2026-12-15 inquiry read as expected', () => {
  assertEquals(guestLang('hello! how much po for 2 pax? and available po for 17-18?'), 'taglish'); // live route said tl
  assertEquals(guestLang('Magkano po para sa dalawang tao? Available po ba sa Dec 17?'), 'taglish');
  assertEquals(guestLang('Hi! How much for 2 guests, and is Dec 17 to 18 available?'), 'english');
});

Deno.test('a month-less "for 17-18" is the next 17th to 18th; a party or a length is not a date', () => {
  const now = new Date('2026-12-15T05:00:00Z');
  assertEquals(datesOf('hello! how much po for 2 pax? and available po for 17-18?', now), ['2026-12-17', '2026-12-18']);
  assertEquals(bareDayRange('available po for 3-5?', now), ['2027-01-03', '2027-01-05']);
  for (const t of ['rooms for 2-3 adults', 'for 10-12 nights', 'we are for 2-3 po pax', 'Dec 17 to 18']) assertEquals(bareDayRange(t, now), [], t);
});

// Opus audit 2026-12-15: counts, lengths and phone fragments are never read as a bare day range.
import { bareDayRange as bdr, datesOf as dOf } from './booking.ts';
Deno.test('bareDayRange: counts, lengths and non-booking asks are not dates', () => {
  const now = new Date('2026-12-15T05:00:00Z');
  for (const t of ['for 2-3 weeks available?', 'long stay for 1-2 months, available?', 'available ba para sa 2-3 tao?', 'available sa 3-4 katao?',
    'kasya po ba for 3-4?', 'good for 2-3 of us?', 'available sa 2-3 araw?', 'available for 2-3 gabi?', 'for 10-15 mins', 'call me on 9-10']) {
    if (bdr(t, now).length) throw new Error(`read dates from: ${t}`);
  }
  const d = dOf('hello! how much po for 2 pax? and available po for 17-18?', now);
  if (bdr('pwede po ba for 20-22?', now).join() !== '2026-12-20,2026-12-22') throw new Error('pwede ask not read');
  if (d.join() !== '2026-12-17,2026-12-18') throw new Error(`live inquiry: ${d.join()}`);
});

// Opus audit 2026-12-16 (PR #59): curly apostrophe, the welcome said once, no welcome after a closing question.
Deno.test('a curly-apostrophe present claim is still caught', () => {
  assert(claimsPreparation('We’re getting the unit ready for you.'));
});
Deno.test('warm hold offer and invite welcome are said once', async () => {
  const P = await import('./persona.ts');
  const c = { lang: 'en' as const, name: 'Ben', greet: false, followUp: true, flowFollowUp: null, hostLine: '', quiet: false, look: '',
    decision: false, linkTurn: false, siteShown: true, datesKnown: true, held: { dates: true, pax: true, name: true }, prevBot: '', greetNow: false };
  const welcomed = P.compose({ answer: 'Yes, Oct 17 to 18 is open, and we would be glad to have you. The rate is PHP 1,780.', ask: P.holdOffer(true, 'en') }, c).reply;
  assertEquals((welcomed.match(/glad/g) ?? []).length, 1);
  const bare = P.compose({ answer: 'Yes, Oct 17 to 18 is open. The rate is PHP 1,780.', ask: P.holdOffer(true, 'en') }, c).reply;
  assert(bare.includes(`We'd be so glad to have you with us.`));
  const q = P.compose({ answer: 'Yes, Oct 17 to 18 is open at PHP 1,780. How many guests will be joining you?', ask: P.nudgeReady('en') },
    { ...c, siteShown: false, greet: true, greetNow: true, followUp: false }).reply;
  assert(!q.includes('delighted to welcome you'), q);
});
