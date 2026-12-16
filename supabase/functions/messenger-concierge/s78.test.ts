// deno test --no-check -A messenger-concierge/s78.test.ts
// s78 (TASKS #6 + #8): Angel's real turns (s77-angel-review.md) and REVIEW-messenger-2026-10-08 G8-G11, replayed through the
// real handle() with the probe effects, an in-memory calendar and a stubbed model (no network), plus the pure pieces.
// Calendar: another guest checks out Oct 19 (turnover), Angel holds Oct 19 to 22; now is Oct 18 (inside five days).
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { answer, guestLang, payTiming, type Flow } from './booking.ts';
import * as P from './persona.ts';
import { dropRepeats, lintReply, setTurnoverCheckin, turnoverCheckinLine } from './voice.ts';
import { setProviderKey } from '../_shared/cascade-core/providers.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, haggleRest, probeEffects } = await import('./index.ts');

const now = new Date('2026-10-18T01:55:00Z');
const ago = (m: number) => new Date(now.getTime() - m * 60_000).toISOString();
const CAL = [
  { checkin_date: '2026-10-16', checkout_date: '2026-10-19', status: 'confirmed', guest_name: 'Shaneen', raw_summary: 'Airbnb', source: 'airbnb' },
  { checkin_date: '2026-10-25', checkout_date: '2026-10-27', status: 'confirmed', guest_name: null, raw_summary: 'Blocked', source: 'airbnb' },
];
type Call = { fx: string; text?: string; detail?: { risk?: string; note?: string } };
// deno-lint-ignore no-explicit-any
function fakeDb(row: any) {
  // deno-lint-ignore no-explicit-any
  const writes: Array<{ table: string; v: any }> = [];
  // deno-lint-ignore no-explicit-any
  const q = (table: string, f: Array<(r: any) => boolean> = []): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: table === 'calendar_events' ? CAL.filter((r) => f.every((p) => p(r))) : [], error: null });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve({ data: table === 'concierge_threads' ? row : null, error: null });
    // deno-lint-ignore no-explicit-any
    if (k === 'upsert' || k === 'insert' || k === 'update') return (v: any) => { writes.push({ table, v }); return q(table, f); };
    // deno-lint-ignore no-explicit-any
    const cmp: Record<string, (a: any, b: any) => boolean> = { eq: (a, b) => a === b, neq: (a, b) => a !== b, lt: (a, b) => a < b, lte: (a, b) => a <= b, gt: (a, b) => a > b, gte: (a, b) => a >= b };
    if (typeof k === 'string' && cmp[k]) return (col: string, v: unknown) => q(table, [...f, (r) => cmp[k as string](r[col], v)]);
    return () => q(table, f);
  } });
  return { db: { from: (t: string) => q(t), rpc: (fn: string) => Promise.resolve({ data: fn === 'stay_continues_v1' ? false : [], error: null }) }, writes };
}
function stub(answerText: string) {
  const seen: string[] = [];
  const real = globalThis.fetch;
  globalThis.fetch = ((url: string | URL | Request, init?: RequestInit) => {
    if (!String(url).includes('openrouter.ai')) return Promise.resolve(new Response('{}', { status: 500 }));
    seen.push(String(JSON.parse(String(init?.body ?? '{}')).messages?.at(-1)?.content ?? ''));
    return Promise.resolve(new Response(JSON.stringify({ choices: [{ message: { content: JSON.stringify({ answer: answerText, ask: null, uncertain: false }) }, finish_reason: 'stop' }] }), { status: 200 }));
  }) as typeof fetch;
  setProviderKey('test');
  return { seen, restore: () => { globalThis.fetch = real; setProviderKey(null); } };
}
/** Angel's booking: Oct 19 to 22, inside five days, so the full PHP 5,073 is the payment (the card says so). `age` minutes since
 *  the flow last moved: over 24 h the flow is no longer active and only lastRef holds it (Angel's Oct 8 turns). */
