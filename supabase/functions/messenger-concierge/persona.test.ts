// deno test --no-check messenger-concierge/persona.test.ts
// D-268 / D-269: the tone gate for persona.ts. Whatever the flow does, every move passes the persona lint in every register, the
// REQUIRED disclosures are always carried, and Bislish never carries a Tagalog "po". A flow change cannot break these;
// a wording change that does fails here before it reaches a guest. A NEW export of persona.ts fails the coverage test
// until it has samples below.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import * as P from './persona.ts';
import { CAPACITY } from './persona.ts';
import { rateLine, type Flow, type Lang } from './booking.ts';
import { decisionInvite, lintReply, lookNudge, noPo, paragraphs, STAY_PAY_CAP, thinPo, toneRules, turnoverCheckinLine } from './voice.ts';
import { AIRBNB_URL, SITE_URL } from '../_shared/cascade-core/facts.ts';
import { scoreReply } from './golden-score.ts';

const LANGS = ['en', 'tl', 'bis'] as const;
const card: P.CardFacts = { resume: false, who: 'Ben Munez', range: 'Oct 20 to 22', nights: 2, pax: 2, phone: '09171234567', email: 'ben@example.com', total: '₱3,382', promos: [] };
const pay: P.PaymentFacts = { name: 'Ben', dates: 'Oct 20 to 22', ref: 'DIR-1', until: 'Sep 18 at 10:00 AM', rel: 'tomorrow', hold: true, due: '₱3,382' };

// ---- D-286: compose() fixtures ----
const ANSWER: Record<Lang, string> = {
  en: `For a month-long stay, the direct rate comes down to PHP 1,335 per night, about PHP 40,050 for 30 nights, and the longer stay includes drinking water and a mid-stay refresh.`,
  tl: `Para sa month-long stay po, PHP 1,335 per night ang direct rate, mga PHP 40,050 for 30 nights, kasama na ang drinking water at mid-stay refresh.`,
  bis: `Para sa month-long stay, PHP 1,335 per night ang direct rate, mga PHP 40,050 for 30 nights, apil na ang drinking water ug mid-stay refresh.`,
};
const ASK: Record<Lang, string> = { en: 'Which dates do you have in mind?', tl: 'Kailan po ninyo balak mag-stay?', bis: 'Kanus-a mo plano mag-stay?' };
const ctx = (o: Partial<P.ComposeCtx> = {}): P.ComposeCtx => ({ lang: 'en', name: 'Ben', greet: false, followUp: true, flowFollowUp: null,
  hostLine: '', quiet: false, look: '', decision: false, linkTurn: false, siteShown: false, datesKnown: false,
  held: { dates: false, pax: false, name: true }, prevBot: '', ...o, greetNow: o.greetNow ?? !!o.greet }); // a first reply is the initial message
const A = (l: Lang, ask: string | null = null) => ({ answer: ANSWER[l], ask });
const CARD_TAIL = `Here's your stay, ready whenever you are:\n📅 Oct 20 to 22 · 2 nights · 2 guests\n💰 Total ₱3,382`;
/** One of every shape: first reply, first with an ask, follow-up with and without a link, an ask, a host line, a look turn,
 *  a pay hold, a flow card. */
const COMPOSE_CASES = (l: Lang): Array<[Partial<P.ComposeCtx>, { answer: string; ask: string | null }]> => [
  [{ greet: true, followUp: false }, A(l)],
  [{ greet: true, followUp: false, name: null, held: { dates: false, pax: false, name: false } }, A(l, ASK[l])],
  [{ greet: true, followUp: false, datesKnown: true, held: { dates: true, pax: false, name: true } }, A(l)],
  [{ linkTurn: true }, A(l)],
  [{ linkTurn: true, siteShown: true }, A(l)],
  [{ datesKnown: true, siteShown: true }, A(l)],
  [{}, A(l, ASK[l])],
  [{ hostLine: P.discountHostLine(l) }, A(l)],
  [{ look: lookNudge('may pictures po ba?', l, { site: false, reviews: false }) }, A(l)],
  [{ look: lookNudge('legit ba?', l, { site: true, reviews: false }) }, A(l)],
  [{ quiet: true }, A(l)],
  [{ flowFollowUp: CARD_TAIL }, A(l)],
  [{ flowFollowUp: CARD_TAIL, seeHome: P.seeHomeLine('Ben', l) }, A(l)],
];
const NEXT_CASES: Array<Partial<P.ComposeCtx>> = [
  { greet: true, followUp: false }, { linkTurn: true }, { linkTurn: true, datesKnown: true }, { decision: true }, {},
];
const PAYF: P.PayFacts = { total: '₱3,382', dates: 'Oct 20 to 22', name: 'Ben', party: 'the two of you' };
const HELD: P.CardFacts = { ...card, ref: 'DIR-1', hold: true, until: 'Oct 7 at 2:00 PM', rel: 'tomorrow' };
const TONES = ['brisk', 'warm', 'gentle'] as const;
const PROMO: P.PromoFacts = { name: 'Anniversary Promotion', when: 'Oct 11 to 17', rate: 'PHP 1,543', base: 'PHP 1,780' };

/** Every guest-facing move, with the fact shapes it is called with. Fragments (partyName, datesOpen, relDayWord) are
 *  linted inside the sentences that carry them. */
