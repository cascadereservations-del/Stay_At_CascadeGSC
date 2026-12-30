// deno test --no-check -A messenger-concierge/s139-undated.test.ts
// Live 2026-12-30 18:42: "Hello po available" got "Yes po, the unit is available for upcoming dates" while the home was booked
// until Jan 8. The calendar guard ran only when the guest named dates. Replayed through the real handle() with a stubbed model.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { openAsk, type Flow } from './booking.ts';
import { claimsUndated, dropUndated } from './voice.ts';
import { setProviderKey } from '../_shared/cascade-core/providers.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, probeEffects } = await import('./index.ts');

const now = new Date('2026-12-30T10:42:00Z');
const ago = (m: number) => new Date(now.getTime() - m * 60_000).toISOString();
let CAL: Array<Record<string, unknown>> = [];
let down = false;
type Call = { fx: string; text?: string; detail?: { risk?: string; note?: string } };
// deno-lint-ignore no-explicit-any
function fakeDb(row: any) {
  // deno-lint-ignore no-explicit-any
  const writes: Array<{ table: string; v: any }> = [];
  // deno-lint-ignore no-explicit-any
  const q = (table: string, f: Array<(r: any) => boolean> = []): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: table === 'calendar_events' ? (down ? null : CAL.filter((r) => f.every((p) => p(r)))) : [], error: down && table === 'calendar_events' ? { message: 'down' } : null });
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
async function turn(text: string, o: { flow?: Flow | null; history?: Array<[string, string]>; name?: string | null; human?: string | null } = {}) {
  const history = o.history ?? [];
  const row = { psid: 'probe:s139', guest_name: o.name === undefined ? 'Irish' : o.name, human_until: o.human ?? null, bot_turns: history.length, last_risk: null, last_mid: null, booking_flow: o.flow ?? null,
    history: history.flatMap(([g, b], i) => [{ role: 'guest', text: g, at: ago(40 - 2 * i) }, { role: 'bot', text: b, at: ago(39 - 2 * i) }]) };
  const { db, writes } = fakeDb(row);
  const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'probe:s139' }, recipient: { id: 'page' }, message: { mid: 'm-' + Math.random(), text } }, 'auto', probeEffects(calls as any, o.name === undefined ? 'Irish' : o.name, now), now);
  const reply = calls.filter((c) => c.fx === 'send').map((c) => c.text).join('\n\n');
  if (Deno.env.get('S139_SHOW')) console.log(`\n>>> ${text}\n${reply}\n<<<`);
  const saved = writes.filter((w) => w.table === 'concierge_threads').at(-1)?.v;
  return { reply, calls, saved };
}

const BOOKED = [
  { checkin_date: '2026-12-29', checkout_date: '2027-01-08', status: 'confirmed', source: 'airbnb' },
  { checkin_date: '2027-01-26', checkout_date: '2027-01-30', status: 'confirmed', source: 'airbnb' },
];
const LIVE = "Yes po, the unit is available for upcoming dates. We'd be delighted to have you with us.";
const CLAIM = /\b(?:is|are|yes[^.]*) (?:still |currently )?(?:available|open|vacant)\b|available for|bakante/i;
async function ask(text: string, model = LIVE, cal = BOOKED, o: Parameters<typeof turn>[1] = {}) {
  CAL = cal; const m = stub(model);
  try { return (await turn(text, o)).reply; } finally { m.restore(); down = false; }
}

