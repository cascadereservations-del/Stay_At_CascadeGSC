// pricing_part_two_20270204: Automatic prices, promotions told without an amount, and the owner's own deposit and fees. The pesos are the
// ones supabase/tests/database/pricing_part_two.sql pins for the database's twin of this quote.
import { assert, assertEquals, assertFalse, assertStringIncludes } from 'jsr:@std/assert@1';
import * as pricing from './pricing.ts';
import { factsFor, offerFacts, voiceFor } from './facts.ts';
import { rateLine } from '../../messenger-concierge/booking.ts';
import type { Flow } from '../../messenger-concierge/booking.ts';
import { promoFirst, stayCard } from '../../messenger-concierge/persona.ts';
import { earlyFeeFor, fixEarlyFee } from '../../messenger-concierge/voice.ts';
import { atCheckinLine, type Fields } from '../../guest-messages/templates.ts';
import { verdictLine, verdictOf } from '../../upload-booking-receipt/followup.ts';
import { statusView, type StatusFacts } from '../../guest-access/status.ts';

const NOW = new Date('2027-01-04T04:00:00Z');
const OFFER = { name: 'Stay 7, pay 6', first_night: '2027-01-11', last_night: '2027-01-31', weekdays: [0, 1, 2, 3, 4, 5, 6], min_nights: 7 };
const CARD: pricing.RateCard = { ...pricing.SEED_CARD, promotions: [{ name: 'Fiesta', first_night: '2027-01-22', last_night: '2027-01-23', nightly_rate: 2100 }],
  auto: { '2027-01-08': 1960, '2027-01-09': 1960, '2027-01-22': 1960 }, offers: [OFFER] };
const db = (card: unknown) => ({ rpc: () => Promise.resolve({ data: card, error: null }) });

Deno.test('Automatic: the nights discount comes off the automatic price, and the owner\'s own price wins', () => {
  const w = pricing.quote(CARD, '2027-01-08', '2027-01-10', NOW);
  assertEquals([w.total, w.auto_nights, w.nights.map((n) => n.rate)], [3724, 2, [1862, 1862]]);
  const own = pricing.quote(CARD, '2027-01-22', '2027-01-24', NOW);
  assertEquals([own.total, own.auto_nights, own.promo_nights], [4200, 0, 2]);
  const plain = pricing.quote(CARD, '2027-01-11', '2027-01-13', NOW);
  assertEquals([plain.total, plain.auto_nights], [3382, 0]);
  assertEquals(pricing.quote(pricing.SEED_CARD, '2027-01-08', '2027-01-10', NOW).total, 3382, 'a card without the new key prices as before');
});

Deno.test('half a peso rounds up like in the database, whatever the discount', () => {
  for (let base = 1000; base < 2600; base++) {
    for (const pct of [5, 7, 10, 15, 35]) assertEquals(pricing.tierRate({ ...pricing.SEED_CARD, base, tiers: [{ min_nights: 2, pct }] }, 2), Math.floor((base * (100 - pct) + 50) / 100), base + ' less ' + pct + '%');
  }
});

Deno.test('Cassy says an automatic stay as its total, never as a rate that "comes down" from the standard', () => {
  const say = rateLine({ checkin: '2027-01-08', checkout: '2027-01-10', lang: 'en' } as Flow, NOW, CARD);
  assertStringIncludes(say, 'PHP 3,724'); assertFalse(/instead of the standard|1,691|1,780/.test(say), say);
  assertStringIncludes(rateLine({ checkin: '2027-01-08', checkout: '2027-01-09', lang: 'en' } as Flow, NOW, CARD), 'PHP 1,960');
});

Deno.test('offersFor: only stays long enough, inside the dates, on its weekdays, with a night of the standard kind', () => {
  assertEquals(pricing.offersFor(CARD, '2027-01-11', '2027-01-18'), ['Stay 7, pay 6']);
  assertEquals(pricing.offersFor(CARD, '2027-01-11', '2027-01-17'), []);
  assertEquals(pricing.offersFor(CARD, '2027-02-01', '2027-02-08'), []);
  assertEquals(pricing.offersFor({ ...CARD, offers: [{ ...OFFER, weekdays: [1], min_nights: 1 }] }, '2027-01-12', '2027-01-14'), [], 'Tuesday and Wednesday');
  assertEquals(pricing.offersFor({ ...CARD, offers: [{ ...OFFER, min_nights: 1 }] }, '2027-01-22', '2027-01-24'), [], 'nights with their own price earn nothing');
  assertEquals(pricing.offersFor(CARD, '2027-01-11', '2027-02-15'), [], '28 nights or more: the host arranges it');
});