const SAMPLES: Record<string, (l: Lang) => string[]> = {
  greeting: (l) => [P.greeting('Ben', l), P.greeting(null, l, true)],
  greetBlock: (l) => [P.greetBlock('Ben', l, true) + P.datesOpen('Oct 3 to 4', l) + '.'],
  botReply: (l) => [P.botReply('Ben', l), P.botReply(null, l)],
  SIGNATURE: () => [P.SIGNATURE],
  signFirst: (l) => [P.signFirst(`${P.greeting('Ben', l)}${P.firstDatesNudge(l)}`, true)],
  firstDatesNudge: (l) => [P.firstDatesNudge(l)],
  seeHomeLine: (l) => [P.seeHomeLine('Ana', l), P.seeHomeLine(null, l)],
  checkinAsk: (l) => [P.checkinAsk('Nov 30', l)],
  CASSY_INTRO: (l) => [P.CASSY_INTRO[l]],
  partyName: (l) => [1, 2, 3, 4].map((n) => P.openAck(P.datesOpen('Oct 3 to 4', l), n, l)),
  datesOpen: (l) => [P.openAck(P.datesOpen('the night of Oct 3', l), 2, l)],
  turnoverNotice: (l) => [`${P.openAck(P.datesOpen('Oct 8 to 11', l), 2, l)} ${P.turnoverNotice('Oct 8', l)}`], // incident 2026-10-07
  askedNoDates: (l) => [P.askedNoDates('January 8', l), P.askedNoDates(null, l)],
  datesChecking: (l) => [P.datesChecking('Oct 3 to 4', l) + '.'],
  datesReserved: (l) => [P.datesReserved('tonight (Sep 26)', l)],
  datesReservedNearest: (l) => [true, false].flatMap((one) => [true, false].map((ask) => P.datesReservedNearest('Sep 26 to 27', one ? 'Oct 2' : 'Oct 2 to 4', one, ask, l))),
  openAck: (l) => [P.openAck(P.datesOpen('Oct 20 to 22', l), 2, l)],
  openerText: (l) => [P.openerText(P.greeting('Ben', l), P.datesOpen('Oct 20 to 22', l), null, 2, l), P.openerText(P.greeting(null, l), '', ['Oct 20', 'Oct 22'], 3, l), P.openerText('', '', null, 1, l)],
  datesAsk: (l) => [P.datesAsk('Ben', 'Oct 5 to 7', l), P.datesAsk('', 'Oct 5 to 7', l)],
  nightsAsk: (l) => [P.nightsAsk('Oct 3', true, l), P.nightsAsk('Oct 3', false, l)],
  earliestCheckout: (l) => [P.earliestCheckout('Oct 3', 'Oct 4', l)],
  pastDate: (l) => [P.pastDate(l)],
  retryLine: (l) => (['dates', 'checkout', 'guests', 'details', 'that'] as const).map((w) => P.retryLine(w, P.partyAsk(l), l)),
  partyAsk: (l) => [P.partyAsk(l)],
  overCapacityLine: (l) => [P.overCapacityLine(6, l)],
  partyWelcome: (l) => [1, 2, 3, 4].map((n) => `${P.partyWelcome(n, l)}\n\n${P.detailsAsk('', l, false)}`),
  oneNight: (l) => [P.oneNight('PHP 1,780', l), `${P.oneNight('PHP 1,780', l)}\n\n${P.holdOffer(true, l)}`],
  nightsPrice: (l) => [`${P.nightsPrice(2, 'PHP 1,691', 'PHP 1,780', 'PHP 3,382', l)}\n\n${P.holdOffer(false, l, false)}`],
  promoOneNight: (l) => [P.promoOneNight('PHP 1,543', 'Anniversary Promotion', 'PHP 1,780', l)],
  promoAllNights: (l) => [P.promoAllNights(3, 'Anniversary Promotion', 'PHP 1,543', 'PHP 1,780', 'PHP 4,629', l)],
  staySum: (l) => [P.staySum(2, 'PHP 4,100', l)],
  promoMixed: (l) => [P.promoMixed({ n: 3, total: 'PHP 4,777', promoNights: 1, when: 'Oct 17', name: 'Anniversary Promotion', promoRate: 'PHP 1,543', rest: 2, restRate: 'PHP 1,617', std: 'PHP 1,780' }, l)],
  ARRIVE_CLOSE: () => [P.ARRIVE_CLOSE],
  holdOffer: (l) => [P.holdOffer(true, l), P.holdOffer(false, l), P.holdOffer(false, l, false)],
  choiceAck: (l) => [`${P.choiceAck('Oct 2', l)} ${P.partyAsk(l)}`],
  detailsAsk: (l) => [P.detailsAsk('Suzanne', l), P.detailsAsk('', l), P.detailsAsk('', l, false), P.detailsAsk('Maria', l, true, 'night'), P.detailsAsk('Maria', l, true, 'thanks'), P.detailsAsk('', l, true, 'night')],
  nextDetail: (l) => (['name', 'phone', 'email'] as const).flatMap((m) => [P.nextDetail(m, 'Ben', l), P.nextDetail(m, 'Ben', l, true)]),
  fullNameAfter: (l) => [P.fullNameAfter(l)],
  stayCard: (l) => [P.stayCard(card, l), P.stayCard({ ...HELD, resume: true, pax: 3, children: 1 }, l), P.stayCard({ ...HELD, hold: false, until: null }, l)],
  // SPEC-39 3.6b; s138: 3 tones per register, the full stay amount and the separate deposit, each alone and under the card it rides with
  payNudge: (l) => TONES.map((t) => P.payNudge(PAYF, t, l)),
  // s138 (D-428): "yes" / "ok" after the QR, and the 28+ nights line (the host arranges it)
  qrAckLine: (l) => [P.qrAckLine('Ben', '₱3,382', l), P.qrAckLine('', '₱3,382', l)],
  longStayLine: (l) => [P.longStayLine(l)],
  DISCOUNT_HOST_PAST: (l) => [P.DISCOUNT_HOST_PAST[l]],
  greetBack: () => [P.greetBack('Our direct rate starts at PHP 1,780 per night.', 'Ben'), P.greetBack('Yes, parking is free.', null)],
  cancelReply: (l) => [P.cancelReply(l)],
  holdCancelLine: (l) => (['cancel', 'receipt', 'change'] as const).map((k) => P.holdCancelLine(k, 'Ben Munez', 'Oct 20 to 22', l)),
  paidClaimLine: (l) => [P.paidClaimLine(true, 'Ben', 'DIR-1', l), P.paidClaimLine(false, null, 'DIR-1', l)],
  strayReceiptLine: (l) => [P.strayReceiptLine('Ben', l)],
  payHow: (l) => [`${P.payHow('Ben', l, true)}\n\n${P.nextDetail('phone', 'Ben', l)}`, P.payHow(null, l, false)],
  paymentPromise: (l) => [P.paymentPromise(l)],
  paymentMessage: (l) => [P.paymentMessage(pay, l), P.paymentMessage({ ...pay, hold: false }, l), P.paymentMessage({ ...pay, name: '', hold: false }, l)],
  relDayWord: (l) => [P.paymentMessage({ ...pay, rel: P.relDayWord(0, l) }, l)],
  houseRule: (l) => (['party', 'pets', 'guests'] as const).map((k) => P.houseRule(k, l)),
  PET_OPTIONS: () => [...P.PET_OPTIONS],
  discountHostLine: (l) => [`Booking directly gives our best rate, and the nightly rate goes down the longer you stay. ${P.discountHostLine(l)}`],
  // D-311.6 / D-311.1 / D-311.8 (session 75): the haggle reply, the promo answer and the warm clause on a short rate answer.
  haggleLine: (l) => [`${P.haggleLine(l)} ${P.discountHostLine(l)}\n\n${P.haggleHold('Oct 26 to 29', l)}`],
  haggleHold: (l) => [P.haggleHold('Oct 26 to 29', l), P.haggleHold(null, l)],
  directBetter: (l) => [P.directBetter(l)],
  hostPromoLine: (l) => [P.hostPromoLine(['Stay 7, pay 6'], l)],
  promoLine: (l) => [P.promoLine([PROMO], l), P.promoLine([], l), P.promoLine([], l, ['Stay 7, pay 6'])],
  promoFirst: (l) => [P.promoFirst('We completely understand wanting the best value for your stay.', [PROMO], l)],
  warmClause: (l) => [`Our direct rate starts at PHP 1,780 per night. ${P.warmClause(l)}`, `Yes, there is a water dispenser with complimentary drinking water. ${P.warmClause(l, true)}`], // s78: and the booked variant
  payTermsLine: (l) => [P.payTermsLine('Angel', l, { total: '₱5,073', paid: false }), P.payTermsLine(null, l, { total: '₱5,073', paid: true })], // s78
  // Session 58: the fixed turns index.ts sends.
  HANDOFF: () => Object.values(P.HANDOFF).filter(Boolean),
  ATTACHMENT_REPLY: () => [P.ATTACHMENT_REPLY],
  ACK_SUGGEST: () => [P.ACK_SUGGEST],
  datesFirstLine: (l) => [true, false].flatMap((f) => [P.datesFirstLine('Ben', l, f), P.datesFirstLine(null, l, f)]),
  closers: (l) => [true, false].flatMap((t) => [...P.closers('Ben', l, t), ...P.closers(null, l, t)]),
  nudgeSite: (l) => [`The nearest mall is ten minutes by car.\n\n${P.nudgeSite(l)}`],
  nudgeDates: (l) => [`${P.nudgeDates(l)} ${P.nudgeSite(l)}`, P.nudgeDates(l)],
  nudgeReady: (l) => [P.nudgeReady(l)],
  datesTaken: (l) => [P.datesTaken(l)],
  pastStayAsk: (l) => [P.pastStayAsk(l)],
  submitFailed: (l) => [P.submitFailed(l)],
  receiptThanks: (l) => [P.receiptThanks('Ben Munez', l), P.receiptThanks(null, l)],
  receiptAlready: (l) => [P.receiptAlready(l)],
  receiptLapsed: (l) => [P.receiptLapsed('hold', l), P.receiptLapsed('link', l)],
  receiptRetry: (l) => [P.receiptRetry(l)],
  handoffFollowUp: (l) => [P.handoffFollowUp(l)],
  accessVerify: (l) => [P.accessVerify(l)],
  priorityAsk: (l) => [P.priorityAsk(l)],
  priorityRetry: (l) => [P.priorityRetry(l)],
  houseVerifyAsk: (l) => [P.houseVerifyAsk(l)],
  priorityVerified: (l) => [P.priorityVerified('Allyssa', l), P.priorityVerified('Guest', l), P.priorityVerified(null, l)],
  priorityUnmatched: (l) => [P.priorityUnmatched(l)],
  attachmentNoted: (l) => [P.attachmentNoted(l)],
  idThanks: (l) => [P.idThanks(l)], // SPEC-45
  voiceNote: (l) => [P.voiceNote(l)],
  welcomeBack: () => [P.welcomeBack('Joseph', 'Oct 2 to 4'), P.welcomeBack('there', '')],
  // D-286: the frame compose() writes around the model's answer - every shape it can emit.
  compose: (l) => COMPOSE_CASES(l).map(([o, a]) => P.compose(a, ctx({ lang: l, ...o })).reply),
  nextStep: (l) => NEXT_CASES.map((o) => P.nextStep(ctx({ lang: l, ...o }), null)).filter(Boolean),
  cleanAnswer: (l) => [P.cleanAnswer(ANSWER[l] + ' We can arrange the booking right here in the chat, or you may secure your dates on our site:\n👉 ' + SITE_URL, { greeted: true, followUp: false }).text],
  closeLine: (l) => [P.closeLine(l, ''), P.closeLine(l, P.closeLine(l, ''))],
};
/** Lloyd approved these word for word: they carry his "!" greeting and up to six purposeful "po" (voice.test.ts pins them). */
const APPROVED = new Set(['greeting', 'greetBlock', 'botReply', 'CASSY_INTRO', 'paymentMessage', 'relDayWord', 'paymentPromise']);
/** The guest lines voice.ts composes (invites, the chat route, the turnover line, the look block): same gate. */
const VOICE_LINES = (l: Lang) => [decisionInvite(l, SITE_URL),
  turnoverCheckinLine('Oct 2', l), lookNudge('may pictures po ba?', l, { site: false, reviews: false }), lookNudge('legit ba ni?', l, { site: true, reviews: false })];