Deno.test('s139: the live chat - no dates, booked now: until when, then the dates ask, never "available"', async () => {
  const r = await ask('Hello po available');
  assert(/booked until January 8/.test(r) && /Which dates/.test(r) && /check-in and check-out/.test(r), r);
  assert(!CLAIM.test(r) && r.endsWith('Cassy, Cascade Concierge') && r.startsWith('Hi Irish'), r);
});
Deno.test('s139: the same ask as guests type it', async () => {
  for (const t of ['Available?', 'available po ba?', 'Hi! Is the unit available?', 'avail pa po?', 'May bakante po ba?', 'Hello maam available pa po ba ang unit', 'vacant po?', 'Good evening, do you have a vacancy?', 'available na po ba?', 'available po ba yung unit nyo?', 'available pa po bang unit?', 'Meron po bang available?', 'Available paba?', 'available poba', 'available for two?', 'Available ba siya?', 'Naa bay available?', 'Libre pa ba ang unit?', 'Is the unit available for long stay?', 'Is it available for a family of 3?']) {
    const r = await ask(t);
    assert(/January 8/.test(r) && !/unit is available|Yes po, /.test(r), `${t}: ${r}`);
  }
});
Deno.test('s139: free tonight or calendar down: only the dates ask, no claim either way', async () => {
  for (const d of [false, true]) {
    CAL = []; const m = stub(LIVE); down = d;
    try { const r = (await turn('Hello po available')).reply; assert(!CLAIM.test(r) && !/booked/.test(r) && /Which dates/.test(r), r); } finally { m.restore(); down = false; }
  }
});
Deno.test('s139: another question in the message keeps its answer', async () => {
  const r = await ask('How much po per night? Available po ba?', "The unit is available po. Our direct rate starts at PHP 1,780 per night. We'd be glad to have you.");
  assert(/1,780/.test(r) && /booked until January 8/.test(r) && !/unit is available/.test(r), r);
});
Deno.test('s139: a claim nobody asked for goes too', async () => {
  const r = await ask('How much po per night?', "Our direct rate starts at PHP 1,780 per night. Yes po, the unit is available for upcoming dates. We'd be glad to have you.");
  assert(/1,780/.test(r) && !/is available for/.test(r), r);
});
Deno.test('s139: a follow-up turn asks for the dates as well', async () => {
  const r = await ask('available po ba?', LIVE, BOOKED, { history: [['Hello', 'Hi Irish, thank you for messaging Cascade Hideaway.']] });
  assert(/January 8/.test(r) && /dates/i.test(r) && !/unit is available/.test(r), r);
});
Deno.test('s139: named dates and amenities are answered as before', async () => {
  const open = await ask('Is Jan 10 to 12 available?'); assert(/Jan 10 to 12/.test(open) && /available|open/i.test(open) && !/booked until/.test(open), open);
  const taken = await ask('Is Jan 5 to 7 available?'); assert(/already reserved/.test(taken), taken);
  const wifi = await ask('Is Wi-Fi available?', "Yes, fast Wi-Fi is available in the whole home. We'd be glad to have you."); assert(/Wi-Fi is available/.test(wifi) && !/booked until/.test(wifi), wifi);
});
Deno.test('s139: the pure pieces', () => {
  assertEquals(openAsk('Hello po available'), 'pure');
  assertEquals(openAsk('Is parking available?'), null);
  assertEquals(openAsk('What time does the gate open?'), null);
  assertEquals(openAsk('How much po, available?'), 'mixed');
  for (const s of ['Yes po, available po.', 'We are available.', 'The home is open for bookings.', 'We have open dates in January.', 'January is still open po.', 'Available po ang unit.', "Yes, it's available po."]) assert(claimsUndated(s), s);
  for (const s of ['Free parking is available.', "We'll gladly check our availability for you.", 'The unit is not available tonight.', 'Our home is currently booked until January 8.', 'Our nearest open window is Jan 8 to 26.', "We're available here anytime for questions.", 'The kitchen in the home is available for light cooking.', 'The home has Wi-Fi available for you.']) assert(!claimsUndated(s), s);
  assertEquals(dropUndated('Yes po, the unit is available. Parking is free.').trim(), 'Parking is free.');
});
Deno.test('s139: the whole house ("buong bahay") is the home too', () => {
  for (const s of ['Available po ang buong bahay.', 'Available pa po ang bahay.', 'Opo, bakante po ang buong bahay!', 'Ang bahay ay available po.']) assert(claimsUndated(s), s);
  for (const s of ['Kasama na po ang buong bahay sa rate.', 'Hindi po available ang buong bahay ngayon.', 'Hindi na po available ang unit.', 'Hindi pa po bakante ang bahay ngayon.', 'Dili pa available ang unit.', 'Nakapaloob na rito ang gamit sa buong bahay pati ang fiber Wi-Fi.', 'Available po ang parking sa harap ng bahay.', 'Kapag available po ang buong bahay, sasabihan namin kayo.', 'May libreng parking po sa bahay.']) assert(!claimsUndated(s), s);
});
// Opus review 2026-12-30: wordings that slipped past the first version, and right answers it cut.
Deno.test('s139 review: a claim in any shape goes', () => {
  for (const s of ['Yes po, available po!', 'Opo, available po kami.', 'We have availability.', 'May available pa po kami.', 'May bakante pa po kami.', "The unit's available.", 'We have vacancies.', 'We have openings in January.', 'Our calendar is open.', 'The unit will be available.', 'Our cozy home is available for upcoming dates.', "Yes, it's available for longer stays.", 'Yes, we still have open dates.', 'Yes po, open pa po.', 'The unit is free for your stay.', 'We still have slots po.', "There's still availability this month.", 'Our home in General Santos is available.', 'Available po ang unit.', 'The dates are open.', 'The room is available.', 'Yes, we do have availability.', 'We do have available dates this month.', 'May available pa po tayo.', 'Yes, our lovely little home is still open for bookings.']) assert(claimsUndated(s), s);
});
Deno.test('s139 review: right answers stay whole', () => {
  for (const s of ["Yes, it's free for guests.", 'The home is open to 3 guests, children included.', 'Our home is open to guests from 2:00 PM.', 'The house is open plan, with a kitchen and living area.', 'A hair dryer is available in the unit.', 'We have a hair dryer available.', 'Early check-in is available for a small fee.', 'The unit is available only to registered guests.', "Once your dates are set, we'll check if the unit is available.", 'The iron and board are available in the unit.', 'Grab is available around the area.', 'Our direct rate starts at PHP 1,780 per night.', 'Extra towels are available on request.', 'The mall is open until 9 PM.', 'The property gate is open until 10 PM.', 'The house keys are available from the lockbox.', 'This month a promo is available.', 'The second room is available for your kids.', 'Our home is free of smoke.', 'A clothes line outside the home is there, and an iron inside the unit is available.', 'The shop near the house is open.', 'Yes, walk-ins are welcome as long as the unit is available.', 'Available po ang iron and board.', 'The kitchen in the home is available for your use.', 'We have an available parking slot.', 'The home is available from October 9th onwards.', 'You may book on our site, where live availability is shown.']) assert(!claimsUndated(s), s);
  assert(!claimsUndated("Yes, it's available.", false));
});
Deno.test('s139 review: the same through the real handler', async () => {
  const until = /booked until January 8/, bad = /available for|unit is available|available po!|it's available|openings/;
  for (const [g, m] of [['available na po ba?', 'Yes po, available po!'], ['available po ba yung unit nyo?', "Yes po, it's available."], ['Is the unit available for long stay?', "Yes, it's available for longer stays."], ['How much po? available?', 'Our cozy home is available for upcoming dates. Our direct rate starts at PHP 1,780 per night.'], ['Is the unit available for my barkada reunion?', 'Yes, the unit is available. We would love to host you.']]) {
    const r = await ask(g, m); assert(until.test(r) && !bad.test(r), `${g}: ${r}`);
  }
  const op = await ask('How much per night?', 'Our direct rate starts at PHP 1,780 per night. We have openings in January.'); assert(/1,780/.test(op) && !bad.test(op), op);
  const pk = await ask('available po? is parking free?', "Yes, it's free for guests."); assert(until.test(pk) && /free for guests/.test(pk), pk);
  for (const [g, m] of [['How many guests can stay?', 'The home is open to 3 guests, children included.'], ['What time is check-in?', 'Our home is open to guests from 2:00 PM.'], ['What does the house look like?', 'The house is open plan, with a kitchen and living area.'], ['Is the hair dryer available?', "Yes, it's available."]]) {
    const r = await ask(g, m); assert(r.includes(m.replace(/\.$/, '')) && !until.test(r), `${g}: ${r}`);
  }
});
Deno.test('s139 review: a booking started without dates, and dates named earlier that are taken', async () => {
  const f: Flow = { step: 'dates', lang: 'en', started_at: ago(5), updated_at: ago(2) };
  for (const r of [await ask('I want to book, is it available?', 'Yes, the unit is available for upcoming dates.'), await ask('available po ba?', LIVE, BOOKED, { flow: f })])
    assert(/booked until January 8/.test(r) && !/is available/.test(r) && /dates/.test(r), r);
  const t = await ask('available po ba?', LIVE, BOOKED, { history: [['Jan 5 to 7 po', 'Thank you for thinking of us for Jan 5 to 7. Those dates are already reserved.']] });
  assert(/already reserved/.test(t) && !/unit is available/.test(t), t);
});
Deno.test('s139 re-check: other months, the gate and the crib', async () => {
  const h: { history: [string, string][] } = { history: [['Jan 5 to 7 po', 'Those dates are already reserved.']] };
  for (const [g, m] of [['How about February, available?', 'Yes, February is open.'], ['Is next weekend available?', 'Yes, next weekend is available.']]) {
    const r = await ask(g, m, BOOKED, h); assert(/booked until January 8/.test(r) && !/Jan 5|is open|weekend is available/.test(r), `${g}: ${r}`);
  }
  const grill = await ask('Is there a grill available at the place?', "Yes, it's available for guests to use."); assert(/for guests to use/.test(grill) && !/booked until/.test(grill), grill);
  const walk = await ask('Do you accept walk ins?', 'Yes, walk-ins are welcome as long as the unit is available.'); assert(/as long as/.test(walk), walk);
  const d20 = await ask('How about the 20th, available?', 'Yes, it is available.', BOOKED, h); assert(!/Jan 5|it is available/.test(d20), d20);
  const gate = await ask('Until what time is the gate open?', 'The property gate is open until 10 PM.'); assert(/until 10 PM/.test(gate) && !/booked until/.test(gate), gate);
  const crib = await ask('available po? may crib ba?', "Yes, there's an available crib on request."); assert(/crib/.test(crib) && /booked until January 8/.test(crib), crib);
  const free = await ask('available po? how much', 'The unit is free for your stay. Our direct rate starts at PHP 1,780 per night.'); assert(!/is free/.test(free) && /1,780/.test(free), free);
});
