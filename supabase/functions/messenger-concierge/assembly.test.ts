// deno test --no-check -A messenger-concierge/assembly.test.ts
// Cassy assembly + light Taglish (Lloyd 2026-12-16): pure pieces and the real handle() with probe effects and a stubbed model.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import * as P from './persona.ts';
import { taglishTouch, thinPo } from './voice.ts';
import { availabilityLine, guestLang } from './booking.ts';
const availabilityLineFor = (f: never) => availabilityLine(f, new Set(['2026-10-25', '2026-10-26']), { start: '2026-10-30', end: '2026-11-01', nights: 2 } as never, now, true);
import { setProviderKey } from '../_shared/cascade-core/providers.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, probeEffects } = await import('./index.ts');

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
function stub(answerText: string, ask: string | null = null) {
  const seen: string[] = [];
  const real = globalThis.fetch;
  globalThis.fetch = ((url: string | URL | Request, init?: RequestInit) => {
    if (!String(url).includes('openrouter.ai')) return Promise.resolve(new Response('{}', { status: 500 }));
    seen.push(String(JSON.parse(String(init?.body ?? '{}')).messages?.at(-1)?.content ?? ''));
    return Promise.resolve(new Response(JSON.stringify({ choices: [{ message: { content: JSON.stringify({ answer: answerText, ask, uncertain: false }) }, finish_reason: 'stop' }] }), { status: 200 }));
  }) as typeof fetch;
  setProviderKey('test');
  return { seen, restore: () => { globalThis.fetch = real; setProviderKey(null); } };
}
async function turn(text: string, o: { flow?: unknown; history?: Array<[string, string]>; name?: string | null; human?: string | null } = {}) {
  const history = o.history ?? [['I would like to book Oct 19-22', 'Oct 19 to 22 is available...'], ['2 adults', 'Shall we hold those dates?']];
  const row = { psid: 'probe:asm', guest_name: o.name === undefined ? 'Angel' : o.name, human_until: o.human ?? null, bot_turns: history.length, last_risk: null, last_mid: null, booking_flow: o.flow ?? null,
    history: history.flatMap(([g, b], i) => [{ role: 'guest', text: g, at: ago(40 - 2 * i) }, { role: 'bot', text: b, at: ago(39 - 2 * i) }]) };
  const { db, writes } = fakeDb(row);
  const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'probe:asm' }, recipient: { id: 'page' }, message: { mid: 'm-' + Math.random(), text } }, 'auto', probeEffects(calls as any, o.name === undefined ? 'Angel' : o.name, now), now);
  const reply = calls.filter((c) => c.fx === 'send').map((c) => c.text).join('\n\n');
  if (Deno.env.get('S78_SHOW')) console.log(`\n>>> ${text}\n${reply}\n<<<`);
  const saved = writes.filter((w) => w.table === 'concierge_threads').at(-1)?.v;
  return { reply, calls, saved };
}