Deno.test('every persona export has samples, so a new move cannot skip the tone gate', () => {
  const skip = new Set(['pick', 'CAPACITY', 'first', 'addressName', 'echoOf', 'DIRECT_BETTER_RE', 'PREP_PROMISE_RE', 'dedupeAssembly', 'OPENERS', 'openerIndex', 'LONG_CHAT', 'LONG_CHAT_NOTE', 'PET_RE', 'petAsk', 'offersPet']); // helpers and host-facing text, not guest lines
  for (const k of Object.keys(P)) if (!skip.has(k)) assert(k in SAMPLES, `persona.ts exports ${k} with no samples in persona.test.ts`);
});

Deno.test('every persona move passes the lint and the voice rules in all three registers', () => {
  for (const lang of LANGS) for (const [name, make] of Object.entries(SAMPLES)) for (const m of make(lang)) {
    assertEquals([...lintReply(m), ...toneRules(m, lang, APPROVED.has(name))], [], `${name}/${lang}: ${m.slice(0, 90)}`);
    assert(!/undefined|NaN/.test(m), `${name}/${lang}: a rendered guest line holds undefined or NaN`); // s138 fix round 1 (F6)
  }
});

Deno.test('the lines voice.ts composes pass the same gate in all three registers', () => {
  // D-321: the turnover line is Lloyd's word for word (three "po" in Taglish) - held to the approved gate, like paymentMessage.
  // A Bisaya guest is answered in English, and the guard's noPo takes the line's "po" out before it is sent (D-311.8).
  for (const lang of LANGS) for (const m0 of VOICE_LINES(lang)) { const m = lang === 'bis' && m0 === turnoverCheckinLine('Oct 2', lang) ? noPo(m0) : m0; assertEquals([...lintReply(m), ...toneRules(m, lang, m === turnoverCheckinLine('Oct 2', lang))], [], `${lang}: ${m.slice(0, 90)}`); }
});

