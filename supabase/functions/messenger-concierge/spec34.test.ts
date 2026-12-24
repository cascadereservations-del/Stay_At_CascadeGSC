// deno test --allow-read messenger-concierge/spec34.test.ts
// SPEC-34 (D-262): the concierge quotes from the stored rate card; promo nights are anchored on the standard rate;
// FACTS/VOICE follow the card and carry a live promotion; PHP 1,929 appears nowhere.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { ONGROUND_HIDDEN } from '../_shared/cascade-core/contact.ts';
import { longStayFirst, rateLine, quoteTotal, type Flow } from './booking.ts';
import { dropNameAsk, lintReply } from './voice.ts';
import { allowedPesos, pesosIn } from './golden-score.ts';
import { FACTS, VOICE, factsFor, tierLine, voiceFor } from '../_shared/cascade-core/facts.ts';
import { SEED_CARD, type RateCard } from '../_shared/cascade-core/pricing.ts';

const now = new Date('2026-09-26T08:00:00Z');
const f = (a: string, z: string, lang: 'en' | 'tl' | 'bis' = 'en'): Flow => ({ step: 'offer', checkin: a, checkout: z, pax: 2, lang, started_at: now.toISOString(), updated_at: now.toISOString() });
const noPromo: RateCard = { ...SEED_CARD, promotions: [] };

Deno.test('rateLine: a stay straddling the promotion names both parts, anchored on PHP 1,780', () => {
  assertEquals(rateLine(f('2026-10-16', '2026-10-19'), now),
    'Booking directly with us, your 3 nights come to PHP 4,777: 2 nights (Oct 16 to 17) at our Anniversary Promotion rate of PHP 1,543, and 1 night at PHP 1,691, instead of the standard PHP 1,780 a night.');
  assertEquals(rateLine(f('2026-10-12', '2026-10-15', 'tl'), now),
    'Pasok po ang 3 nights ninyo sa Anniversary Promotion namin, kaya sa direct booking ay PHP 1,543 per night imbes na ang standard na PHP 1,780: PHP 4,629 for the stay.');
  assertEquals(rateLine(f('2026-10-17', '2026-10-18'), now), 'One night with us comes to PHP 1,543 with our Anniversary Promotion, instead of our standard PHP 1,780.'); // D-269: as oneNight says it
  assertEquals(rateLine(f('2026-10-09', '2026-10-12', 'bis'), now).includes('1 night (Oct 11) sa Anniversary Promotion rate nga PHP 1,543'), true);
});

Deno.test('rateLine promo lines are lint-clean in en, tl and bis and quote only allowed pesos', () => {
  const ok = allowedPesos();
  for (const lang of ['en', 'tl', 'bis'] as const) for (const [a, z] of [['2026-10-16', '2026-10-19'], ['2026-10-12', '2026-10-15'], ['2026-10-17', '2026-10-18']]) {
    const line = rateLine(f(a, z, lang), now);
    assertEquals(lintReply(line), [], `${lang} ${a}: ${line}`);
    for (const p of pesosIn(line)) assert(ok.has(p), `${p} not allowed in: ${line}`);
    assert(!line.includes('1,929'));
  }
});

Deno.test('dropNameAsk removes a compound name ask that ends in a full stop (golden first-rate-tl, 2026-09-26)', () => {
  const r = dropNameAsk('Our direct rate po starts at PHP 1,780 per night.\n\nMay we know your name po, and if you have dates in mind, share lang dito, pati ilan kayo, and we\'ll check the calendar and the best rate for you right away.\n\nWe can arrange the booking dito sa chat.');
  assertEquals(/your name/i.test(r), false, r);
  assert(r.includes('If you have dates in mind, share lang dito, pati ilan kayo'), r);
  assertEquals(dropNameAsk('May we know your name?\n\nThanks.'), 'Thanks.');
  assertEquals(dropNameAsk('Our rate is PHP 1,780.'), 'Our rate is PHP 1,780.');
  assertEquals(dropNameAsk('Welcome.\n\nMay we know your name, and 2 nights would suit you nicely.'), 'Welcome.\n\n2 nights would suit you nicely.');
});

Deno.test('a plain stay is quoted exactly as before', () => {
  assertEquals(quoteTotal('2026-11-17', '2026-11-20').total, 5073);
  assertEquals(rateLine(f('2026-11-17', '2026-11-19'), now), 'Booking directly with us brings your 2 nights to PHP 1,691 per night instead of the standard PHP 1,780: PHP 3,382 for the stay.');
});