const held = (step: Flow['step'] = 'await_receipt', ageMin = 30, extra: Partial<Flow> = {}): Flow => ({ step, checkin: '2026-10-19', checkout: '2026-10-22', pax: 2, lang: 'tl', name: 'Angeleen Luz Villanueva',
  phone: '09170000000', email: 'test.guest@example.com', ref: 'DIR-ANGEL', booking_id: 'b-angel', deposit: 5073, total: 5073, hold: false, receipt_token: 't', receipt_expires_at: new Date(now.getTime() + 3_600_000).toISOString(),
  started_at: ago(ageMin + 60), updated_at: ago(ageMin), ...extra });
async function turn(text: string, o: { flow?: Flow | null; history?: Array<[string, string]>; name?: string | null; human?: string | null } = {}) {
  const history = o.history ?? [['I would like to book Oct 19-22', 'Oct 19 to 22 is available...'], ['2 adults', 'Shall we hold those dates?']];
  const row = { psid: 'probe:s78', guest_name: o.name === undefined ? 'Angel' : o.name, human_until: o.human ?? null, bot_turns: history.length, last_risk: null, last_mid: null, booking_flow: o.flow ?? null,
    history: history.flatMap(([g, b], i) => [{ role: 'guest', text: g, at: ago(40 - 2 * i) }, { role: 'bot', text: b, at: ago(39 - 2 * i) }]) };
  const { db, writes } = fakeDb(row);
  const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'probe:s78' }, recipient: { id: 'page' }, message: { mid: 'm-' + Math.random(), text } }, 'auto', probeEffects(calls as any, o.name === undefined ? 'Angel' : o.name, now), now);
  const reply = calls.filter((c) => c.fx === 'send').map((c) => c.text).join('\n\n');
  if (Deno.env.get('S78_SHOW')) console.log(`\n>>> ${text}\n${reply}\n<<<`);
  const saved = writes.filter((w) => w.table === 'concierge_threads').at(-1)?.v;
  return { reply, calls, saved };
}

// ---- 1. after the booking: facts only, the booking site's terms per path -------------------------------------------------------
// Example: Angel turn 19 "We will pay po the deposit pag nasa area na po"; turn 13 "We will send the deposit tomorrow po" got the
// receipt chase. Code says the terms (persona.ts payTermsLine), no model call. F2 (Fable audit f3c4126): the booking site is the
// policy source. s138 (D-428..D-430): one rule for every stay - the full amount confirms it and the ₱800 refundable deposit is due
// at least a day before check-in; nothing is agreed on arrival.
Deno.test('s78 #1 / s138: a booked guest who names another payment timing gets the terms; an arrival ask also reaches the host', async () => {
  assertEquals(payTiming('We will pay the deposit when we arrive'), 'arrival'); // golden s78-full-deposit-on-arrival-en
  for (const t of ['Pag dating na lang po namin ibigay ang deposit', 'pagdating na lang po namin ibigay ang deposit', 'ibigay po namin ang deposit pag-dating']) assertEquals(payTiming(t), 'arrival', t);
  // D-322 / s138: the payment nudge and the payment message say the same - the deposit is due a day before check-in, never on arrival
  for (const l of ['en', 'tl'] as const) {
    const nudge = P.payNudge({ total: '₱5,073', dates: 'Oct 19 to 22', name: 'Angel' }, 'warm', l);
    assert(/(a|the) day before check-in/.test(nudge) && !/hand over|iaabot|balance/.test(nudge), nudge);
    const pm = P.paymentMessage({ name: 'Angel', dates: 'Oct 19 to 22', ref: 'DIR-1', until: null, rel: '', hold: false, due: '₱5,073' }, l);
    assert(/(a|the) day before check-in/.test(pm) && !/hand over|iaabot|balance/.test(pm), pm);
  }
  for (const [say, kind] of [['We will pay po the deposit pag nasa area na po', 'arrival'], ['We will send the deposit tomorrow po', 'later'], ['pwede po ba bayad ng balance upon check-in?', 'arrival']] as const) {
    assertEquals(payTiming(say), kind, say);
    for (const flow of [held(), held('await_receipt', 26 * 60), held('receipt_sent', 26 * 60)]) {
      const m = stub('Sige po, pwede po ninyong bayaran ang deposit pagdating ninyo.');
      try {
        const r = await turn(say, { flow });
        assertEquals(m.seen.length, 0, `code answers: ${say}`);
        assert(/(a|the) day before check-in/.test(r.reply) && /5,073/.test(r.reply) && /800/.test(r.reply), r.reply);
        assert(!/pagdating ninyo|on arrival is fine|upon arrival|tama po|hand over|iaabot|1,000|balance/i.test(r.reply), r.reply);
        assert(!/exact total|dates na kayo|preferred dates/i.test(r.reply), r.reply);
        assertEquals(r.calls.filter((c) => c.fx === 'handoff').map((c) => c.detail?.risk), kind === 'arrival' ? ['payment'] : [], say);
        assertEquals(lintReply(r.reply), [], r.reply);
      } finally { m.restore(); }
    }
  }
  const terms = P.payTermsLine('Angel', 'en', { total: '₱5,073', paid: false });
  assert(terms.includes('the full ₱5,073 covers the whole stay and confirms it') && terms.includes('the ₱800 refundable security deposit may be sent with your payment or by the day before check-in'), terms);
  // not a timing (F1): a paid claim, questions about the deposit or check-in with no pay verb
  for (const t of ['Sent po DP', 'Is the deposit refundable?', 'Is the deposit refundable at check-in?', 'What time is check in? We arrive tonight, is the unit full?', 'anong oras po pwde makacheckin??', 'paid na po']) assertEquals(payTiming(t), null, t);
});