Deno.test('a promotion is named, with the host confirming it, and no amount', () => {
  const f = offerFacts(CARD, NOW);
  assertStringIncludes(f, 'Stay 7, pay 6'); assertStringIncludes(f, 'our host confirms it'); assertStringIncludes(f, 'NIGHTS THAT COST MORE OR LESS');
  assertEquals(offerFacts(pricing.SEED_CARD, NOW), '');
  assertStringIncludes(factsFor(CARD, NOW, null), 'PROMOTIONS OUR HOST CONFIRMS');
  const bad = promoFirst('Stay 7, pay 6 is on, so you pay only PHP 9,078.', [], 'en', ['Stay 7, pay 6']);
  assertStringIncludes(bad, 'our host confirms it with you'); assertFalse(/9,078/.test(bad), bad);
});

Deno.test('the tier discount already taken off shows on the stay card, by its amount', () => {
  const c = stayCard({ resume: false, who: 'Ana', range: 'Jan 11 to 13', nights: 2, pax: 2, phone: '0917', email: null, total: '₱3,212', promos: [], off: { label: 'VIP 5%', amount: '₱170' } }, 'en');
  assertStringIncludes(c, 'VIP 5% with our thanks: ₱170 is already off your total');
});

Deno.test('the owner\'s deposit and fees reach every text that names them; a booking keeps the deposit it was made with', async () => {
  pricing._resetCardCache();
  const before = factsFor(pricing.SEED_CARD, NOW, null), voice = voiceFor(pricing.SEED_CARD);
  await pricing.loadCard(db({ ...CARD, fees: { deposit: 1000, early: 150, late: 250 } }));
  try {
    assertEquals([pricing.SECURITY_DEPOSIT_PHP, pricing.EARLY_FEE_PHP, pricing.LATE_FEE_PHP], [1000, 150, 250]);
    const f = factsFor(pricing.SEED_CARD, NOW, null), v = voiceFor(pricing.SEED_CARD);
    assert(before.includes('PHP 800') && voice.includes('PHP 800'));
    assertFalse(/PHP 800|PHP 100 per hour|PHP 200 per hour|noon PHP 200|9 AM PHP 500/.test(f + v));
    for (const x of ['PHP 1,000', 'PHP 150 per hour', 'PHP 250 per hour after 12 noon', '12 noon PHP 300', '9 AM PHP 750']) assertStringIncludes(f, x);
    assertEquals(earlyFeeFor('can we check in at 9 AM?'), 750);
    assertStringIncludes(fixEarlyFee('An early check-in at 9 AM would be PHP 600.', 'can we check in at 9 AM?'), 'PHP 750');
    const b = { guest_name: 'Ana', checkin_date: '2027-01-11', checkout_date: '2027-01-13', pax: 2, total_amount: 3382, deposit_amount: 3382 } as Fields;
    assertStringIncludes(atCheckinLine(b), '₱1,000'); assertStringIncludes(atCheckinLine({ ...b, security_deposit_required: 800 }), '₱800');
    assertEquals([verdictOf({ amount: 4182 }, 3382, 800), verdictOf({ amount: 4382 }, 3382)], ['match_dep', 'match_dep']);
    assertStringIncludes(verdictLine('match', 3382, 3382, 3382, 800)!, '₱800 deposit still due');
    const s = { ref: 'X', status: 'confirmed', checkin_date: '2027-01-11', checkout_date: '2027-01-13', pax: 2, total_amount: 3382, deposit_amount: 3382, has_receipt: true, hold_status: null, hold_expires_at: null } as StatusFacts;
    assertEquals([statusView({ ...s, security_deposit_required: 800 }, NOW.getTime())!.money!.security_deposit, statusView(s, NOW.getTime())!.money!.security_deposit], [800, 1000]);
  } finally { pricing._resetCardCache(); }
  assertEquals(pricing.SECURITY_DEPOSIT_PHP, 800);
});

Deno.test('an old card (no fees, auto or offers) keeps today\'s figures; a zero deposit is a real choice', async () => {
  pricing._resetCardCache();
  const old = await pricing.loadCard(db({ base: 1780, deposit_pct: 100, tiers: [], promotions: [] }));
  assertEquals([old.auto, old.offers, old.fees], [{}, [], { deposit: 800, early: 100, late: 200 }]);
  pricing._resetCardCache();
  assertEquals((await pricing.loadCard(db({ base: 1780, deposit_pct: 100, tiers: [], promotions: [], fees: { deposit: 0, early: null, late: 'x' } }))).fees, { deposit: 0, early: 100, late: 200 });
  pricing._resetCardCache();
});