Deno.test('FACTS and VOICE follow the card; the seed card leaves them byte-identical', () => {
  assert(FACTS.includes(tierLine(SEED_CARD)), 'the generated tier line matches the written one');
  // Session 58: the on-ground contact line is filled from the dashboard setting (contact.ts); everything else is FACTS verbatim.
  const filled = FACTS.replace('{{ONGROUND}}', ONGROUND_HIDDEN);
  assertEquals(factsFor(noPromo, now), filled);
  assertEquals(voiceFor(SEED_CARD), VOICE);
  // Owner, Dec 2026: every early check-in has its fee, counted from 2:00 PM; no text offers a free one, and no parking space is kept.
  for (const t of [FACTS, VOICE]) assert(!/complimentary from 12|check in from 12:00 noon|PHP 300 total|space (?:is )?kept|keep a space/i.test(t));
  assert(FACTS.includes('9 AM would be PHP 500 total') && FACTS.includes('normally one day before arrival') && !FACTS.includes('at least 24 hours'));
  const live = factsFor(SEED_CARD, now);
  assert(live.includes('Anniversary Promotion: PHP 1,543 per night for the nights of Oct 11 to Oct 17, 2026 (check-out by Oct 18), instead of our standard PHP 1,780'));
  assert(live.includes('Never say there is no promotion'));
  assert(!live.includes('1,929'));
  assertEquals(factsFor(SEED_CARD, new Date('2026-10-18T08:00:00Z')), filled, 'an ended promotion leaves FACTS');
  const up: RateCard = { ...noPromo, base: 1900 };
  assert(factsFor(up, now).includes('1 night 1,900 - 2-4 nights 1,805 (5% off)'));
  assert(factsFor(up, now).includes('PHP 1,900 per night') && !factsFor(up, now).includes('PHP 1,780'));
  assert(voiceFor(up).includes('PHP 1,900') && !voiceFor(up).includes('PHP 1,780'));
});

Deno.test('Fix round 14: no rate, percentage or total for 28+ nights anywhere in the prompt; the range stops at 14 nights', () => {
  const t = factsFor(noPromo, now);
  assert(!/1,335|\b25%/.test(t), 'no 28+ figure in FACTS');
  assert(t.includes('up to 20% at 14 nights') && t.includes('arranged personally by our host'));
  assert(!tierLine(SEED_CARD).includes('1,335') && tierLine(SEED_CARD).includes('14-27 nights 1,424 (20%) - 28+ nights: no rate'));
  assert(t.includes('St. Elizabeth Hospital, open 24/7') && !t.includes('SOCSARGEN') && t.includes('open 3 PM to 9 PM daily'));
});

Deno.test('Fix round 14: a first long-stay reply carries the greeting and the signature; a later one stays bare', () => {
  const g = longStayFirst('LINE', f('2026-12-01', '2027-01-01'), 'Ben', true, 'psid1');
  assert(g.startsWith('Hi Ben') && g.includes('\n\nLINE\n\n') && g.endsWith('Cassy, Cascade Concierge'), g);
  assertEquals(longStayFirst('LINE', f('2026-12-01', '2027-01-01'), 'Ben', false), 'LINE');
});

Deno.test('a night priced above the standard is told as its price, never as a promotion (Staff app Pricing tab)', () => {
  const card: RateCard = { ...SEED_CARD, promotions: [{ name: 'Seasonal rate', first_night: '2027-01-15', last_night: '2027-01-16', nightly_rate: 2050 }, { name: 'Quiet week', first_night: '2027-01-18', last_night: '2027-01-18', nightly_rate: 1500 }] };
  const r = (a: string, z: string, lang: 'en' | 'tl' | 'bis' = 'en') => rateLine(f(a, z, lang), now, card);
  assertEquals(quoteTotal('2027-01-15', '2027-01-17', card).total, 4100);
  assertEquals(r('2027-01-15', '2027-01-16'), 'One night with us comes to PHP 2,050.');
  assertEquals(r('2027-01-15', '2027-01-17'), 'Booking directly with us, your 2 nights come to PHP 4,100 for the stay.');
  assertEquals(r('2027-01-14', '2027-01-16'), 'Booking directly with us, your 2 nights come to PHP 3,741 for the stay.');
  assertEquals(r('2027-01-16', '2027-01-19'), 'Booking directly with us, your 3 nights come to PHP 5,241 for the stay.', 'two different prices in one stay');
  assertEquals(r('2027-01-18', '2027-01-19'), 'One night with us comes to PHP 1,500 with our Quiet week, instead of our standard PHP 1,780.', 'a lower price is still a promotion');
  for (const lang of ['en', 'tl', 'bis'] as const) for (const z of ['2027-01-16', '2027-01-17']) { const line = r('2027-01-15', z, lang); assertEquals(lintReply(line), [], line); assert(!/standard|Seasonal|instead|imbes/.test(line), line); }
  const t = factsFor(card, now), promo = t.slice(t.indexOf('\n\nPROMOTION'), t.indexOf('NIGHTS WITH THEIR OWN PRICE'));
  assert(promo.includes('Quiet week: PHP 1,500') && !promo.includes('2,050'), promo);
  assert(t.includes('The nights of Jan 15 to Jan 16, 2027: PHP 2,050 per night.') && t.includes('It is not a promotion or a discount'));
  assertEquals(factsFor({ ...card, promotions: card.promotions.slice(0, 1) }, now).includes('PROMOTION - live'), false);
  assertEquals(factsFor(card, new Date('2027-01-17T08:00:00Z')).includes('2,050'), false, 'a night that is over leaves FACTS');
});