// Example: Angel turn 17 "may free drinking water na po sa room?" (Oct 8, the flow past 24 h) closed on "Iche-check namin agad ang
// exact total ... once may dates na kayo" (warmClause after a cold rewrite).
Deno.test('s78 #1: a booked guest\'s question is answered from facts with no booking-flow line, also after the flow\'s 24 h', async () => {
  const cold = 'Opo, may water dispenser po sa unit na may complimentary drinking water para sa buong stay ninyo, kasama ang hot at cold na option, at may mga baso rin po sa kitchen para magamit ninyo anytime.';
  for (const flow of [held(), held('await_receipt', 26 * 60), held('receipt_sent', 26 * 60), held('confirmed', 26 * 60)]) {
    const m = stub(cold);
    try {
      const r = await turn('Hi good morning po may free drinking water na po sa room?', { flow });
      assert(m.seen.length > 0, 'the model answers the fact');
      assert(m.seen[0].includes('The stay card\'s payment terms are the ONLY terms') && m.seen[0].includes('the PHP 800 refundable security deposit may be sent with the booking payment or by the day before check-in') && m.seen[0].includes('Never agree to the stay or the deposit being paid on arrival'), m.seen[0].slice(0, 300));
      assert(/water dispenser/.test(r.reply), r.reply);
      assert(!/exact total|once may dates|preferred dates|Which dates|kailan po|hold those dates|tinyurl/i.test(r.reply), `${flow.step}: ${r.reply}`);
    } finally { m.restore(); }
  }
});