// ---- 1. light Taglish -----------------------------------------------------------------------------------------------------------
Deno.test('taglishTouch: slots in order, cap of 3, skipped lines, idempotent', () => {
  // "Yes," becomes "Opo," and does not count; then "Thank you" and "is open" take the two po
  const a = taglishTouch('Yes, Oct 19 to 21 is open. Thank you for asking.');
  assertEquals(a, 'Opo, Oct 19 to 21 is open po. Thank you po for asking.');
  assertEquals(taglishTouch(a), a); // idempotent: two po already there
  // a question with no po gets one before its "?" when nothing earlier did
  assertEquals(taglishTouch('Shall we hold those dates for you?'), 'Shall we hold those dates for you po?');
  // total never above 3, counting the po already there
  // audit 2026-12-16: po that code-written text already holds is never thinned; the touch adds none past what is there
  assertEquals((taglishTouch('Hi po. Thank you po. Salamat po. Sige po. Okay po.').match(/ po\b/g) ?? []).length, 5);
  assertEquals((taglishTouch('Thank you. Oct 1 is open. Is it ok? Is it fine?').match(/ po\b/g) ?? []).length, 2);
  // idempotent when the sentence already holds a po; a peso line is skipped
  assertEquals(taglishTouch('Shall we hold it po?'), 'Shall we hold it po?');
  assertEquals(taglishTouch('PHP 1,780 is available?'), 'PHP 1,780 is available po?'); // a peso line takes the slot words, never the "?" slot
  assertEquals(taglishTouch('Total ₱5,073 for 3 nights?'), 'Total ₱5,073 for 3 nights?');
  // canary golden x3 pay-full-tl turn 4: the QR line carries a peso figure and still gets its "po"
  assertEquals(taglishTouch('Thank you, Ben. The QR above already carries the ₱5,073 payment.'), 'Thank you po, Ben. The QR above already carries the ₱5,073 payment.');
  // canary golden x3 first-avail-tl: "welcome po the two of you" - only the closer's "you're welcome" is a slot
  assertEquals(taglishTouch("We'd be delighted to welcome the two of you."), "We'd be delighted to welcome the two of you.");
  assertEquals(taglishTouch("You're most welcome, Ella."), "You're most welcome po, Ella.");
  // skipped: URL line, 👉 line, signature, number-only line, stay-card bullets
  const keep = ['https://tinyurl.com/Stay-at-Cascade?', '👉', 'Cassy, Cascade Concierge', '0917 123 4567', '📅 Oct 19 to 21, is it?', '- Thank you?'].join('\n');
  assertEquals(taglishTouch(keep), keep);
  // one slot per message: "Thank you" once only
  assertEquals(taglishTouch('Thank you. Thank you again.\nOct 1 is open.'), 'Thank you po. Thank you again.\nOct 1 is open po.');
  assertEquals(thinPo(taglishTouch('x'), 3), 'x');
});

Deno.test('light Taglish end to end: a Taglish guest gets 2-3 po on every send; an English guest is untouched', async () => {
  const m = stub('Yes, Oct 20 is available, and we have free parking in front of the unit.');
  try {
    const t = await turn('magkano po per night? may parking po ba?', { history: [] });
    const n = (t.reply.match(/ po\b/g) ?? []).length;
    assert(n >= 2 && n <= 3, t.reply);
  } finally { m.restore(); }
  const e = stub('Yes, Oct 20 is available, and we have free parking in front of the unit.');
  try {
    const t = await turn('How much per night? Is there parking?', { history: [] });
    assertEquals(/\bpo\b/i.test(t.reply), false, t.reply);
  } finally { e.restore(); }
});

// ---- 2. assembly dedupe ---------------------------------------------------------------------------------------------------------
const CTX = { lang: 'en' as const, name: 'Mark', greet: true, greetNow: true, followUp: false, flowFollowUp: '', quiet: false, seeHome: '', hostLine: '', look: '', decision: false, linkTurn: false, siteShown: false, datesKnown: true, held: { dates: true, pax: true, name: true }, prevBot: '' };
const RATE = 'Booking directly with us brings your 2 nights to PHP 1,691 per night instead of the standard PHP 1,780: PHP 3,382 for the stay.';
Deno.test('item 2a: a model sentence with the same peso figures as a code line is dropped (Mark)', () => {
  const answer = `${RATE} We'll have everything set up and ready so you can look forward to a comfortable rest.\n\nJan 9 to 11 is available, and we'd be delighted to welcome the two of you.`;
  const r = P.compose({ answer, ask: null }, { ...CTX, flowFollowUp: `${RATE}\n\nShall we hold those dates for you?` }).reply;
  assertEquals(r.split('1,691').length - 1, 1, r);
  assert(r.includes('Jan 9 to 11 is available'), r);
  assert(!/set up and ready/.test(r), r);
});
Deno.test('item 2b: only the approved close promises preparation', () => {
  const ans = "Dec 17 to 18 is open. We'll have everything prepared so you can settle in.";
  const inv = P.compose({ answer: ans, ask: P.nudgeReady('en') }, { ...CTX, greet: false, greetNow: false, followUp: true }).reply;
  assertEquals(inv.split('prepared').length - 1, 1, inv); // the code close only
  assert(inv.includes(P.ARRIVE_CLOSE), inv);
  const bare = P.compose({ answer: "The unit is clean, cool, and ready for your stay. Parking is free.", ask: null }, { ...CTX, greet: false, greetNow: false, followUp: true }).reply;
  assert(!/ready/.test(bare) && bare.includes('Parking is free'), bare);
  // a booked guest (quiet) keeps the model's own words
  const quiet = P.compose({ answer: "We'll have everything ready for you.", ask: null }, { ...CTX, greet: false, greetNow: false, followUp: true, quiet: true }).reply;
  assert(quiet.includes('ready'), quiet);
  assertEquals(P.dedupeAssembly("We'll have everything ready.", '', true), "We'll have everything ready."); // never empties
});

