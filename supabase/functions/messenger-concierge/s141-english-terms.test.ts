// Lloyd 2026-12-30: "available po ang buong bahay = is terrible. better keep the important terms english"
import { assertEquals } from 'jsr:@std/assert@1';
import { claimsOpen, dropUndated, offRegister, taglishTouch } from './voice.ts';
import { closers } from './persona.ts';
import { VOICE } from '../_shared/cascade-core/facts.ts';

Deno.test('one Tagalog word beyond courtesy sends the draft back; "po", "Opo" and "Salamat po" pass', () => {
  for (const t of ['Available po ang buong bahay.', 'Yes po, available ang Dec 17 to 18.', 'May I confirm lang po?', 'May I confirm ilan kayo?', 'Meron pong kitchen.']) assertEquals(offRegister(t, 'en'), true, t);
  for (const t of ['Yes po, the entire home is available for your dates.', 'Opo, Dec 17 to 18 is available po.', 'Salamat po, Joh. We look forward to your stay.', 'We are about 2 km from SM, KCC and Veranza.']) assertEquals(offRegister(t, 'en'), false, t);
});

Deno.test('no example answer in the prompt teaches Tagalog sentences', () => {
  const answers = [...VOICE.matchAll(/^A: ([\s\S]*?)(?=\n\nQ: |\n\n[A-Z]{3,}|$(?![\s\S]))/gm)].map((m) => m[1]);
  assertEquals(answers.length > 10, true, String(answers.length));
  for (const a of answers) assertEquals(offRegister(a, 'en'), false, a);
});

Deno.test('audit 2026-12-30: a dated claim after a no is still read; an answer about things in the home stays', () => {
  for (const t of ['Hindi po available ang Jan 5, pero Jan 8 po ay available.', 'Hindi po available ang Jan 5, pero ang Jan 8 ay available.', 'Hindi po available ang Jan 5, pero bakante pa po ang Jan 8.']) assertEquals(claimsOpen(t), true, t);
  assertEquals(claimsOpen('Hindi po available ang Jan 5.'), false);
  for (const t of ['Sa loob ng bahay ay available po ang ref at microwave.', 'Lahat ng gamit sa bahay ay available po para sa inyo.']) assertEquals(dropUndated(t, false), t);
});

Deno.test('open claims: "for your dates", "currently", "vacant"; a guest name is no Tagalog word', () => {
  for (const t of ['Yes po, the entire home is available for your dates.', 'Jan 8 is currently available.', 'Jan 8 is vacant.', 'Libre po ang Jan 8.']) assertEquals(claimsOpen(t), true, t);
  for (const t of ['The home is not available for your dates.', 'Jan 8 is reserved.']) assertEquals(claimsOpen(t), false, t);
  assertEquals(offRegister('Hi Kaya. Dec 17 is open.', 'en'), false);
  for (const s of ['Hi Ms. Ng. Dec 17 is open.', 'Dear Ang, Dec 17 is open.', 'Try the Kung Pao chicken nearby.']) assertEquals(offRegister(s, 'en'), false, s);
  assertEquals(offRegister('Kung may tanong, message us.', 'en'), true);
  assertEquals(claimsOpen('The unit at the property is available for your dates.'), true); // stays strict: a false "open" is worse than one rewrite
  assertEquals(dropUndated('Sa aming bahay ay available ang ref.', false), 'Sa aming bahay ay available ang ref.');
});

Deno.test('every English closing line takes a courtesy "po" for a Taglish guest (the line is picked at random)', () => {
  for (const thanks of [true, false]) for (const line of closers('Ben', 'en', thanks)) assertEquals(/ po\b/.test(taglishTouch(line)), true, line);
});