// ---- 2. early check-in on a turnover day: one fixed line, never 12 NN / 1 PM, nothing twice --------------------------------------
// Example: Angel turn 14 "If its possible we would like to checkin early po" printed the 12:00 NN / 1:00 PM paragraph twice.
Deno.test('s78 #2: an early check-in ask on a turnover day gets the one fixed line, once, in the guest\'s register', async () => {
  const drafts = [
    // the live draft shape: the noon offer, then the model's own 2:00 PM sentence, then the same paragraph again
    'Masaya po naming ia-accommodate ang mas maagang check-in ng 12:00 NN o 1:00 PM kung fully prepared at ready na ang unit by then. Gagawin namin ang lahat para maihanda ito bago ang standard 2:00 PM check-in.\n\nMasaya po naming ia-accommodate ang mas maagang check-in ng 12:00 NN o 1:00 PM kung fully prepared at ready na ang unit by then. Gagawin namin ang lahat para maihanda ito bago ang standard 2:00 PM check-in.',
    // no time named at all: the line still goes in
    'Sige po, gagawin namin ang aming makakaya para maging komportable ang pagdating ninyo.',
  ];
  for (const d of drafts) {
    const m = stub(d);
    try {
      const r = await turn('If its possible we would like to checkin early po 🙏', { flow: held() });
      // this thread wrote English with a courtesy "po", so the English line (a Taglish thread gets the Taglish one, s78 #4)
      const n = ['en', 'tl'].map((l) => r.reply.split(turnoverCheckinLine('Oct 19', l as 'en' | 'tl')).length - 1);
      assertEquals(n[0] + n[1], 1, r.reply);
      assert(!/12:00|1:00 PM|12 noon|tanghali/i.test(r.reply), r.reply);
      assertEquals(r.reply, dropRepeats(r.reply));
    } finally { m.restore(); }
  }
  // the stored history holds no date (older turns rolled off): the booking's dates still count - no "share your dates" reply
  const m2 = stub('Sige po, gagawin namin ang aming makakaya.');
  try {
    const r = await turn('we would like to checkin early po', { flow: held(), history: [['Yes pls', 'Thank you. May we have your full name...']] });
    assert(m2.seen.length > 0 && !/dates ninyo|your dates|share/i.test(r.reply) && /2:00 PM/.test(r.reply), r.reply);
  } finally { m2.restore(); }
  // pure: the line replaces every check-in-time sentence, and an untouched reply gets it as its first paragraph
  const en = turnoverCheckinLine('Oct 19', 'en');
  assertEquals(setTurnoverCheckin('We will do our best to have it ready before the standard 2:00 PM check-in. Wi-Fi is fast.', en), `${en} Wi-Fi is fast.`);
  assertEquals(setTurnoverCheckin('Wi-Fi is fast.', en), `${en}\n\nWi-Fi is fast.`);
  // D-321: the line is two sentences - set again, it stays whole and once; a stray noon offer beside it still goes
  for (const l of ['en', 'tl'] as const) {
    const line = turnoverCheckinLine('Oct 19', l), once = setTurnoverCheckin('Yes, Oct 19 is open. Check-in at 12 noon works too.', line);
    assertEquals(once, `Yes, Oct 19 is open. ${line}`);
    assertEquals(setTurnoverCheckin(once, line), once);
    assertEquals(setTurnoverCheckin(`${line} Check-in at 12 noon works too.`, line), line);
  }
  assertEquals(turnoverCheckinLine('Oct 19', 'bis'), turnoverCheckinLine('Oct 19', 'en'));
  assertEquals(dropRepeats('A long sentence that is said twice in this message.\n\nA long sentence that is said twice in this message.\n\nOk.'), 'A long sentence that is said twice in this message.\n\nOk.');
  assertEquals(dropRepeats('Hi Ben, thank you for reaching out to Cascade Hideaway.\n\nOct 19 is open.'), 'Hi Ben, thank you for reaching out to Cascade Hideaway.\n\nOct 19 is open.');
});