// ---- 3. taken dates, positive form, and the second question still answered ------------------------------------------------------
Deno.test('item 3: taken dates are thanked first; a Wi-Fi question beside them is still answered', async () => {
  const f = { step: 'dates', checkin: '2026-10-25', checkout: '2026-10-27', lang: 'en', started_at: '', updated_at: '' } as never;
  const line = availabilityLineFor(f);
  assertEquals(line, "Thank you for thinking of us for Oct 25 to 27. Those dates are already reserved, and our nearest open window is Oct 30 to Nov 1.\n\nShall we hold those dates for you? We'd be so glad to have you with us. If other dates work better, just share them and we'll gladly check.".replace('Shall we hold those dates for you?', P.holdOffer(false, 'en', false).replace(/ We'd be so glad.*/, '')));
  const m = stub('Yes, we have fast fiber Wi-Fi with backup power.');
  try {
    const t = await turn('Hi, is Oct 25 to 27 available? Is there wifi?', { history: [], name: 'Liza' });
    assert(/Wi-Fi/.test(t.reply), t.reply);
    assert(/Those dates are already reserved/.test(t.reply) && !/I'm sorry/.test(t.reply), t.reply);
    assert(!/Thank you for thinking of us/.test(t.reply), 'a greeting that already thanks is not followed by a second thank-you: ' + t.reply);
    assert(t.reply.indexOf('Wi-Fi') < t.reply.indexOf('already reserved'), t.reply);
  } finally { m.restore(); }
});

// ---- 4. haggle ------------------------------------------------------------------------------------------------------------------
Deno.test('item 4: a price proposal with dates gets the haggle shape - no rate line, no preparation claim', async () => {
  const m = stub("One night with us comes to PHP 1,780. We'll have everything clean, cool, and ready for your stay.");
  try {
    const t = await turn('Can you do 1,500 a night for oct 20-21?', { history: [], name: 'Dan' });
    assertEquals(m.seen.length, 0, 'no model call');
    assert(/completely understand/.test(t.reply) && /host also looks at special requests personally/.test(t.reply), t.reply);
    assert(/Shall we hold|hold Oct 20/i.test(t.reply), t.reply);
    assert(!/1,780|ready for your stay|clean, cool/.test(t.reply), t.reply);
  } finally { m.restore(); }
});

// ---- 5. unanswered / no next step -----------------------------------------------------------------------------------------------
Deno.test('item 5: "pila" is a price ask; a dated amenity or early check-in question ends on the invite; "How do I book?" gets both routes', async () => {
  const { otherQuestions, start } = await import('./booking.ts');
  assert(otherQuestions('naa pa bay bakante jan 23 to 24? pila?') !== '');
  assertEquals(start('naa pa bay bakante oct 23 to 24? pila?', now).question, true);
  for (const say of ['hi do you have parking and wifi? planning to stay oct 27-29', 'Hello, can we check in early around 9am on oct 21? 1 night only']) {
    const m = stub('Yes, there is free parking right in front of the unit, and the Wi-Fi is fast fiber.');
    try {
      const t = await turn(say, { history: [], name: 'Liza' });
      assert(t.reply.includes('https://tinyurl.com/Stay-at-Cascade') && /right here in the chat/.test(t.reply), t.reply);
    } finally { m.restore(); }
  }
  const m = stub('Booking is simple: the full stay amount confirms it.');
  try {
    const t = await turn('Hi! How do I book?', { history: [], name: 'Tom' });
    assert(t.reply.includes('right here in the chat') && t.reply.includes('https://tinyurl.com/Stay-at-Cascade'), t.reply);
  } finally { m.restore(); }
});

// ---- 6. the opener rotates by psid; stock tails are stripped ---------------------------------------------------------------------
Deno.test('item 6: three openers, picked deterministically from the psid, all naming Cascade Hideaway', () => {
  const seen = new Set<string>();
  for (const psid of ['100001', '100002', '100003', '100004', '100005', '100006', '100007', '100008']) {
    const g = P.greeting('Ana', 'en', false, psid);
    assertEquals(g, P.greeting('Ana', 'en', false, psid)); // stable
    assert(/Cascade Hideaway\. $/.test(g), g);
    seen.add(P.openerIndex(psid) + '');
  }
  assertEquals(seen.size, 3);
  assertEquals(P.greeting('Ana', 'en'), 'Hi Ana, thank you for reaching out to Cascade Hideaway. '); // no seed: the original
  assert(P.cleanAnswer('Hi Ana, so glad you found Cascade Hideaway. Parking is free.', { greeted: true, followUp: false, name: 'Ana' }).text === 'Parking is free.');
});

Deno.test('item 6: stock tails are cut and listed as boilerplate; human-voice rules reach the model', async () => {
  const { dropStockTails, lintReply } = await import('./voice.ts');
  const { VOICE, OUTPUT_ANSWER } = await import('../_shared/cascade-core/facts.ts');
  assertEquals(dropStockTails('There is fast fiber Wi-Fi with backup power so you can stay connected and settle in without a second thought.'), 'There is fast fiber Wi-Fi with backup power.');
  assertEquals(dropStockTails('Parking is free, so you can settle in without a second thought.'), 'Parking is free.');
  assert(lintReply('We keep it quiet so you can settle in without a second thought.').includes('boilerplate'));
  assert(VOICE.includes('about 20 words at most') && OUTPUT_ANSWER.includes('one amenity each'));
  assert(!OUTPUT_ANSWER.includes('so you can settle in without a second thought"'));
});

// ---- audit fixes (2026-12-16) -------------------------------------------------------------------------------------------------------
Deno.test('fix 1: the peso cut never empties the answer and keeps another fact in the same sentence', () => {
  assertEquals(P.dedupeAssembly('Your total is ₱5,000.', 'Total ₱5,000', true), 'Your total is ₱5,000.');
  assertEquals(P.dedupeAssembly('The deposit is PHP 1,000.', 'Deposit PHP 1,000', true), 'The deposit is PHP 1,000.');
  const r = P.dedupeAssembly('The total is ₱3,382, and free parking is right inside the gate.', '💰 Total ₱3,382', true);
  assert(/free parking is right inside the gate/i.test(r) && !r.includes('3,382'), r);
  assertEquals(P.dedupeAssembly('Parking is free. The total is ₱3,382.', 'Total ₱3,382', true), 'Parking is free.');
});
Deno.test('fix 2: a haggle on taken dates says they are reserved and gives the nearest window', async () => {
  const m = stub('Of course.');
  try {
    const t = await turn('Discount for oct 25-26?', { history: [], name: 'Dan' });
    assert(/already reserved/.test(t.reply) && /nearest open/.test(t.reply), t.reply);
    assert(/host also looks at special requests/.test(t.reply) && !/Shall we hold (those|that)/.test(t.reply), t.reply);
  } finally { m.restore(); }
});
Deno.test('fix 3c/3d: no second thank-you after a thanking opener; no second hold offer after "not yet"', async () => {
  const m = stub('Of course.');
  try {
    const t = await turn('Hi, is Oct 25 to 27 available?', { history: [], name: 'Ana' });
    assert(/so glad you found|thank you for/i.test(t.reply) && !/Thank you for thinking of us/.test(t.reply), t.reply);
    const d = await turn('not yet, maybe oct 20-21 later', { history: [['how much for oct 20-21?', 'One night with us comes to PHP 1,780.\n\nShall we hold those dates for you?']], name: 'Ana' });
    assert(!/Shall we hold/i.test(d.reply), d.reply);
  } finally { m.restore(); }
});
Deno.test('fix 4: the register is sticky - "ok" after Taglish turns keeps po; a full English sentence switches back', async () => {
  const hist: Array<[string, string]> = [['Available po ba ang Oct 19 to 21? 2 kami', 'Oct 19 to 21 is available.'], ['opo', 'Thank you.']];
  const m = stub('Yes, there is free parking.');
  try {
    const a = await turn('ok', { history: hist, name: 'Ben' });
    assert(/ po\b/.test(a.reply), a.reply);
    const b = await turn('Is there free parking for two cars at the property?', { history: hist, name: 'Ben' });
    assert(!/ po\b/.test(b.reply), b.reply);
  } finally { m.restore(); }
  const { stickyGuestLang, noLangSignal } = await import('./booking.ts');
  assertEquals(stickyGuestLang('ok', ['Available po ba ang Jan 15 to 18? 2 kami']), 'taglish');
  assertEquals(stickyGuestLang('Maria Santos 09171234567 m@example.com', ['opo po sige', 'Available po ba?']), 'taglish');
  assertEquals(stickyGuestLang('', ['Available po ba ang Jan 15 to 18? 2 kami']), 'taglish');
  assertEquals(stickyGuestLang('ok', ['naa pa bay bakante?']), 'bisaya');
  assertEquals(noLangSignal('Could you send the receipt details again please'), false);
});
Deno.test('fix 5: a Taglish guest gets the English price line, never "po ang isang gabi"', async () => {
  const m = stub('Yes, the home is lovely.');
  try {
    const t = await turn('hello! how much po for 2 pax? and available po for oct 20-21?', { history: [], name: 'Julia' });
    assert(!/po ang isang gabi/.test(t.reply) && /1,780|1,691/.test(t.reply), t.reply);
    assert(m.seen.every((x) => !/po ang isang gabi/.test(x)), 'the model hint carries no tl price line');
  } finally { m.restore(); }
});
Deno.test('fix 6: prep promises (Mark, Carla) go; the approved close and the turnover line stay', () => {
  const mark = P.dedupeAssembly("We'll have the queen bed freshly prepared and everything ready for your arrival.\n\nJan 9 to 11 is available.", '', true);
  assertEquals(mark, 'Jan 9 to 11 is available.');
  const turnover = "Jan 30 is open for 1 night. Check-in is from 2:00 PM, since we're preparing the unit after our earlier guest checks out. If it's ready a little sooner, we'll gladly message you right away.";
  assertEquals(P.dedupeAssembly(`${turnover} We'll make sure everything is fresh for your arrival.`, '', true), turnover);
  // Opus re-check fcb71c57: facts and instructions are not preparation promises.
  for (const keep of ['Check-out is at 12 noon. Before you leave, please make sure everything is turned off and the key is in the lockbox.', 'Parking is free. Freshly cleaned linens are provided.', 'Parking is free. Everything is set for self check-in with the smart lock.']) {
    assertEquals(P.dedupeAssembly(keep, '', true), keep);
  }
  assertEquals(P.dedupeAssembly('We\'ll have everything prepared before you arrive. Parking is free.', '', false), 'We\'ll have everything prepared before you arrive. Parking is free.');
});
Deno.test('fix 7: the closer after "thank you po!" carries a po', async () => {
  const m = stub('x');
  try {
    const t = await turn('thank you po!', { history: [['how much?', 'One night is PHP 1,780.']], name: 'Ella' });
    assert(/ po\b/.test(t.reply), t.reply);
  } finally { m.restore(); }
});
Deno.test('fix 8: the availability line comes before the price', async () => {
  const m = stub('One night with us comes to PHP 1,780.');
  try {
    const t = await turn('Available oct 20? how much', { history: [], name: 'Ken' });
    assert(t.reply.includes('PHP 1,780') && /available|open/.test(t.reply), t.reply);
    assert(t.reply.search(/is available|is open/) < t.reply.indexOf('PHP 1,780'), t.reply);
  } finally { m.restore(); }
});

Deno.test('canary golden x3 s78-welcome-te: "te" is Bisaya, so the reply is English', () => {
  assertEquals(guestLang('welcome te, ya'), 'bisaya');
  assertEquals(guestLang('Is it available?'), 'english');
});

Deno.test('canary a5df08a9: a restated price and a second welcome go', () => {
  const card = 'Booking directly with us brings your 2 nights to PHP 1,691 per night instead of the standard PHP 1,780: PHP 3,382 for the stay.';
  assertEquals(P.dedupeAssembly('For 2 adults from Jan 9 to 11, booking directly with us brings your 2 nights to PHP 1,691 per night instead of the standard PHP 1,780: PHP 3,382 for the stay. Parking is free.', card, true), 'Parking is free.');
  const ask = "We'd be delighted to have you with us. Which dates are you looking at?";
  assertEquals(P.dedupeAssembly("Our direct rate starts at PHP 1,780 per night. We'd love to have you.", ask, true), 'Our direct rate starts at PHP 1,780 per night.');
  assertEquals(P.dedupeAssembly("We'd love to have you.", ask, true), "We'd love to have you."); // never empties
  assertEquals(P.dedupeAssembly("Free parking is right inside the gate, and we'd be glad to show you where on arrival day.", ask, true), "Free parking is right inside the gate, and we'd be glad to show you where on arrival day.");
});

Deno.test('canary cbb2a805: a price question on known dates always carries the price; a lone prep promise goes', async () => {
  const m = stub("Opo, the dates are open, and we'd be glad to host the two of you po.");
  try {
    const t = await turn('hello! how much po for 2 pax? and available po for oct 20-21?', { history: [], name: 'Julia' });
    assert(/(?:PHP|₱)\s?1,780/.test(t.reply), t.reply);
  } finally { m.restore(); }
  assertEquals(P.dedupeAssembly('We\'ll have everything prepared so you can enjoy a smooth, restful arrival.', 'Jan 9 to 11 is available.', true), '');
  assertEquals(P.dedupeAssembly('We\'ll have everything prepared so you can enjoy a smooth, restful arrival.', '', true), 'We\'ll have everything prepared so you can enjoy a smooth, restful arrival.');
});

Deno.test('re-check cbb2a805: welcome facts stay; "te" is Bisaya only after a thanks word', () => {
  const ask = "We'd be delighted to have you with us. Which dates are you looking at?";
  assertEquals(P.dedupeAssembly('Kids of any age are welcome. Parking is free.', ask, true), 'Kids of any age are welcome. Parking is free.');
  assertEquals(P.dedupeAssembly('Glad to say pets are allowed. Parking is free.', ask, true), 'Glad to say pets are allowed. Parking is free.');
  assertEquals(guestLang('te, magkano po per night?'), 'taglish');
  assertEquals(guestLang('Hi, this is Te from Davao. Is it open?'), 'english');
});

Deno.test('re-check cce47c73: the welcome cut takes only a welcome to the guest, never a fact or a promise', () => {
  const ask = "We'd be delighted to have you with us. Which dates are you looking at?";
  for (const keep of ['We welcome pets of all sizes.', "We're happy to welcome kids too.", "We'll gladly check that for you."])
    assert(P.dedupeAssembly(`${keep} Parking is free.`, ask, false).includes(keep), keep);
  assert(!P.dedupeAssembly("Parking is free. We'd love to host you.", ask, false).includes('love to host'));
});

Deno.test('D-478 welcome clause: a fact sentence that ends in a welcome loses it when the code line welcomes the guest', () => {
  const wifi = 'Yes, we have free wifi throughout the unit, and we\'d be glad to have you stay with us.';
  const out = (nudge: string) => P.dedupeAssembly(wifi, nudge, false);
  for (const nudge of [P.firstDatesNudge('en'), P.firstDatesNudge('tl'), P.firstDatesNudge('bis')]) assertEquals(out(nudge), 'Yes, we have free wifi throughout the unit.');
});

Deno.test('D-478 audit: "look forward to having/welcoming/seeing you" is still cut', () => {
  const ask = P.firstDatesNudge('en');
  for (const w of ['welcoming you', 'having you', 'seeing you']) assertEquals(P.dedupeAssembly(`Parking is free. We look forward to ${w}.`, ask, false), 'Parking is free.');
  assertEquals(P.dedupeAssembly('The unit has a full kitchen, and we look forward to having you.', ask, false), 'The unit has a full kitchen.');
});

Deno.test('D-478 welcome clause: facts and non-welcomes stay', () => {
  const ask = P.firstDatesNudge('en');
  assertEquals(P.dedupeAssembly('We welcome pets if you ask first.', ask, false), 'We welcome pets if you ask first.');
  const slots = "Parking is free, and we'd love to show you the 2 parking slots.";
  assertEquals(P.dedupeAssembly(slots, ask, false), slots);
  const wifi = "Yes, we have free wifi, and we'd be glad to have you stay with us.";
  assertEquals(P.dedupeAssembly(wifi, 'Which dates are you looking at?', false), wifi); // no welcome in the code text
});
