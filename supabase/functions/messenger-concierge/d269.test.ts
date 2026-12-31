// deno test --no-check -A messenger-concierge/d269.test.ts
// D-269 (Lloyd's live sample, 2026-09-27): a house-rule question is answered, the discount host line is part of the answer
// and said once, a month is priced by code, and a 🌿 only ever closes a message.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { classify as risk, houseRuleKind } from './policy.ts';
import { leafAtClose, lintReply } from './voice.ts';
import { discountHostLine, houseRule } from './persona.ts';
import { SITE_URL } from '../_shared/cascade-core/facts.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { stayAnchor } = await import('./index.ts');

Deno.test('houseRuleKind: party, pets and extra guests have a rule to state; haggling does not', () => {
  assertEquals(houseRuleKind('Is party allowed?'), 'party');
  assertEquals(houseRuleKind('can we bring our dog?'), 'pets');
  assertEquals(houseRuleKind('ok lang ba overnight visitors?'), 'guests');
  assertEquals(houseRuleKind('tawad po, 1500 na lang'), null);
});

Deno.test('houseRule answers first: the rule from FACTS, then the host, and passes the lint for the question asked', () => {
  const r = houseRule('party', 'en');
  assert(/^We're a quiet private retreat/.test(r) && /parties or events/.test(r) && /10 PM to 6 AM/.test(r), r);
  assertEquals(lintReply(r, 'Is party allowed?'), []);
  assert(!/That's a request/.test(r));
});


Deno.test('leafAtClose keeps one closing 🌿 and drops a mid-message one', () => {
  assertEquals(leafAtClose('We are glad to help. 🌿\n\nJust let us know your dates.'), 'We are glad to help.\n\nJust let us know your dates.');
  assertEquals(leafAtClose('One. 🌿\n\nTwo. 🌿'), 'One.\n\nTwo. 🌿');
  assertEquals(leafAtClose('No leaf.'), 'No leaf.');
});

Deno.test('stayAnchor: "2 weeks" is 14 nights, priced by code; "a month" is 28+ nights and is never priced (s138: the host arranges it)', () => {
  assertEquals(stayAnchor('If I book for a month, how much?'), '');
  assert(/for 14 nights/.test(stayAnchor('2 weeks po magkano?')));
  assertEquals(stayAnchor('how much per night?'), '');
});


Deno.test('D-270 risk gaps the Jev bench found: smoke, Bisaya complaints and "move our dates" escalate; "can we smoke?" does not', async () => {
  const { classify } = await import('./policy.ts');
  assertEquals(classify("There's smoke coming from the kitchen"), 'safety');
  assertEquals(classify('I smell gas near the stove'), 'safety');
  assertEquals(classify('walay tubig diri sa unit'), 'complaint');
  assertEquals(classify('Can we move our dates to Nov 2?'), 'cancellation');
  assertEquals(classify('Can we smoke on the porch?'), 'routine');
});

Deno.test('the length-of-stay price line is English for a Taglish guest too', () => {
  const t = stayAnchor('2 weeks po, magkano para sa amin?');
  assertEquals(/for 14 nights/.test(t) && !/para sa|bumababa|makakatipid/.test(t), true, t);
});

// The phrases an Opus review wrote on 2026-12-31. Real ways to say it, most of them without an emergency word in English.
const FIRE_SAID = ['may apoy sa kusina', 'apoy!', 'umaapoy ang kalan', 'umaapoy yung outlet', 'nagaapoy ang saksakan', 'nasusunog yung kurtina', 'nasusunog ang bahay', 'nasunog yung extension', 'nagkasunog', 'nagkakasunog po dito', 'nasunugan kami', 'sinusunog', 'sunog sa kusina', 'may sunog', 'mausok sa kwarto', 'mausok po dito', 'ang usok dito', 'puro usok ang sala', 'umuusok yung aircon', 'nausok ang rice cooker', 'amoy sunog', 'amoy usok po', 'amoy nasusunog', 'lumiliyab ang kalan', 'nagliyab ang gasul', 'nagliliyab', 'may lumalabas na usok sa outlet', 'nag-aapoy ang outlet', 'nag aapoy',
       'nasunog ang balay', 'nagsunog', 'nasunog among saksakan', 'naay sunog', 'naay kalayo', 'nay kalayo sa kusina', 'may kalayo diri', 'kalayo! tabang', 'nagkalayo ang outlet', 'nagsiga ang kurtina', 'nisiga ang kalayo', 'gasiga ang outlet', 'naay aso', 'nay aso sa kusina', 'daghan aso', 'daghan kaayo ug aso', 'nag-aso ang aircon', 'nagaso ang aircon', 'gaaso ang outlet', 'ga aso ang aircon', 'aso sa kusina', 'baho og sunog', 'baho ug aso', 'nangaso ang saksakan', 'nanimaho og sunog', 'nibuto ang outlet', 'pumutok ang outlet', 'sumabog ang gasul', 'may usok sa outlet tulong', 'there is smoke', 'There is smoke', 'smoke!', 'so much smoke', 'lots of smoke here', 'smoky inside the kitchen', 'smoke alarm is on', 'the kitchen is burning', 'kitchen on fire', 'something burning', 'it caught fire', 'the outlet burned', 'burnt smell from the aircon', 'flames in the kitchen', 'the socket is smoking', 'may smoke sa kitchen po', 'nag smoke yung aircon', 'nagsmoke ang outlet', 'nag burn yung outlet', 'tumutunog ang smoke detector'];
Deno.test('fire, smoke and burning in English, Tagalog and Bisaya are an emergency', () => {
  assertEquals([...FIRE_SAID, 'nasusunog po', 'something is burning', 'daghang aso gikan sa outlet', 'nasusunog po, ano number ng bombero?', 'umuusok yung outlet, may alarm po ba?', 'fire! where is the exit?', 'may sunog, saan ang fire extinguisher?', 'I see smoke', 'the smoke is getting thick', 'the kitchen is on fire', 'the outlet melted', 'the gas tank exploded', 'nagdilaab ang kusina'].filter((s) => risk(s) !== 'safety'), []);
});
Deno.test('"how far", a dog, a smoking question and a prospect\'s safety question are no emergency', () => {
  assertEquals(['unsa kalayo ang mall?', 'unsa kalayo sa Robinsons?', 'pila kalayo sa airport', 'may aso kami', 'may aso po ba sa area?', 'naa mi aso', 'pwede ba ang aso', 'pwede po ba may aso kaming dala', 'pwede mag ihaw?', 'Can we smoke on the porch?', 'can I smoke outside?', 'is smoking allowed?', 'is there a smoke detector?', 'may smoke detector po ba?', 'may smoking area po ba?', 'pwede mag smoke?', 'where can I smoke?', 'no smoking po ba?', 'my husband smokes', 'malayo po ba sa SM?', 'bawal po ba manigarilyo?', 'may fire extinguisher ba?'].filter((s) => risk(s) === 'safety'), []);
});