// ---- 3. "di na po available ang <day>?" at the party ask is a date question --------------------------------------------------
// Example: Angel turn 4 ("Hi po, di na po available ang 22??") got the over-capacity line for a party of 22.
Deno.test('s78 #3 (G11): an availability question at the party ask passes to the model; the party ask follows', async () => {
  const pax: Flow = { step: 'pax', checkin: '2026-10-19', checkout: '2026-10-22', lang: 'tl', started_at: ago(10), updated_at: ago(5) };
  assertEquals(answer(pax, 'Hi po, di na po available ang 22??', now).action, 'passthrough');
  assertEquals(answer(pax, '2 po kami, available pa?', now).flow.pax, 2); // a guest word: still the count
  assertEquals(answer(pax, '5 adults', now).reply, P.overCapacityLine(5, 'tl'));
  const m = stub('Available pa po ang Oct 22, Angel.');
  try {
    const r = await turn('Hi po, di na po available ang 22??', { flow: pax });
    assert(m.seen.length > 0 && /Oct 22/.test(r.reply) && /How many of you/.test(r.reply) /* 2026-12-15: English party ask for Taglish */, r.reply);
    assert(!/mas malaking place|larger place|For 22/.test(r.reply), r.reply);
  } finally { m.restore(); }
});

// ---- 4. closers, names and register ------------------------------------------------------------------------------------------
// Example: G9 Hazel "welcome te, ya" re-sent the PHP 3,382 offer; G8 "Hi Ma., thank you"; G10 Angel turn 20 got English.
Deno.test('s78 #4 (G9): "welcome te, ya" after our thanks is a closer - no offer, no model call', async () => {
  for (const say of ['welcome te, ya', 'Welcome te', "you're welcome po", 'welcome ma\'am, ya']) {
    const m = stub('For Oct 19 to 21, the total is PHP 3,382. Shall we hold those dates for you?');
    try {
      const r = await turn(say, { history: [['Hm po Oct 19 to 21?', 'PHP 3,382 for the stay. Shall we hold those dates for you?'], ['Salamat po', 'Walang anuman po, Angel. Nandito lang kami anytime.']] });
      assertEquals(m.seen.length, 0, say);
      assert(!/3,382|hold|dates/i.test(r.reply) && r.reply.length < 120, `${say}: ${r.reply}`);
      assertEquals(r.saved.booking_flow, null, say);
    } finally { m.restore(); }
  }
});
Deno.test('s78 #4 (G8): "Ma." is never the name Cassy uses', async () => {
  assertEquals(P.addressName('Ma.'), null);
  assertEquals(P.addressName('Ma'), null);
  assertEquals(P.addressName('Ma. Cleofe'), 'Cleofe');
  assertEquals(P.addressName('Maria'), 'Maria');
  assertEquals(P.addressName('Mary Ann'), 'Mary Ann');
  assertEquals(P.addressName('Jo'), 'Jo');
  assertEquals(P.addressName(null), null);
  const m = stub('Yes, there is free parking inside the gated property.');
  try {
    const r = await turn('Hello, is there parking?', { name: 'Ma.', history: [] });
    assert(!/\bMa\b\.?,|Hi Ma\b|, Ma\./.test(r.reply), r.reply);
    assert(/^Hello, (thank you for (reaching out to|messaging) Cascade Hideaway|so glad you found Cascade Hideaway)/.test(r.reply), r.reply); // 2026-12-16: the opener rotates by psid
  } finally { m.restore(); }
});
Deno.test('s78 #4 (G10): a Taglish thread keeps Taglish on an English-with-po turn and on text-speak Taglish', async () => {
  for (const t of ['2 nights lng po ang pwde mabook :(', 'We will pay po the deposit pag nasa area na po', 'pwde po ba dito mag-park']) assertEquals(guestLang(t), 'taglish', t);
  const m = stub('Check-in po ay from 2:00 PM, at iche-check namin kung ready na ang unit nang mas maaga.');
  try {
    await turn("We're here na po, waiting for confirmation", { flow: held('receipt_sent', 26 * 60), history: [['Hi po, anong oras po pwde makacheckin??', 'Check-in po ay from 2:00 PM.']] });
    assert(m.seen[0].includes('The guest wrote Taglish'), m.seen[0].slice(0, 200)); // 2026-12-15: model replies to Taglish are English + one po
  } finally { m.restore(); }
});