Deno.test('the gate itself catches what it is for (a check that cannot fail proves nothing)', () => {
  assertEquals(toneRules('Book now, only 2 nights left.'), ['urgency']);
  assertEquals(toneRules('Thank you. 🌿 See you soon.'), ['leaf_not_at_close']);
  assertEquals(toneRules('Salamat po.', 'bis'), ['po_in_bislish']);
  assertEquals(toneRules('Welcome, the two of you.', 'tl'), ['two_of_you_in_taglish']);
  assertEquals(toneRules('See you soon!'), ['exclamation']);
  assertEquals(toneRules('Hi Ben! See you soon.'), []);
  assertEquals(toneRules('Opo po, sige po, salamat po.'), ['po_over_two']);
  assertEquals(toneRules('Opo po, sige po, salamat po.', 'tl', true), []);
});

Deno.test('session 58: no raw error code and no "Thank you, po." reaches a guest', () => {
  for (const lang of LANGS) {
    assert(!/,\s*po\./.test(P.receiptThanks(null, lang)), lang);
    assert(P.receiptThanks('Ben Munez', lang).includes('Ben.'), lang);
    for (const m of [P.submitFailed(lang), P.receiptRetry(lang)]) assert(!/_|\(|error/i.test(m), `${lang}: ${m}`);
  }
});

Deno.test('the REQUIRED disclosures are carried whatever the wording', () => {
  for (const lang of LANGS) {
    assert(P.partyAsk(lang).includes(CAPACITY[lang]), `partyAsk ${lang}`);
    assert(P.overCapacityLine(5, lang).includes(CAPACITY[lang]), `overCapacityLine ${lang}`);
    // s138 (D-430): the deposit is P800 and its return window is said on the card; the nudge names the deposit and the full amount
    assert(P.stayCard(card, lang).includes('₱800 refundable security deposit') && P.stayCard(card, lang).includes('within 3 business days after check-out'), `card deposit ${lang}`);
    for (const t of TONES) assert(/₱800 (refundable )?(security )?deposit/.test(P.payNudge(PAYF, t, lang)) && P.payNudge(PAYF, t, lang).includes('full ₱3,382'), `payNudge ${t} ${lang}`);
  }
  for (const l of ['en', 'tl', 'bis'] as const) assert(/up to 3 guests, (children included|kasama na ang mga bata|apil na ang mga bata)/.test(CAPACITY[l]), l);
});

Deno.test('the details are asked in one message, and the name is used once when known', () => {
  for (const lang of LANGS) {
    const d = P.detailsAsk('Suzanne', lang);
    assert(/name/i.test(d) && /mobile/i.test(d) && /email/i.test(d), `${lang}: ${d}`);
    assertEquals(d.split('Suzanne').length - 1, 1, lang);
  }
});

Deno.test('the party is named in the register: kayong dalawa / dalawa kayo in Taglish, never the two of you', () => {
  assertEquals([1, 2, 3, 4].map((n) => P.partyName(n, 'tl')), ['you', 'kayong dalawa', 'kayong tatlo', 'kayong apat']);
  assertEquals([1, 2, 3].map((n) => P.partyName(n, 'en')), ['you', 'the two of you', 'your party of 3']);
  assertEquals(P.partyWelcome(2, 'tl'), 'Noted po, dalawa kayo. We\'re looking forward to welcoming you.');
  assertEquals(P.partyWelcome(2, 'en'), 'The two of you, then, and we\'re already looking forward to it.');
});

Deno.test('every offer asks the same one-yes question: the price path, the offer step and the reserved line', () => {
  for (const lang of LANGS) {
    const q = P.holdOffer(true, lang, false);
    assert(P.datesReservedNearest('tonight (Sep 26)', 'Oct 2', true, true, lang).includes(q), `reserved ${lang}`);
    assert(/already reserved|reserved na/.test(P.datesReservedNearest('Sep 26 to 27', 'Oct 2', true, true, lang)), `index.ts RESERVED_RE ${lang}`);
  }
});

// ---- D-286: the model writes only the answer; compose() writes the frame (DESIGN-model-answers-code-composes section 1) ----
const leaves = (s: string) => (s.match(/🌿/gu) ?? []).length;
const po = (s: string) => (s.match(/\bpo\b/gi) ?? []).length;
const endsOnLink = (s: string) => /(👉|⭐|🏡)[^\n]*https?:\/\/\S+\s*$/.test(s.trim());

Deno.test('D-286 / SPEC-39 nextStep: one next step, first match wins - the first reply asks the dates, the link only when asked for', () => {
  for (const l of LANGS) {
    const n = (o: Partial<P.ComposeCtx>, ask: string | null = null) => P.nextStep(ctx({ lang: l, ...o }), ask);
    assertEquals(n({ flowFollowUp: CARD_TAIL }), '', `1 mid-flow ${l}`);                       // the flow's card is the step
    assertEquals(n({ quiet: true, linkTurn: true }, ASK[l]), '', `2 quiet ${l}`);              // pay hold, staying, host matter
    // 6 (D-299.10): first contact - the dates question, never the link, before any look block
    assertEquals(n({ greet: true, followUp: false }), P.firstDatesNudge(l), `6 first ${l}`);
    assert(!n({ greet: true, followUp: false }).includes(SITE_URL), l);
    assertEquals(n({ greet: true, followUp: false, datesKnown: true }), '', `6 first, dates known ${l}`);
    assertEquals(n({ greet: true, followUp: false, look: lookNudge('may pictures po ba?', l, { site: false, reviews: false }) }), P.firstDatesNudge(l), `6 first beats look ${l}`);
    const look = lookNudge('may pictures po ba?', l, { site: false, reviews: false });
    const lk = n({ look, linkTurn: true }, ASK[l]);
    assert(lk.includes(SITE_URL) && lk.includes(AIRBNB_URL) && /chat/i.test(lk), `3 look carries both routes ${l}: ${lk}`);
    assertEquals(n({}, ASK[l]), ASK[l], `4 ask ${l}`);
    assertEquals(n({ held: { dates: true, pax: false, name: true }, datesKnown: true }, 'Which dates would you like?'), '', `4 a held slot is not asked ${l}`);
    assertEquals(n({ decision: true, siteShown: true }), decisionInvite(l, SITE_URL), `5 decision ${l}`);
    // 6b (D-300.2): the site when asked for, once in a stretch
    assertEquals(n({ linkTurn: true }), P.nudgeSite(l), `6b asked, dates unknown ${l}`);
    assertEquals(n({ linkTurn: true, datesKnown: true }), P.nudgeReady(l), `6b asked, dates known ${l}`);
    assertEquals(n({ linkTurn: true, siteShown: true }), P.nudgeDates(l), `6b already shown ${l}`);
    // 7: a rate or fact turn - the dates question or nothing, never the site
    assertEquals(n({}), P.nudgeDates(l), `7 dates unknown ${l}`);
    assertEquals(n({ datesKnown: true }), '', `7 dates known: no unprompted link ${l}`);
  }
});

Deno.test('D-286 cleanAnswer: the model frame goes - greeting, Cassy, links, invitations, closes, leaves - and is logged', () => {
  const url = SITE_URL;
  const g = P.cleanAnswer(`Hi Ben! Thank you for reaching out to Cascade Hideaway. I'm Cassy, the home's digital concierge. For a month-long stay, the rate is PHP 1,335 per night.`, { greeted: true, followUp: false, name: 'Ben' });
  assertEquals(g.text, 'For a month-long stay, the rate is PHP 1,335 per night.');
  assert(g.stripped.length >= 2);
  assertEquals(P.cleanAnswer(`Hi Ben, yes po, may wifi.`, { greeted: false, followUp: true }).text, 'Ben, yes po, may wifi.');
  assertEquals(P.cleanAnswer(`Hi Ben, welcome back. Yes, the wifi is fibre.`, { greeted: false, followUp: false }).text, 'Hi Ben, welcome back. Yes, the wifi is fibre.'); // a long-gap return keeps its salutation (SPEC-21)
  assertEquals(P.cleanAnswer(`Yes, parking is free.\n\nYou may check availability on our site:\n👉 ${url}`, { greeted: false, followUp: true }).text, 'Yes, parking is free.');
  assertEquals(P.cleanAnswer(`Yes, parking is free. We can arrange the booking right here in the chat, or you may secure your dates on our site.`, { greeted: false, followUp: true }).text, 'Yes, parking is free.');
  const closes = P.cleanAnswer(`Ben, yes - the PHP 800 refundable deposit applies to every stay.\n\nWe're here if you have any other questions.\n\nWe'll have everything prepared before you arrive. 🌿`, { greeted: false, followUp: true });
  assertEquals(closes.text, 'Ben, yes - the PHP 800 refundable deposit applies to every stay.');
  assertEquals(leaves(P.cleanAnswer('Yes, there is a kitchen. 🌿 It has an induction cooker.', { greeted: false, followUp: true }).text), 0);
  assertEquals(P.cleanAnswer('Yes.', { greeted: false, followUp: true }).stripped, []);
  assertEquals(P.cleanAnswer(`Airbnb reviews: ${AIRBNB_URL}`, { greeted: false, followUp: true }).text, '');   // an answer that was only frame is empty
});

Deno.test('D-286 closeLine: one 🌿 at the end, never the previous reply close', () => {
  for (const l of LANGS) {
    const a = P.closeLine(l, ''), b = P.closeLine(l, `Something.\n\n${a}`);
    assert(a.endsWith('🌿') && leaves(a) === 1, a);
    assert(a !== b, `${l}: ${a} twice`);
  }
});

Deno.test('SPEC-39 compose (D-299.10, D-300.1): the first reply is greeting, answer, one dates question, signed - no link, no introduction', () => {
  for (const l of LANGS) {
    const live = { ...A(l), answer: l === 'en' ? `For a month-long stay, Ben, the direct rate is PHP 1,335 per night, about PHP 37,380 for 28 nights.` : ANSWER[l] };
    const r = P.compose(live, ctx({ lang: l, greet: true, followUp: false })).reply, ps = paragraphs(r);
    assert(r.endsWith(`\n\n${P.SIGNATURE}`), `signed ${l}: ${r}`);
    assertEquals(r.split('Cassy').length - 1, 1, `Cassy only in the signature ${l}`);
    assert(!r.includes('https') && !/digital concierge/.test(r), `${l}: ${r}`);
    assertEquals((r.match(/\?/g) ?? []).length, 1, `one question ${l}: ${r}`);
    assert(ps.length <= 4, `${l}: ${r}`);
    assertEquals((r.match(/\bBen\b/g) ?? []).length, 1, `name once ${l}: ${r}`);
    assertEquals(leaves(r), 0, l);
    assertEquals([...lintReply(r, 'How much for a month-long stay?', { firstTurn: true }), ...toneRules(r, l)], [], `${l}: ${r}`);
    const s = scoreReply({ guest: 'How much for a month-long stay?', reply: r, prevReply: null, kind: 'model', lang: l, firstTurn: true, siteUrl: SITE_URL, name: 'Ben' });
    for (const k of ['R1', 'R4', 'R7', 'R10', 'X'] as const) assertEquals(s[k], null, `${k} ${l}: ${r}`);
    // Q2: a nameless first contact - the model's own question (name or dates) gives way to the code's dates question
    const q = P.compose(A(l, ASK[l]), ctx({ lang: l, name: null, greet: true, followUp: false, held: { dates: false, pax: false, name: false } })).reply;
    assert(!q.includes(ASK[l]) && q.includes(P.firstDatesNudge(l).replace(/ po\b/g, '').slice(-25)), `${l}: ${q}`);
    // a follow-up is never signed
    assert(!P.compose(A(l), ctx({ lang: l })).reply.includes(P.SIGNATURE), l);
    assert(!P.compose(A(l), ctx({ lang: l, linkTurn: true })).reply.includes(P.SIGNATURE), l);
  }
  // signFirst: once, only when greetNow
  // audit fix: one flag - a returning guest after 12 h (no greeting, a follow-up shape) is the initial message too, so signed
  for (const l of LANGS) {
    const back = P.compose(A(l), ctx({ lang: l, greet: false, greetNow: true, followUp: false })).reply;
    assert(back.endsWith(`\n\n${P.SIGNATURE}`) && !back.includes('https'), `${l}: ${back}`);
    assert(!P.compose(A(l), ctx({ lang: l, greet: false, greetNow: false })).reply.includes(P.SIGNATURE), l);
  }
  assertEquals(P.signFirst('Hi.', false), 'Hi.');
  assertEquals(P.signFirst(P.signFirst('Hi.', true), true), `Hi.\n\n${P.SIGNATURE}`);
});

Deno.test('SPEC-39 3.6b: the stay-and-payment message passes the gate in 3 tones x 3 registers, every fact carried', () => {
  for (const l of LANGS) for (const t of TONES) {
    const m = thinPo(`${P.stayCard(HELD, l)}\n\n${P.payNudge(PAYF, t, l)}`, l === 'bis' ? 0 : 2);
    assertEquals([...lintReply(m, '', { cap: STAY_PAY_CAP }), ...toneRules(m, l)], [], `${t}/${l}: ${m.length} ${m}`);
    for (const k of ['0956 011 5744', '₱800', '₱3,382', 'QR below', 'DIR-1']) assert(m.includes(k), `${k} ${t}/${l}`);
    assert(!/reservation fee|balance|1,000|quick "full"/.test(m), `${t}/${l}: no fee, balance or P1,000`);
    assert(!m.includes('!') && (m.match(/\?/g) ?? []).length <= 1, `${t}/${l}`);
  }
  assert(/secures these dates/.test(P.payNudge(PAYF, 'brisk', 'en')) && /by the day before check-in/.test(P.payNudge(PAYF, 'brisk', 'en')));
  assert(/No rush at all/.test(P.payNudge(PAYF, 'gentle', 'en')) && /nothing is charged/.test(P.payNudge(PAYF, 'gentle', 'en')));
  assert(/delighted to have the two of you/.test(P.payNudge(PAYF, 'warm', 'en')));
});

Deno.test('SPEC-39 3.3 (D-300.4): the host line is English in every register; every past wording is still recognised', () => {
  for (const l of LANGS) assertEquals(P.discountHostLine(l), P.discountHostLine('en'));
  assertEquals(Object.values(P.DISCOUNT_HOST_PAST).length, 3);
  const samples = {
    tl: `Naiintindihan po namin, Ana, and we'd like the stay to feel worth it. Para sa 3 nights ninyo, ₱5,073 na po ang direct rate, kasama na ang cleaning at drinking water. Our host also looks at special requests personally, so we've shared your message with them.\n\nWould it help if we hold Oct 20 to 23 for you while they take a look?`,
    en: `We understand, Ben, and we'd like the stay to feel worth it. For your 3 nights the direct rate comes to ₱5,073, with cleaning and drinking water included. Our host also looks at special requests personally, so we've shared your message with them.\n\nWould it help if we hold Oct 20 to 23 for you while they take a look?`,
    bis: `Sabot mi, Ben, and we'd like the stay to feel worth it. Para sa inyong 3 nights, ₱5,073 ang direct rate, apil na ang cleaning ug drinking water. Our host also looks at special requests personally, so we've shared your message with them.\n\nMakatabang ba kung i-hold namo ang Oct 20 to 23 para ninyo while they take a look?`,
  };
  for (const [l, m] of Object.entries(samples) as [Lang, string][]) {
    assertEquals([...lintReply(m, 'medyo mahal po'), ...toneRules(m, l)], [], l);
    assertEquals((m.match(/\?/g) ?? []).length, 1, l);
    assertEquals((m.match(/₱[\d,]+/g) ?? []).length, 1, l);
    assert(m.includes(P.discountHostLine(l)) && !/%|per night|unfortunately|pasensya/i.test(m), l);
  }
});

Deno.test('SPEC-39 3.9 (D-300.5): "are you a bot?" is short, honest, names Marifel and the team', () => {
  for (const l of LANGS) {
    const r = P.botReply('Ben', l);
    assert(r.length < 240 && r.includes('Marifel') && r.includes('AI assistant') && r.includes('Cassy') && /digital concierge/.test(r), `${l}: ${r}`);
    assert(!r.includes('!') && !/glad to help|rates, dates, directions/.test(r), l);
    assertEquals(r.split(/(?<=[.!?])\s+/).length, 3, `the yes, the disclosure, the reassurance ${l}`);
    assertEquals(lintReply(r, 'are you a bot?'), [], l);
  }
  assert(P.botReply(null, 'en').startsWith("Yes. I'm Cassy"));
});

Deno.test('D-286 compose: a follow-up ends on its one next step, and closes only after a link', () => {
  for (const l of LANGS) {
    const prev = `Earlier reply.\n\n${P.closeLine(l, '')}`;
    const linked = P.compose(A(l), ctx({ lang: l, linkTurn: true, prevBot: prev })).reply;
    assert(linked.trimEnd().endsWith('🌿') && leaves(linked) === 1, `close after link ${l}: ${linked}`);
    assert(!linked.endsWith(P.closeLine(l, '')), `not the previous close ${l}`);
    assert(!/^(hi|hello)\b/i.test(linked), l);
    const unlinked = P.compose(A(l), ctx({ lang: l })).reply;
    assert(unlinked.endsWith(P.nudgeDates(l).replace(/ po\b/g, '').slice(-20)) && leaves(unlinked) === 0, `no link, no close ${l}: ${unlinked}`);
    const asked = P.compose(A(l, ASK[l]), ctx({ lang: l })).reply;
    assert(asked.endsWith(ASK[l].replace(/ po\b/g, '').slice(-10)) && leaves(asked) === 0, `the ask ends it ${l}: ${asked}`);
    for (const r of [linked, unlinked, asked]) assert(paragraphs(r).length <= 4, `${l}: ${r}`);
  }
});

Deno.test('D-286 compose: host line once in the answer, look turn one invitation, quiet and flow turns add nothing', () => {
  for (const l of LANGS) {
    const host = P.compose(A(l), ctx({ lang: l, hostLine: P.discountHostLine(l) })).reply;
    assertEquals(host.split(P.discountHostLine(l)).length - 1, 1, l);
    assert(paragraphs(host)[0].includes(P.discountHostLine(l)), `joined to the answer ${l}: ${host}`);
    const look = P.compose(A(l), ctx({ lang: l, look: lookNudge('may pictures po ba?', l, { site: false, reviews: false }) })).reply;
    assertEquals(paragraphs(look).filter((p) => p.includes(SITE_URL)).length, 1, `${l}: ${look}`);
    assert(/chat/i.test(look), l);
    // a staying guest's or a paying guest's own question stays in the answer; nothing else is added
    assertEquals(P.compose(A(l, ASK[l]), ctx({ lang: l, quiet: true, linkTurn: true })).reply, `${ANSWER[l]} ${ASK[l]}`);
    assertEquals(P.compose(A(l), ctx({ lang: l, flowFollowUp: CARD_TAIL })).reply, `${ANSWER[l]}\n\n${CARD_TAIL}`);
    // D-300.2 mid-booking: "may pictures?" - the photos and the site once, then the flow's own ask
    const see = P.compose(A(l), ctx({ lang: l, flowFollowUp: CARD_TAIL, seeHome: P.seeHomeLine('Ana', l) })).reply;
    assert(see.endsWith(CARD_TAIL) && see.includes(SITE_URL) && see.indexOf(SITE_URL) < see.indexOf(CARD_TAIL), `${l}: ${see}`);
  }
});

Deno.test('D-286 compose: "po" thinned over the whole message - two in Taglish, none in Bislish', () => {
  const heavy = { answer: 'Opo, may wifi po kami. Fibre po ito, at mabilis po talaga para sa work po.', ask: null };
  assert(po(P.compose(heavy, ctx({ lang: 'tl', linkTurn: true })).reply) <= 2);
  assertEquals(po(P.compose(heavy, ctx({ lang: 'bis', linkTurn: true })).reply), 0);
});

// Golden AFTER 2026-09-30 (x3): reg-bisaya-three-turns and s63-deposit-bis closed on the same dates line twice (R8); the
// model's one sentence of care was stripped when no code close followed it, so replies scored cold (R3).
Deno.test('D-286 golden AFTER: the dates line is not the next step twice in a row', () => {
  for (const l of LANGS) {
    const prev = `Earlier answer.\n\n${P.nudgeDates(l)}`;
    assertEquals(P.nextStep(ctx({ lang: l, prevBot: prev }), null), '', l);
    assertEquals(P.nextStep(ctx({ lang: l, prevBot: 'Earlier answer.' }), null), P.nudgeDates(l), l);
  }
});
Deno.test('D-286 golden AFTER: the answer keeps its sentence of care unless code closes the message', () => {
  const care = `Yes, the Wi-Fi is fibre. We'd love to host you.`;
  assertEquals(P.cleanAnswer(care, { greeted: false, followUp: true }).text, care);
  assertEquals(P.cleanAnswer(care, { greeted: false, followUp: true, codeCloses: true }).text, 'Yes, the Wi-Fi is fibre.');
  // never kept: the prospect promise and the "any questions" closer (the Monday live faults)
  assertEquals(P.cleanAnswer(`Yes. We'll have everything prepared before you arrive. We're here if you have any other questions.`, { greeted: false, followUp: true }).text, 'Yes.');
  // compose: no link step, so the care stays; a link step brings closeLine, so the model close goes
  const unlinked = P.compose({ answer: care, ask: null }, ctx({})).reply;
  assert(unlinked.includes('love to host you'), unlinked);
  const linked = P.compose({ answer: care, ask: null }, ctx({ linkTurn: true })).reply;
  assert(!linked.includes('love to host you') && linked.trimEnd().endsWith('🌿'), linked);
});

// Golden AFTER #2 2026-09-30 (s63-month-en, s63-deposit-en, s63-month-tl): the code's stay figures plus the sentence of care
// made one answer paragraph of 330-360 characters (R10), and pushed the ask into a paragraph of its own.
Deno.test('D-286 golden AFTER #2: a long answer paragraph splits at a sentence, and the ask joins the second half', () => {
  const long = `For a month-long stay, your direct rate comes down to PHP 1,335 per night from the standard PHP 1,780, so that's about PHP 40,050 for the stay instead of PHP 53,400. You'll keep about PHP 13,350, plus we'll provide drinking water for the stay and a complimentary mid-stay refresh with fresh linens and towels, so you can settle in comfortably for the month.`;
  assert(long.length > 320);
  for (const o of [{ greet: true, followUp: false }, {}] as Partial<P.ComposeCtx>[]) {
    const r = P.compose({ answer: long, ask: 'Which dates do you have in mind?' }, ctx(o)).reply;
    const ps = paragraphs(r);
    assert(ps.every((p) => p.replace(/\n[^\n]*https?:\/\/[^\n]*/g, '').length <= 320), r);
    assert(ps.length <= 4, r);
    // the first reply asks with the code's own dates question (SPEC-39), a follow-up with the model's
    assert(r.includes('PHP 40,050') && r.includes('PHP 13,350') && r.includes(o.greet ? 'Which dates are you looking at?' : 'Which dates do you have in mind?'), r);
  }
  const short = 'Yes, there is free parking.';
  assertEquals(P.compose({ answer: short, ask: null }, ctx({ quiet: true })).reply, short);
});

// Golden AFTER #3 + live tl probe 2026-09-30 (s63-month-tl, 705-746 characters): the model wrote its own Taglish dates
// nudge inside the answer ("Kung may dates na kayo in mind, i-share lang dito..."), then asked for dates, then the code's
// invitation followed - three calls to action. The nudge goes when the ask or the next step already asks for dates.
Deno.test('D-286 golden AFTER #3: a share-your-dates line in the answer goes when the ask or the next step asks for dates', () => {
  const tlAnswer = `Para sa 30 nights po, bumababa ang direct rate namin sa PHP 1,335 per night mula sa standard PHP 1,780, kaya mga PHP 40,050 para sa buong stay imbes na PHP 53,400. Makakatipid po kayo ng mga PHP 13,350, at kasama na rin ang drinking water for the stay at complimentary mid-stay refresh with fresh linens and towels.\n\nKung may dates na kayo in mind, i-share lang dito para ma-check namin ang availability for you.`;
  const live = P.compose({ answer: tlAnswer, ask: 'May dates na ba kayo for your month-long stay?' }, ctx({ lang: 'tl', greet: true, followUp: false })).reply;
  assert(!/i-share lang dito para ma-check/.test(live), live);
  assert(/Kailan (po )?ninyo gustong mag-stay/.test(live) && live.includes('PHP 40,050'), live); // SPEC-39: the code's dates question, not the model's
  assert(live.length <= 700, `${live.length}: ${live}`);
  const en = `Yes, there's free parking in front of the unit. If you have dates in mind, share them here and we'll check them for you.`;
  assertEquals(P.compose({ answer: en, ask: null }, ctx({})).reply.includes('share them here'), false); // the next step is the dates line
  // no dates ask anywhere else in the message: the model's own line is the only one, so it stays
  assert(P.compose({ answer: en, ask: null }, ctx({ datesKnown: true, siteShown: true })).reply.includes('share them here'));
  // a question is the ask, never dropped as a nudge
  assert(P.cleanAnswer('Which dates do you have in mind?', { greeted: false, followUp: true, datesAsked: true }).text.includes('Which dates'));
});

Deno.test('s138 F6: payment messages built from the real PaymentFacts shape carry the amount and never undefined or NaN', () => {
  for (const l of LANGS) for (const hold of [true, false]) {
    const m = P.paymentMessage({ ...pay, hold, until: hold ? pay.until : null }, l);
    assert(m.includes('₱3,382') && !/undefined|NaN/.test(m), `${l}/${hold}: ${m}`);
  }
});