// ---- 5. TASKS #8: a pure haggle without "?" that also asks something --------------------------------------------------------
Deno.test('s78 #5 (TASKS #8): "discount please, parking available" answers the discount line AND the parking', async () => {
  for (const t of ['discount please, parking available', 'medyo mahal po, may parking ba', 'can you do 1,500 a night and is there wifi']) assert(haggleRest(t), t);
  for (const t of ['discount please', 'medyo mahal po', 'can you do 1,500 a night', 'may discount po ba?', 'medyo mahal po, pwede pa ba bumaba?']) assert(!haggleRest(t), t);
  const m = stub('Yes, there is free parking inside the gated property, right by the unit.');
  try {
    const r = await turn('discount please, parking available', { history: [['Hi, how much per night?', 'Our direct rate starts at PHP 1,780 per night.']] });
    assert(m.seen.length > 0, 'the model answers the parking');
    assert(r.reply.startsWith(P.haggleLine('en')) && /parking/i.test(r.reply) && /Our host also looks/.test(r.reply), r.reply);
    assertEquals(r.calls.filter((c) => c.fx === 'handoff').map((c) => c.detail?.risk), ['policy_exception']);
  } finally { m.restore(); }
  // a pure haggle stays code-only (D-311.6)
  const p = stub('unused');
  try {
    const r = await turn('discount please', { history: [['Hi, how much per night?', 'Our direct rate starts at PHP 1,780 per night.']] });
    assertEquals(p.seen.length, 0);
    assert(r.reply.startsWith(P.haggleLine('en')), r.reply);
  } finally { p.restore(); }
});

// ---- D-317 still holds: a host reply silences Cassy, whatever the new paths would say -----------------------------------------
Deno.test('s78: D-317 - under a host hold none of the new paths sends anything to the guest', async () => {
  const until = new Date(now.getTime() + 29 * 86_400_000).toISOString();
  for (const say of ['We will pay po the deposit pag nasa area na po', 'discount please, parking available', 'If its possible we would like to checkin early po']) {
    const m = stub('should not be used');
    try {
      const r = await turn(say, { flow: held(), human: until });
      assertEquals(r.calls.filter((c) => c.fx === 'send').length, 0, say);
      assertEquals(m.seen.length, 0, say);
      assert(r.calls.some((c) => c.fx === 'ops'), `the host hears it: ${say}`);
    } finally { m.restore(); }
  }
});

// Cassy inbox (H5): under a host hold a closer / thanks / emoji / "wait po" sends nothing to the guest AND pages nobody (it used to page the host: Hazel, John).
Deno.test('Cassy inbox H5: under a host hold an ack sends nothing and pages nobody', async () => {
  const until = new Date(now.getTime() + 29 * 86_400_000).toISOString();
  for (const say of ['welcome te, ya', 'Thank you! We made it', 'daghang salamat', 'Okay wait po']) {
    const m = stub('should not be used');
    try {
      const r = await turn(say, { flow: held(), human: until });
      assertEquals(r.calls.filter((c) => c.fx === 'send').length, 0, say);
      assertEquals(r.calls.filter((c) => c.fx === 'ops').length, 0, `no OPS page: ${say}`);
      assertEquals(r.calls.filter((c) => c.fx === 'inbox').length, 0, `no inbox push: ${say}`);
      assertEquals(m.seen.length, 0, say);
    } finally { m.restore(); }
  }
});

// ==== s79 voice lane (probe replays 2026-10-08 against the s78 deploy, golden GOLDEN-RUN-s79) ======================================
import { isCold, offersEarlyCheckin, payHoldReply } from './voice.ts';

// Example: probe 13:43Z, turnover_noon_guard fired on "may complimentary drinking water na pong nakahanda ... pag-check in", so the
// water answer became the 2:00 PM line (lint no_answer). Golden s78-booked-turnover-tl turn 6. FACTS: water from 5 nights only.
Deno.test('s79 #1: a drinking-water answer on a turnover-day booking is kept - "complimentary" beside "check-in" is not an early offer', async () => {
  const water = 'Opo, may complimentary drinking water po na nakahanda pagdating ninyo sa check-in.';
  assertEquals(offersEarlyCheckin(water), false);
  assertEquals(offersEarlyCheckin('Complimentary early check-in from 12 noon works on Oct 9.'), true);
  assertEquals(offersEarlyCheckin('Early check-in is at no extra cost that day.'), true);
  const m = stub(water);
  try {
    const r = await turn('Hi good morning po may free drinking water na po sa room?', { flow: held() });
    assert(/drinking water/.test(r.reply), r.reply);
    assert(!/2:00 PM/.test(r.reply), r.reply);
  } finally { m.restore(); }
});

// Example: probe "2 nights lng po ang pwde mabook :(" after Oct 19 to 22 was offered - the 3-night PHP 5,073 was quoted again.
Deno.test('s79 #2: at the offer, a shorter night count is acknowledged, priced for those nights and offered', async () => {
  const offer: Flow = { step: 'offer', checkin: '2026-10-19', checkout: '2026-10-22', pax: 2, lang: 'tl', started_at: ago(5), updated_at: ago(5) };
  const s = answer(offer, '2 nights lng po ang pwde mabook :(', now);
  assertEquals(s.flow.checkout, '2026-10-21');
  assert(s.reply && /Oct 19 to 21/.test(s.reply) && /3,382/.test(s.reply) && !/5,073/.test(s.reply), s.reply ?? '');
  assertEquals(lintReply(s.reply!), []);
  assertEquals(answer(offer, 'yes po', now).flow.step, 'contact'); // the yes is unchanged
  const m = stub('unused');
  try {
    const r = await turn('2 nights lng po ang pwde mabook :(', { flow: offer });
    assert(/3,382/.test(r.reply) && !/5,073/.test(r.reply), r.reply);
  } finally { m.restore(); }
});

// Example: golden s78-booked-turnover-tl turn 5 said "we'll gladly message you right away" twice (the D-321 line + the model's own).
Deno.test('s79 #3: the model\'s "we\'ll message you if it\'s ready sooner" beside the D-321 line goes', () => {
  for (const l of ['en', 'tl'] as const) {
    const line = turnoverCheckinLine('Oct 19', l);
    assertEquals(setTurnoverCheckin(`${line} If our team finishes a little sooner, we'll gladly message you right away so you can settle in early.`, line), line);
    assertEquals(setTurnoverCheckin('If the unit is ready earlier, we will let you know. Wi-Fi is fast.', line), `${line} Wi-Fi is fast.`);
  }
});

// Example: probe arrival turn "We're here na po, waiting nlng for confirmation..." (receipt with the host) - "discreetly" and "your
// smart lock PIN is ready na" before the host reviewed the receipt.
Deno.test('s79 #4: before confirmation no "discreetly" and no ready PIN / go-in-now; the receipt status line says where it stands', async () => {
  assertEquals(lintReply('We will discreetly check with our host.'), ['boilerplate']);
  const m = stub('Welcome po, Angel. We will discreetly check with our host, and your smart lock PIN is ready na para makapasok kayo. Pahinga lang po muna kayo.');
  try {
    const r = await turn("We're here na po, waiting nlng for confirmation if pwde na nagcheck in", { flow: held('receipt_sent') });
    assert(!/discreet/i.test(r.reply), r.reply);
    assert(!/PIN[^.]*ready/i.test(r.reply), r.reply);
    assert(/receipt is with us|host/i.test(r.reply), r.reply);
    assertEquals(m.seen.length, 2, 'the model answered; the Tagalog-heavy draft got one English rewrite (2026-12-15); code cleaned it');
  } finally { m.restore(); }
  // the PIN fact itself (how it works) stays; only a ready / go-in-now claim becomes the status line
  const status = 'STATUS.';
  for (const how of ['The smart lock PIN is sent by our host once they confirm the booking.', 'The PIN will be ready after our host confirms.']) assertEquals(payHoldReply(how, status, 'x'), how);
  assertEquals(payHoldReply('Your door code is all set. Wi-Fi is fast.', status, 'x'), 'STATUS. Wi-Fi is fast.');
  assertEquals(payHoldReply('Pwede na po kayong pumasok ngayon.', status, 'x'), 'STATUS.');
});

// Example: golden reg-bot-bis turn 2 (GOLDEN-RUN-s79, R3) - the warmth sat in the sentence that ended "enjoy our best rates".
// D-311.8 holds: a Bisaya guest gets English (the case is lang 'en'); the miss was R3, not the register.
Deno.test('s79 #5: a model sentence carrying "glad" is not dropped for its "enjoy our best rates" tagline', () => {
  const live = "Ben, our rate starts at PHP 1,780 per night for a single night, and the nightly rate goes down the longer you stay. We'd be glad to work out the exact direct total for you once your dates are set, so you can enjoy our best rates.\n\nWhich dates are you thinking of staying with us?";
  assertEquals(isCold(live), false);
  assertEquals(isCold("Our rate starts at PHP 1,780 per night, and the nightly rate goes down the longer you stay. The exact direct total depends on the dates, so you can enjoy our best rates.\n\nWhich dates are you thinking of staying with us?"), true);
});

// s138 fix round 1 (F3): a Messenger flow created before the deploy holds the 50% fee as its deposit (2,536 of 5,073). The QR carries
// that stored figure (index.ts uses flow.deposit), so every line that states the amount to pay must say the same figure.
Deno.test('s138 F3: a legacy flow with a half-total deposit is told the amount the QR carries, in the model hint, the ok line and the terms reply', async () => {
  const legacy = held('await_receipt', 30, { deposit: 2536, total: 5073 });
  const m = stub('Sige po.');
  try {
    await turn('Hi good morning po may free drinking water na po sa room?', { flow: legacy });
    const seen = m.seen[0];
    assert(seen.includes('paying the PHP 2,536 by GCash QR') && seen.includes('the PHP 2,536 on the QR is the payment that confirms this booking'), seen.slice(0, 600));
    assert(!seen.includes('PHP 5,073 by GCash QR') && !seen.includes('the full PHP 5,073 covers'), seen.slice(0, 600));
  } finally { m.restore(); }
  const ok = await turn('ok', { flow: legacy });
  assert(/₱2,536/.test(ok.reply) && !/₱5,073/.test(ok.reply), ok.reply);
  const terms = await turn('We will pay the deposit when we arrive', { flow: legacy });
  assert(/2,536/.test(terms.reply) && !/5,073/.test(terms.reply), terms.reply);
});

// ---- 2026-12-15 (Lloyd): a Taglish first inquiry got stiff Tagalog plus "the unit is being prepared" before any booking ----
for (const [label, say] of [['Taglish', 'hello! how much po for 2 pax? and available po for 20-21?'], ['English', 'Hello! How much for 2 guests, and is Oct 20 to 21 available?'], ['Tagalog', 'Magandang araw po! Magkano po para sa dalawa, at available po ba sa Oct 20 hanggang 21?']]) {
  Deno.test(`2026-12-15 ${label} inquiry: no "being prepared" claim, a next step, English-first`, async () => {
    const m = stub('Yes po, available ang Oct 20 to 21. For 1 night, our direct rate po is PHP 1,780, with no extra charges for 2 guests. Inaayos na namin ang unit para ready na ang soft linens at cold aircon bago kayo dumating, so you can settle in right away.');
    try {
      const r = await turn(say, { history: [], name: 'Ana' });
      console.log(`[${label}] ${r.reply.replace(/\n+/g, ' | ')}`);
      assert(!/inaayos|soft linens|cold aircon|getting the unit/i.test(r.reply), r.reply);
      assert(/1,780/.test(r.reply), r.reply);
      assert(/hold|book|reserve|dates/i.test(r.reply), 'a next step: ' + r.reply);
    } finally { m.restore(); }
  });
}
