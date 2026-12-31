// deno test --no-lock --node-modules-dir=auto --allow-env --allow-read messenger-concierge/book-card.test.ts
// D-472 contract sections 3-5 on the messenger-concierge side: the booking card (words, body, gates, once per conversation, probe), the chat menu bodies,
// the Page-inbox echo alert and the Telegram card send alert. Frozen clock: `now`. No network: probeEffects and a fake db.
import { assert, assertEquals, assertFalse } from 'jsr:@std/assert@1';
import { CARD, cardAsked, CARD_BUTTON, CARD_TEXT, CARD_URL, cardBlock, CARD_ALLOWED, cardWanted, cardPayload, type CardGate, GET_STARTED_PAYLOAD, MENU_TITLE, MENU_URL, PROFILE_CLEAR_BODY, PROFILE_SET_BODY, sendCardOnce } from './book-card.ts';
import { postbackText } from './priority.ts';
import { SITE_URL } from '../_shared/cascade-core/facts.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, openHandoff, probeEffects, sendHostReply } = await import('./index.ts');

// ---- earlier time and distance questions (real test 2026-12-31) ----
const earlier = (p: string) => cardWanted('How much per night?', 'Our direct rate starts at PHP 1,780 per night. Which dates?', [{ role: 'guest', text: p }], new Date('2026-12-31T05:30:00Z'));
Deno.test('button: a plain check-in time or distance question earlier in the chat does not hide it', () => {
  for (const p of ['what time po ang check in?', 'unsa kalayo sa SM?', 'how far is the airport?', 'What time is check-in?', 'what time is check in and check out po?', 'what is the check in time?', "what's your check-in time", 'check in time po?', 'when is check in?', 'what time can I check in?',
    'anong oras po ang check in?', 'anong oras pwede mag check in', 'unsay oras pwede mo check in', 'how far is it from SM City?', 'how far are you from the airport?', 'how far is the place from KCC?', 'gaano po kalayo sa SM?', 'gaano kalayo kayo sa airport?', 'malayo ba sa airport?', 'pila ka minutes sa SM?',
    'where are you located?', 'where is the unit po?', 'what is the exact address?', 'can I get the location?', 'saan po kayo banda?', 'saan po ang location ninyo?', 'asa mo dapit?']) assert(earlier(p), p);
});
Deno.test('button: a time or distance question with anything else still hides it', () => {
  for (const p of ['what time is check in, I already booked', 'I already booked. what time is check in?', 'what time is check in tomorrow?', 'what time can I check in today', 'can I check in early?', 'can we have a late check out?', 'what time is check in, the wifi is not working', 'how far is the airport? we already paid', 'how far is SM, there is a fire', 'what time is check in? I want to cancel', 'what time is check in, can I move my dates?', 'how far is the airport, can I talk to a person?', 'where is the key', 'where is my booking', 'how far is my refund', 'what time is my check in', 'unsa oras check in, nakabayad na ko', 'what time is check out po?', 'what time can we check out', 'unsa oras ang check out?', 'saan', 'asa', 'saan po kayo?', 'Where are you??', 'anong oras check in namin', 'where are you, we are outside']) assertFalse(earlier(p), p);
});

// ---- the host's two options for a pet word (audit 31 Dec): the real openHandoff, no model reachable ----
async function storedOptions(text: string, risk: string): Promise<string[]> {
  let options: string[] = [];
  // deno-lint-ignore no-explicit-any
  const chain = (result: unknown): any => new Proxy(() => {}, { get: (_t, k) => k === 'then' ? (ok: (v: unknown) => void) => ok(result)
    : k === 'insert' ? (row: { options?: string[] }) => { if (row.options) options = row.options; return chain({ data: { id: '00000000-0000-0000-0000-000000000000' }, error: null }); }
    : () => chain(result) });
  const db = { from: () => chain({ data: [], error: null }), rpc: () => chain({ data: null, error: null }) };
  // deno-lint-ignore no-explicit-any
  await openHandoff(db as any, { psid: 'probe:pet', guest_name: 'Ben', history: [], booking_flow: null } as any, text, risk as any, 'link');
  return options;
}
Deno.test('pets audit: the fixed options are for a pet request only', async () => {
  for (const [text, risk] of [['the unit is dirty, there is dog hair on the bed', 'complaint'], ['I want a refund, you did not tell me no pets', 'refund'], ['a dog bit my child', 'policy_exception'],
    ['we have no pets, can we get 1500 per night?', 'policy_exception'], ['the aircon is not working and there is a stray cat', 'complaint'], ['may ipis at may pusa sa loob', 'complaint'],
    ['your neighbor dog is barking we cannot sleep', 'complaint'], ['I already paid, can I bring my dog?', 'payment'], ['is there a hot dog stand nearby?', 'policy_exception']]) {
    assertFalse((await storedOptions(text, risk)).some((o) => /pet-free/.test(o)), text);
  }
  for (const text of ['can we bring our doggie?', 'pwede magdala ng asong maliit?', 'do you allow pets?']) assertEquals((await storedOptions(text, 'policy_exception')).length, 2, text);
});

// ---- words and bodies, word for word ----
Deno.test('card: text, button title (20 characters), url and body shape are the contract', () => {
  assertEquals(CARD_TEXT, 'You may view open dates and our direct rate here, whenever you are ready. 🌿');
  assertEquals(CARD_BUTTON, 'View Dates & Reserve');
  assert(CARD_BUTTON.length <= 20, String(CARD_BUTTON.length));
  assertEquals(CARD_BUTTON.length, 20);
  assertEquals(CARD_URL, 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/?utm_source=messenger');
  const b = cardPayload('123');
  assertEquals(b, { recipient: { id: '123' }, messaging_type: 'RESPONSE', message: { attachment: { type: 'template', payload: { template_type: 'button', text: CARD_TEXT, buttons: [{ type: 'web_url', url: CARD_URL, title: CARD_BUTTON }] } } } });
  assertEquals(b.message.attachment.payload.buttons.length, 1);
});
Deno.test('menu: set body = get_started GET_STARTED + ONE persistent_menu item, locale default, composer open, web_url, title <= 30, ?utm_source=messenger_menu', () => {
  assertEquals(PROFILE_SET_BODY.get_started, { payload: 'GET_STARTED' });
  assertEquals(GET_STARTED_PAYLOAD, 'GET_STARTED');
  assertEquals(PROFILE_SET_BODY.persistent_menu.length, 1);
  const m = PROFILE_SET_BODY.persistent_menu[0];
  assertEquals(m.locale, 'default');
  assertEquals(m.composer_input_disabled, false);
  assertEquals(m.call_to_actions.length, 1);
  assertEquals(m.call_to_actions[0], { type: 'web_url', title: '📅 View Open Dates & Reserve', url: 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/?utm_source=messenger_menu' });
  assert(MENU_TITLE.length <= 30, String(MENU_TITLE.length));
  assert(MENU_URL.endsWith('?utm_source=messenger_menu'));
});
Deno.test('menu: clear body deletes exactly persistent_menu and get_started (what set did before: the rollback)', () => {
  assertEquals(PROFILE_CLEAR_BODY, { fields: ['persistent_menu', 'get_started'] });
});
Deno.test('menu: a GET_STARTED tap is still a plain greeting ("Hi"), and a priority referral is still not', () => {
  assertEquals(postbackText({ postback: { title: 'Get Started', payload: 'GET_STARTED' } }), 'Hi');
  assertEquals(postbackText({ postback: { payload: 'GET_STARTED', referral: { ref: 'priority' } } }), '');
});

// ---- the gate ----
const open: CardGate = { mode: 'auto', replySent: true, text: 'How much for Dec 14 to 16?', asked: true, staying: false, verified: false, hostHeld: false, handoff: false, hostOpen: 0, risk: 'routine', flowStep: null, hasBooking: false, longStay: false };
Deno.test('card gate: open when every condition is clear (no flow, or a flow still choosing dates)', () => {
  assertEquals(cardBlock(open), null);
  assertEquals(cardBlock({ ...open, flowStep: 'dates' }), null);
  assertEquals(cardBlock({ ...open, flowStep: 'checkout' }), null);
  assertEquals(cardBlock({ ...open, replySent: undefined }), null); // a probe: nothing is sent, the effect is recorded
});
Deno.test('card gate: each blocker alone closes it, with its reason', () => {
  const cases: Array<[Partial<CardGate>, string]> = [
    [{ mode: 'suggest' }, 'mode'], [{ mode: 'off' }, 'mode'],
    [{ replySent: false }, 'reply_failed'],
    [{ asked: false }, 'not_asked'], [{ text: '' }, 'not_asked'],
    [{ staying: true }, 'staying'], [{ verified: true }, 'staying'],
    [{ hostHeld: true }, 'host_held'],
    [{ handoff: true }, 'handoff'], [{ hostOpen: 1 }, 'handoff'],
    [{ risk: 'access' }, 'risk'], [{ risk: 'policy_exception' }, 'risk'], [{ risk: 'uncertain' }, 'risk'],
    [{ flowStep: 'pax' }, 'flow_past_dates'], [{ flowStep: 'contact' }, 'flow_past_dates'], [{ flowStep: 'confirm' }, 'flow_past_dates'], [{ flowStep: 'await_receipt' }, 'flow_past_dates'],
    [{ hasBooking: true }, 'booked'],
    [{ longStay: true }, 'long_stay'],
  ];
  for (const [o, why] of cases) assertEquals(cardBlock({ ...open, ...o }), why, JSON.stringify(o));
});

// ---- the card trigger (contract section 9): a closed vocabulary. Every token of every guest turn (any age) and of this message must be on the frozen allowed list ----
const T0 = new Date('2026-12-04T00:05:30Z');
const QUOTE = 'Our direct rate starts at PHP 1,780 per night. Which dates?'; // a reply that quotes a rate and asks for dates, so only the guest text can stop the card
const NOTHING = 'Salamat po, we will be glad to help you.'; // a reply that quotes and asks for nothing
const day = (n: number) => new Date(T0.getTime() - n * 86_400_000).toISOString();
const g = (text: string, ago = 0.01) => ({ role: 'guest', text, at: day(ago) });
const want = (text: string, reply = QUOTE, history: unknown = []) => cardWanted(text, reply, history, T0);
const SHIPPED_ON = CARD.on;
Deno.test('card ships ON', () => assert(SHIPPED_ON));


Deno.test('trigger: MUST be no card (the third audit findings), alone and after a greeting', () => {
  const no = [
    'I already book Dec 10 to 12', 'nag book ako for Dec 10, magkano per night', 'Nagbook ko Dec 10, pila per night', 'Nakapag-book na kami Dec 10-12, available ba maaga ang unit?',
    'naa na mi diri, open ba ang unit karong gabii', 'we have a booking on Dec 10, how much per night po ulit?', 'I have a reservation Dec 10-12, how much is the remaining balance for the stay?',
    'We booked Dec 10 to 12. Is Dec 13 available too?', 'We booked two nights, how much for a third night?', 'naka reserve na po kami Dec 10, available po ba ang unit ng 10am?',
    'Can we stay one more night? How much po?', 'How much for another night?', 'How much for an extra night?', 'Pwede pa ba kami mag stay ng isa pang gabi? Magkano po?',
    'magkano po additional 1 night', 'pila ang dugang usa ka gabii', 'Is tonight still available? we want to stay longer', 'Is Dec 6 still available? We check out tomorrow and want to stay longer',
    'Please book us a car for tomorrow', 'Can you book a driver for us tomorrow?', 'pwede pa book ng motor?', 'I want to book island hopping', 'Is the host available tonight? we need help',
    'May available bang towel ngayong gabi', 'The Netflix is not available tonight', 'How much is the damage for the unit?',
  ];
  for (const t of no) for (const hist of [[], [g('Hi')]]) assertFalse(want(t, QUOTE, hist), t);
});
Deno.test('trigger: MUST be no card, a bad EARLIER turn of the history (any age, even 10 days old) closes it for a clean ask now', () => {
  const bad = [
    ['We just checked in', 'How much per night if we stay until Sunday?'], ['Nakapasok na po kami, thank you', 'Is Sunday available?'], ['nakacheck in na kami', 'magkano per night?'],
    ['We are inside now', 'Is tomorrow night available?'], ['Nakasulod na mi', 'Is Sunday available?'],
    ['I booked your place Dec 10', 'magkano per night'], ['May booking po kami Dec 10', 'magkano per night'], ['naa koy booking Dec 10', 'magkano per night'], ['nagpa reserve po ako kahapon', 'magkano per night'],
    ['I sent the GCash payment yesterday', 'How much per night?'], ['Nagbayad na po ako ng downpayment', 'Is Dec 14 available?'],
    ['What time can we check in tomorrow?', 'Is Sunday available?'], ['papunta na po kami', 'Is Sunday available?'], ['Nag check out na kami', 'Is Sunday available?'],
  ];
  for (const [earlier, now] of bad) for (const ago of [0.01, 3, 10, 400]) assertFalse(want(now, QUOTE, [g(earlier, ago)]), `${earlier} -> ${now} (${ago} d)`);
});
Deno.test('trigger: no card for an attachment or empty turn, an unreadable history, or a history at the 32-entry cap', () => {
  for (const hist of [[g('')], [g('   ')], [{ role: 'guest', at: day(1) }], [{ role: 'guest', text: null, at: day(1) }], [g('Hi'), g('')], [g('Hi'), g('👍')], [null], ['x'], [{ role: 'guest', text: 42, at: day(1) }]]) assertFalse(want('How much per night?', QUOTE, hist), JSON.stringify(hist));
  for (const bad of [undefined, null, 'x', {}]) assertFalse(cardWanted('How much per night?', QUOTE, bad, T0), String(bad));
  assertFalse(want('', QUOTE)); assertFalse(want('   ', QUOTE)); assertFalse(want('👍', QUOTE)); assertFalse(want('How much per night? 🙂 (see photo)', QUOTE)); // an unknown word (photo) or only an emoji
  const turn = (i: number) => (i % 2 ? { role: 'bot', text: 'Hello po', at: day(1) } : g('Hi'));
  assert(want('How much per night?', QUOTE, Array.from({ length: 31 }, (_, i) => turn(i))), '31 entries is under the cap');
  assertFalse(want('How much per night?', QUOTE, Array.from({ length: 32 }, (_, i) => turn(i))), '32 entries = at the cap');
  assertFalse(want('How much per night?', QUOTE, Array.from({ length: 40 }, (_, i) => turn(i))));
});
Deno.test('trigger: MUST be a card (empty or greeting-only history)', () => {
  const yes = ['How much per night?', 'hm po', 'magkano po?', 'pila per night?', 'Is Dec 14 available?', 'Is the unit available Dec 10-12?', 'available po ba tonight?', 'I want to book Dec 14', 'pwede po mag book Dec 20?',
    'Hello po, how much for 2 nights for 4 pax?', 'rates po?', 'Available po ba Dec 14 to 16?', 'magkano po 2 nights', 'can I book a stay next week?', 'May vacant ba sa Dec 24?', 'Is there a vacancy Dec 24 to 26?', 'Good morning, how much for the weekend in December?', 'Hi po, is Saturday open?'];
  for (const t of yes) for (const hist of [[], [g('Hi')], [g('Hello po good morning', 20), g('hi')]]) assert(want(t, QUOTE, hist), t);
  assert(want('how much is the unit for Dec 28 to 30?', QUOTE, [g('hi')]));
  assert(want('Dec 28 2pax how much per night?', QUOTE, [])); assert(want('Is the 24th available?', QUOTE, []));
});
Deno.test('trigger: the current message needs ONE ask: availability beside a date/night/room word, a price word, or book/reserve in a request phrase', () => {
  assertFalse(want('Good morning po')); assertFalse(want('Dec 14 to 16')); assertFalse(want('available po')); // no ask, or availability with nothing to be available for
  assertFalse(want('Hello, is the place available?'), 'availability with no date, night, room or unit word is not an ask'); // "place" is not one of them
  assertFalse(want('I want to stay Dec 14')); assertFalse(want('book Dec 14 po')); assertFalse(want('Dec 14 book'), 'book/reserve only inside a request phrase');
  assert(want('how can I reserve Dec 14?')); assert(want('how to book po?')); assert(want('would like to book Dec 14')); assert(want('can i book Dec 14')); assert(want('pwede ba mag reserve Dec 14'));
  assert(want('Is a room open?')); assert(want('open ba ang unit?'));
});
Deno.test('trigger: "in" may follow a month or stand before a date, otherwise no card', () => {
  assert(want('how much in December?')); assert(want('Is the unit available in 2 nights?')); assert(want('available Dec in 14'));
  assertFalse(want('how much in the unit?')); assertFalse(want('Is the unit available in?')); assertFalse(want('is in the unit available Dec 14?'));
});
Deno.test('trigger: the allowed set is frozen and holds none of the deliberately absent words', () => {
  assert(Object.isFrozen(CARD_ALLOWED));
  const absent = ('we us our my kami kita mi namo namin nako ko akin already still pa na more another extra add additional one dugang dagdag isa booked reserved booking reservation nag naka nakapag nagpa check out ' +
    'paid balance bayad gcash deposit arrive here inside andito car driver towel').split(' ');
  for (const w of absent) assertFalse(CARD_ALLOWED.has(w), `"${w}" must never be allowed`);
  for (const w of ['hi', 'how', 'much', 'magkano', 'pila', 'available', 'book', 'reserve', 'dec', 'tonight', 'night', 'unit', 'mag', 'in']) assert(CARD_ALLOWED.has(w), w);
});
Deno.test('trigger: Cassy reply must state a rate, open or booked dates, or ask for the dates or guests of a new stay', () => {
  assertFalse(want('Available po ba Dec 14 to 16?', NOTHING));
  assertFalse(want('How much per night?', ''));
  assert(want('Available po ba Dec 14 to 16?', 'Yes po, Dec 14 to 16 is available.')); // open dates
  assert(want('Available po ba Dec 14 to 16?', 'Sorry po, Dec 14 to 16 is fully booked.')); // booked dates
  assert(want('How much per night?', 'Sure po! What dates and how many guests will it be?')); // asks for a new stay's dates and guests
  assert(want('How much per night?', 'It is PHP 3500 a night.')); assert(want('How much per night?', '3,500 pesos po'));
});

// ---- once per conversation: the column concierge_threads.book_card_at, claimed by an update (section 7) ----
type CardOpts = { threadRows?: number; threadError?: boolean; handoffs?: unknown[]; handoffError?: boolean };
function cardDb(o: CardOpts = {}) {
  const ops: string[] = []; let claimed = false;
  // deno-lint-ignore no-explicit-any
  const db: any = { from: (t: string) => {
    ops.push(`from ${t}`);
    // deno-lint-ignore no-explicit-any
    const b: any = {
      select: (c: string) => { ops.push(`select ${c}`); return b; },
      update: (v: Record<string, unknown>) => { ops.push(`update ${JSON.stringify(Object.keys(v))}`); return b; },
      eq: (c: string, v: unknown) => { ops.push(`eq ${c}=${v}`); return b; },
      is: (c: string, v: unknown) => { ops.push(`is ${c} ${v}`); return b; },
      limit: () => b,
      then: (res: (x: unknown) => void) => {
        if (t === 'concierge_handoffs') return res(o.handoffError ? { data: null, error: { message: 'down' } } : { data: o.handoffs ?? [], error: null });
        if (o.threadError) return res({ data: null, error: { message: 'column book_card_at does not exist' } });
        const rows = o.threadRows ?? (claimed ? 0 : 1); claimed = true;
        return res({ data: Array.from({ length: rows }, () => ({ psid: '777' })), error: null });
      },
    };
    return b;
  } };
  return { db, ops };
}
Deno.test('once: the claim is an update of book_card_at where it is null; one row back sends; the second turn sends nothing', async () => {
  const { db, ops } = cardDb(); const sent: string[] = []; const logs: string[] = [];
  const send = (p: string) => { sent.push(p); return Promise.resolve(true); };
  assertEquals(await sendCardOnce(db, '777', send, 'T', (m) => logs.push(m)), 'sent');
  assertEquals(await sendCardOnce(db, '777', send, 'T', (m) => logs.push(m)), 'skipped');
  assertEquals(sent, ['777']);
  assert(ops.includes('from concierge_threads') && ops.includes('update ["book_card_at"]') && ops.includes('eq psid=777') && ops.includes('is book_card_at null'), ops.join(' | '));
  assert(!ops.includes('from app_settings'), 'the marker is never an app_settings row');
  assertEquals(logs, []);
});
Deno.test('once: zero rows back (already set, or no thread row) sends nothing', async () => {
  const { db } = cardDb({ threadRows: 0 }); let n = 0;
  assertEquals(await sendCardOnce(db, '777', () => { n++; return Promise.resolve(true); }, 'T'), 'skipped');
  assertEquals(n, 0);
});
Deno.test('once: an error or a missing column sends nothing, with one log line; a throwing send never throws out', async () => {
  const a = cardDb({ threadError: true }); const la: string[] = []; let n = 0;
  assertEquals(await sendCardOnce(a.db, '777', () => { n++; return Promise.resolve(true); }, 'T', (m) => la.push(m)), 'failed');
  assertEquals(n, 0); assertEquals(la.length, 1);
  const b = cardDb(); const lb: string[] = [];
  assertEquals(await sendCardOnce(b.db, '777', () => Promise.reject(new Error('net')), 'T', (m) => lb.push(m)), 'failed');
  assertEquals(lb.length, 1);
});
Deno.test('failure: a refused card leaves the marker set (never a second card), one log line, and no release write', async () => {
  const { db, ops } = cardDb(); const logs: string[] = []; let sends = 0;
  assertEquals(await sendCardOnce(db, '777', () => { sends++; return Promise.resolve(false); }, 'T', (m) => logs.push(m)), 'failed');
  assertEquals(await sendCardOnce(db, '777', () => { sends++; return Promise.resolve(true); }, 'T', (m) => logs.push(m)), 'skipped');
  assertEquals(sends, 1);
  assertEquals(logs.length, 1);
  assertEquals(ops.filter((o) => o.startsWith('update')).length, 2); // two claims, no release (no delete or reset)
});
Deno.test('open handoff gate: an open handoff of ANY risk and ANY age (a policy_exception from a 28-night request, days old) means no card and no claim', async () => {
  for (const handoffs of [[{ id: 'h1' }], [{ id: 'h2', risk: 'policy_exception', created_at: '2026-11-01T00:00:00Z' }], [{ id: 'h3', risk: 'uncertain' }]]) {
    const { db, ops } = cardDb({ handoffs }); let n = 0;
    assertEquals(await sendCardOnce(db, '777', () => { n++; return Promise.resolve(true); }, 'T'), 'skipped');
    assertEquals(n, 0);
    assert(ops.includes('eq status=open') && ops.includes('eq psid=777'));
    assertFalse(ops.some((o) => o.startsWith('update')), 'the marker is not spent when a handoff blocks the card');
  }
});
Deno.test('open handoff gate: a read error means no card and no claim', async () => {
  const { db, ops } = cardDb({ handoffError: true }); let n = 0; const logs: string[] = [];
  assertEquals(await sendCardOnce(db, '777', () => { n++; return Promise.resolve(true); }, 'T', (m) => logs.push(m)), 'failed');
  assertEquals(n, 0); assertEquals(logs.length, 1);
  assertFalse(ops.some((o) => o.startsWith('update')));
});

// ---- through the real handle() with probe effects ----
const now = new Date('2026-12-04T00:05:30Z');
const GUEST_AT = '2026-12-04T00:00:00.000Z';
type Call = { fx: string; text?: string; detail?: Record<string, unknown> };
type Row = { psid: string; guest_name: string | null; human_until: string | null; bot_turns: number; history: unknown[]; last_risk: null; last_mid: null; booking_flow: unknown; verified_until?: string; last_host_at?: string | null };
function fakeDb(row: Row, o: { readError?: boolean; claims?: Set<string>; order?: string[]; handoffs?: unknown[]; upsertError?: boolean; hangClaim?: boolean } = {}) {
  const writes: Array<{ table: string; v: unknown }> = [];
  const claims = o.claims ?? new Set<string>();
  // deno-lint-ignore no-explicit-any
  const q = (table: string, up = false): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: table === 'concierge_handoffs' ? (o.handoffs ?? []) : [], error: o.upsertError && table === 'concierge_threads' && up ? { message: 'upsert failed' } : null });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve(o.readError && table === 'concierge_threads' ? { data: null, error: { message: 'boom' } } : { data: table === 'concierge_threads' ? row : null, error: null });
    if (k === 'upsert' || k === 'insert' || k === 'update') return (v: unknown) => { writes.push({ table, v }); if (table === 'concierge_threads') o.order?.push('thread-write'); return q(table, k === 'upsert'); };
    return () => q(table, up);
  } });
  // staff_push_claim_v1: true once per key (the existing dedup), false after
  const rpc = (fn: string, a: { p_key: string }) => { if (fn !== 'staff_push_claim_v1') return Promise.resolve({ data: [], error: null }); o.order?.push('claim'); if (o.hangClaim) return new Promise(() => {}); const fresh = !claims.has(a.p_key); claims.add(a.p_key); return Promise.resolve({ data: fresh, error: null }); };
  return { db: { from: (t: string) => q(t), rpc }, writes, claims };
}
const base = (over: Partial<Row> = {}): Row => ({ psid: '6543210', guest_name: 'Heather Smith', human_until: null, bot_turns: 0, last_risk: null, last_mid: null, booking_flow: null,
  history: [{ role: 'guest', text: 'Available Dec 14 to 16?', at: GUEST_AT }], last_host_at: null, ...over });
async function echo(row: Row, text = 'Upon checking, our next available dates are open.', o: { readError?: boolean; mid?: string; claims?: Set<string>; appId?: string } = {}) {
  const { db, writes } = fakeDb(row, o); const calls: Call[] = [];
  const appId = o.appId ?? 'app-1'; if (appId) Deno.env.set('META_APP_ID', appId); else Deno.env.delete('META_APP_ID'); // our own app id: the echo is a person's, its app_id differs
  try {
    // deno-lint-ignore no-explicit-any
    await handle(db as any, { sender: { id: 'page' }, recipient: { id: row.psid }, message: { mid: o.mid ?? 'm-e', is_echo: true, text, app_id: 263902037430900 } }, 'auto', probeEffects(calls as any, 'Heather', now), now);
  } finally { Deno.env.delete('META_APP_ID'); }
  return { calls, writes };
}
Deno.test('echo: a Page-inbox reply to a waiting guest fires guest_answered with the guest turn in ms, words from the Page inbox, and still holds the bot', async () => {
  const { calls, writes } = await echo(base());
  const a = calls.filter((c) => c.fx === 'alert');
  assertEquals(a.length, 1);
  assertEquals(a[0].detail?.kind, 'guest_answered');
  assertEquals(a[0].detail?.guest_at, Date.parse(GUEST_AT));
  assertEquals(a[0].detail?.source, { page: true });
  assertEquals(a[0].detail?.text, '💬 GUEST\n\n💬 Replied to Heather, 8:05 am\nFrom the Page inbox\n“Upon checking, our next available dates are open.”');
  assert(writes.some((w) => w.table === 'concierge_threads' && (w.v as { human_until?: string }).human_until)); // the hold is unchanged
});
Deno.test('echo: a second Page-inbox reply 60 s after the first fires reply_twice; 10 s fires nothing', async () => {
  const prev = (ms: number) => new Date(now.getTime() - ms).toISOString();
  const two = await echo(base({ last_host_at: prev(60_000) }));
  assertEquals(two.calls.filter((c) => c.fx === 'alert').map((c) => c.detail?.kind), ['reply_twice']);
  const bubble = await echo(base({ last_host_at: prev(10_000) }));
  assertEquals(bubble.calls.filter((c) => c.fx === 'alert').length, 0);
});
Deno.test('echo: a failed read of the thread, a bot-only thread or no guest turn fires nothing and the hold still happens', async () => {
  const failed = await echo(base(), 'Hello', { readError: true });
  assertEquals(failed.calls.filter((c) => c.fx === 'alert').length, 0);
  assert(failed.writes.some((w) => w.table === 'concierge_threads'));
  const none = await echo(base({ history: [{ role: 'bot', text: 'Hi', at: GUEST_AT }] }));
  assertEquals(none.calls.filter((c) => c.fx === 'alert').length, 0);
});
Deno.test('echo: a Meta card echo never fires', async () => {
  const { db } = fakeDb(base({ history: [{ role: 'guest', text: 'x', at: GUEST_AT }, { role: 'bot', text: 'reply', at: '2026-12-04T00:04:00.000Z' }] })); const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'page' }, recipient: { id: '6543210' }, message: { mid: 'm-c', is_echo: true, attachments: [{ type: 'template' }] } }, 'auto', probeEffects(calls as any, null, now), now);
  assertEquals(calls.filter((c) => c.fx === 'alert').length, 0);
});

Deno.test('Telegram card send: the guest is answered -> alert with the staff name, read before the thread is written', async () => {
  const order: string[] = [];
  const handoff = { id: '11111111-1111-4111-8111-111111111111', psid: '6543210', status: 'open', guest_name: 'Heather', guest_text: 'hi', tg_message_id: null, options: [] };
  const row = base();
  // deno-lint-ignore no-explicit-any
  const q = (table: string, op = ''): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: table === 'concierge_handoffs' && op === 'update' ? [{ id: handoff.id }] : table === 'concierge_handoffs' ? [handoff] : [], error: null });
    if (k === 'maybeSingle') return () => Promise.resolve({ data: table === 'concierge_threads' ? row : null, error: null });
    if (k === 'update' || k === 'upsert') return () => { if (table === 'concierge_threads') order.push('write'); return q(table, 'update'); };
    if (k === 'select') return (cols: string) => { if (table === 'concierge_threads' && String(cols).includes('last_host_at')) order.push('read'); return q(table, op); };
    return () => q(table, op);
  } });
  const alerts: unknown[] = [];
  Deno.env.set('META_PAGE_TOKEN', 'x');
  const realFetch = globalThis.fetch; globalThis.fetch = (() => Promise.resolve(new Response('{"message_id":"m"}', { status: 200 }))) as typeof fetch;
  try {
    // deno-lint-ignore no-explicit-any
    await sendHostReply({ from: (t: string) => q(t) } as any, '11111111', 'Open on those dates po.', { id: 1, first_name: 'Lloyd' }, undefined, (a) => { order.push('alert'); alerts.push(a); });
  } finally { globalThis.fetch = realFetch; Deno.env.delete('META_PAGE_TOKEN'); }
  assertEquals(alerts.length, 1);
  const a = alerts[0] as { kind: string; psid: string; guestName: string; text: string; source: { staff: string } };
  assertEquals([a.kind, a.psid, a.text], ['guest_answered', '6543210', 'Open on those dates po.']);
  assertEquals(a.guestName, 'Heather Smith');
  assert(typeof a.source.staff === 'string' && a.source.staff.length > 0);
  assert(order.indexOf('read') >= 0 && order.indexOf('read') < order.indexOf('write'), order.join(','));
});

async function guestTurn(text: string, row: Row, mode = 'auto') {
  const { db } = fakeDb(row); const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: row.psid }, recipient: { id: 'page' }, message: { mid: 'm-' + Math.random(), text } }, mode, probeEffects(calls as any, 'Heather', now), now);
  return calls;
}
Deno.test('handle: Cassy answers a booking message while the flow is still choosing dates, then the card is recorded after her reply (probe: an effect, nothing sent)', async () => {
  const calls = await guestTurn('I want to book', { ...base({ history: [] }), psid: 'probe:card1' });
  const fx = calls.map((c) => c.fx);
  assert(fx.includes('send'), JSON.stringify(calls));
  assertEquals(fx.filter((f) => f === 'card').length, 1, JSON.stringify(calls));
  assert(fx.indexOf('card') > fx.indexOf('send'));
});
Deno.test('handle: no card in suggest mode, when verified as a current guest, or with a person holding the chat', async () => {
  const fresh = { ...base({ history: [] }), psid: 'probe:card2' };
  assertEquals((await guestTurn('I want to book', fresh, 'suggest')).filter((c) => c.fx === 'card').length, 0);
  assertEquals((await guestTurn('I want to book', { ...fresh, verified_until: '2026-12-31' })).filter((c) => c.fx === 'card').length, 0);
  assertEquals((await guestTurn('I want to book', { ...fresh, human_until: '2026-12-05T00:00:00.000Z' })).filter((c) => c.fx === 'card').length, 0);
});
Deno.test('handle: no card once the flow is past choosing dates (it asks how many guests)', async () => {
  const calls = await guestTurn('Dec 14 to 16 please, I want to book', { ...base({ history: [] }), psid: 'probe:card3' });
  assert(calls.some((c) => c.fx === 'send'), JSON.stringify(calls));
  assertEquals(calls.filter((c) => c.fx === 'card').length, 0, JSON.stringify(calls));
});

// ---- fix round (section 7): one alert per echo mid, no alert without META_APP_ID, one Telegram line per waiting guest message, card after the upsert ----
Deno.test('echo s7: the same echo delivered twice (same mid) alerts once; a failed claim means no alert and the hold still happens', async () => {
  const claims = new Set<string>();
  const first = await echo(base(), 'Upon checking, we are open.', { mid: 'm-same', claims });
  const again = await echo(base(), 'Upon checking, we are open.', { mid: 'm-same', claims });
  assertEquals(first.calls.filter((c) => c.fx === 'alert').length, 1);
  assertEquals(again.calls.filter((c) => c.fx === 'alert').length, 0);
  assert(again.writes.some((w) => w.table === 'concierge_threads' && (w.v as { human_until?: string }).human_until)); // the hold is unchanged
  assert(claims.has('reply_echo:m-same'));
  const long = await echo(base(), 'x', { mid: 'm'.repeat(300), claims });
  assertEquals(long.calls.filter((c) => c.fx === 'alert').length, 1);
  assert([...claims].every((k) => k.length <= 200), 'a key over 200 characters is hashed');
});
Deno.test('echo s7: META_APP_ID empty means no alert (our own sends cannot be told from a person), one log line, and the hold still happens', async () => {
  const warn = console.warn; const lines: string[] = []; console.warn = (...a: unknown[]) => { lines.push(a.join(' ')); };
  try {
    const r = await echo(base(), 'Hello', { appId: '' });
    assertEquals(r.calls.filter((c) => c.fx === 'alert').length, 0);
    assert(r.writes.some((w) => w.table === 'concierge_threads' && (w.v as { human_until?: string }).human_until));
  } finally { console.warn = warn; }
  assert(lines.some((l) => l.includes('reply_alert_off_no_meta_app_id')), lines.join('|'));
});
Deno.test('echo s7: two different echoes of one waiting guest message each pass the rule (the Telegram claim then keeps it to one line)', async () => {
  const claims = new Set<string>();
  const a = await echo(base(), 'First bubble, hello.', { mid: 'm-a', claims });
  const b = await echo(base(), 'Second bubble.', { mid: 'm-b', claims });
  assertEquals([a, b].map((r) => r.calls.filter((c) => c.fx === 'alert').length), [1, 1]);
  assertEquals(a.calls.find((c) => c.fx === 'alert')?.detail?.guest_at, b.calls.find((c) => c.fx === 'alert')?.detail?.guest_at);
});
Deno.test('Telegram s7: sendHostReply claims tg:<kind>:<psid>:<guest_at> once; the same waiting guest message sends one OPS line however many replies race', async () => {
  const handoff = { id: '11111111-1111-4111-8111-111111111111', psid: '6543210', status: 'open', guest_name: 'Heather', guest_text: 'hi', tg_message_id: null, options: [] };
  const claims = new Set<string>(); const rpcCalls: string[] = []; const row = base();
  // deno-lint-ignore no-explicit-any
  const q = (table: string, op = ''): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: table === 'concierge_handoffs' && op === 'update' ? [{ id: handoff.id }] : table === 'concierge_handoffs' ? [handoff] : [], error: null });
    if (k === 'maybeSingle') return () => Promise.resolve({ data: table === 'concierge_threads' ? row : null, error: null });
    if (k === 'update' || k === 'upsert') return () => q(table, 'update');
    return () => q(table, op);
  } });
  const rpc = (_fn: string, a: { p_key: string }) => { rpcCalls.push(a.p_key); const fresh = !claims.has(a.p_key); claims.add(a.p_key); return Promise.resolve({ data: fresh, error: null }); };
  const tg: string[] = [];
  Deno.env.set('META_PAGE_TOKEN', 'x'); Deno.env.set('TELEGRAM_BOT_TOKEN', 'tok'); Deno.env.set('TELEGRAM_CHAT_ID', '-100');
  const realFetch = globalThis.fetch;
  globalThis.fetch = ((u: string | URL | Request, init?: RequestInit) => { const url = String(u); if (url.includes('api.telegram.org') && url.includes('sendMessage')) tg.push(String(init?.body)); return Promise.resolve(new Response('{"message_id":"m","ok":true}', { status: 200 })); }) as typeof fetch;
  try {
    // deno-lint-ignore no-explicit-any
    const db: any = { from: (t: string) => q(t), rpc };
    await Promise.all([
      sendHostReply(db, '11111111', 'Open on those dates po.', { id: 1, first_name: 'Lloyd' }),
      sendHostReply(db, '11111111', 'Yes, open po.', { id: 2, first_name: 'Cassy' }),
    ]);
    await new Promise((r) => setTimeout(r, 20)); // the alert is fire and forget
  } finally { globalThis.fetch = realFetch; Deno.env.delete('META_PAGE_TOKEN'); Deno.env.delete('TELEGRAM_BOT_TOKEN'); Deno.env.delete('TELEGRAM_CHAT_ID'); }
  assertEquals(tg.length, 1, tg.join(' || '));
  assert(rpcCalls.includes(`tg:guest_answered:6543210:${Date.parse(GUEST_AT)}`), rpcCalls.join(','));
});

Deno.test('card s7: it is decided before but sent only AFTER the thread upsert (the claim needs the row), once, and never before the reply', async () => {
  const order: string[] = []; const { db } = fakeDb({ ...base({ history: [] }), psid: 'probe:ord1' }, { order }); const calls: Call[] = [];
  const fx = probeEffects(calls as any, 'Heather', now);
  const wrapped = { ...fx, send: (...a: Parameters<typeof fx.send>) => { order.push('send'); return fx.send(...a); }, card: (d: unknown, p: string) => { order.push('card'); return fx.card(d as never, p); } };
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'probe:ord1' }, recipient: { id: 'page' }, message: { mid: 'm-o', text: 'I want to book' } }, 'auto', wrapped, now);
  assert(order.includes('card') && order.includes('thread-write'), order.join(','));
  assert(order.indexOf('send') < order.indexOf('thread-write') && order.indexOf('thread-write') < order.indexOf('card'), order.join(','));
  assertEquals(order.filter((o) => o === 'card').length, 1);
});
Deno.test('card s7: a question that is really about the gate, the pool or a fare gets no card through handle()', async () => {
  const fresh = (n: string) => ({ ...base({ history: [] }), psid: `probe:${n}` });
  for (const t of ['Is the pool open?', 'Can you open the gate?', 'How much is the tricycle fare?'])
    assertEquals((await guestTurn(t, fresh('q' + t.length))).filter((c) => c.fx === 'card').length, 0, t);
});
Deno.test('card s7: the turn after a 28-night request (an open policy_exception handoff, days old) sends nothing through the real claim path', async () => {
  const old = [{ id: 'h28', risk: 'policy_exception', created_at: '2026-11-20T00:00:00Z', status: 'open' }];
  const row = { ...base({ history: [{ role: 'guest', text: 'Can we stay 28 nights from Dec 14?', at: GUEST_AT }, { role: 'bot', text: 'Let me check with the host po.', at: GUEST_AT }] }), psid: '777001' };
  const { db, writes } = fakeDb(row, { handoffs: old }); const calls: Call[] = []; const sent: string[] = [];
  const fx = probeEffects(calls as any, 'Heather', now);
  // the real claim path (handoff gate, then the book_card_at update) on this database; the Messenger send is a stub
  const real = { ...fx, card: (d: never, p: string) => sendCardOnce(d, p, (psid) => { sent.push(psid); return Promise.resolve(true); }, now.toISOString()) };
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: '777001' }, recipient: { id: 'page' }, message: { mid: 'm-28', text: 'How much per night?' } }, 'auto', real, now);
  assertEquals(sent, []);
  assertFalse(writes.some((w) => w.table === 'concierge_threads' && 'book_card_at' in (w.v as object) && (w.v as { book_card_at?: unknown }).book_card_at), 'the marker was not spent');
});
Deno.test('card s7: no thread upsert of the turn carries book_card_at (no writer resets the marker)', async () => {
  const { db, writes } = fakeDb({ ...base({ history: [] }), psid: 'probe:keep1' }); const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'probe:keep1' }, recipient: { id: 'page' }, message: { mid: 'm-k', text: 'I want to book' } }, 'auto', probeEffects(calls as any, 'Heather', now), now);
  const thread = writes.filter((w) => w.table === 'concierge_threads');
  assert(thread.length > 0);
  for (const w of thread) assertFalse('book_card_at' in (w.v as object), JSON.stringify(Object.keys(w.v as object)));
});

// ---- section 8: alert timing and the card after a failed upsert ----
Deno.test('echo s8: the hold upsert runs BEFORE any claim or send, and a hanging claim never delays or loses the hold', async () => {
  const order: string[] = []; const { db } = fakeDb(base(), { order }); const calls: Call[] = [];
  const fx = probeEffects(calls as any, 'Heather', now);
  Deno.env.set('META_APP_ID', 'app-1');
  try {
    // deno-lint-ignore no-explicit-any
    await handle(db as any, { sender: { id: 'page' }, recipient: { id: '6543210' }, message: { mid: 'm-ord', is_echo: true, text: 'Upon checking, we are open.', app_id: 263902037430900 } }, 'auto', { ...fx, alert: (...a: Parameters<typeof fx.alert>) => { order.push('alert'); return fx.alert(...a); } }, now);
  } finally { Deno.env.delete('META_APP_ID'); }
  assert(order.includes('thread-write') && order.includes('claim') && order.includes('alert'), order.join(','));
  assert(order.indexOf('thread-write') < order.indexOf('claim') && order.indexOf('claim') < order.indexOf('alert'), order.join(','));
  // a claim that never answers: the hold is written first, nothing fires, and the call still returns (bounded)
  const hang = fakeDb(base(), { order: [], hangClaim: true }); const hc: Call[] = []; const t0 = Date.now();
  Deno.env.set('META_APP_ID', 'app-1');
  try {
    // deno-lint-ignore no-explicit-any
    await handle(hang.db as any, { sender: { id: 'page' }, recipient: { id: '6543210' }, message: { mid: 'm-hang', is_echo: true, text: 'Hello again', app_id: 263902037430900 } }, 'auto', probeEffects(hc as any, 'Heather', now), now);
  } finally { Deno.env.delete('META_APP_ID'); }
  assert(Date.now() - t0 < 5000);
  assert(hang.writes.some((w) => w.table === 'concierge_threads' && (w.v as { human_until?: string }).human_until));
  assertEquals(hc.filter((c) => c.fx === 'alert').length, 0);
});
Deno.test('echo s8: the alert state rides the same select as human_until, and a failed select falls back to the old human_until select', async () => {
  const selects: string[] = []; const row = base();
  // deno-lint-ignore no-explicit-any
  const q = (table: string, fail: boolean): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: [], error: null });
    if (k === 'maybeSingle') return () => Promise.resolve(fail ? { data: null, error: { message: 'column missing' } } : { data: table === 'concierge_threads' ? row : null, error: null });
    if (k === 'select') return (cols: string) => { if (table === 'concierge_threads') selects.push(String(cols)); return q(table, fail && String(cols).includes('last_host_at')); };
    return () => q(table, fail);
  } });
  const run = async (fail: boolean) => { selects.length = 0; const calls: Call[] = []; Deno.env.set('META_APP_ID', 'app-1');
    // deno-lint-ignore no-explicit-any
    try { await handle({ from: (t: string) => q(t, fail), rpc: () => Promise.resolve({ data: true, error: null }) } as any, { sender: { id: 'page' }, recipient: { id: '6543210' }, message: { mid: 'm-s' + fail, is_echo: true, text: 'Open po.', app_id: 263902037430900 } }, 'auto', probeEffects(calls as any, 'Heather', now), now); } finally { Deno.env.delete('META_APP_ID'); }
    return calls.filter((c) => c.fx === 'alert').length; };
  assertEquals(await run(false), 1); assertEquals(selects, ['human_until, last_host_at, history, guest_name']);
  assertEquals(await run(true), 0); assertEquals(selects, ['human_until, last_host_at, history, guest_name', 'human_until']);
});
Deno.test('card s8: a failed thread upsert means no card (the claim needs the row), with one log line', async () => {
  const { db } = fakeDb({ ...base({ history: [] }), psid: 'probe:upfail' }, { upsertError: true }); const calls: Call[] = [];
  const err = console.error; const lines: string[] = []; console.error = (...a: unknown[]) => { lines.push(a.join(' ')); };
  try {
    // deno-lint-ignore no-explicit-any
    await handle(db as any, { sender: { id: 'probe:upfail' }, recipient: { id: 'page' }, message: { mid: 'm-uf', text: 'I want to book' } }, 'auto', probeEffects(calls as any, 'Heather', now), now);
  } finally { console.error = err; }
  assertEquals(calls.filter((c) => c.fx === 'card').length, 0, JSON.stringify(calls));
  assert(lines.some((l) => l.includes('thread_upsert_failed')), lines.join('|'));
});
Deno.test('card s8 handle: an existing-stay turn earlier this week gives no card through handle() even on a clean booking message', async () => {
  const hist = [{ role: 'guest', text: 'We are staying here, the wifi is slow', at: '2026-12-02T00:00:00.000Z' }, { role: 'bot', text: 'Sorry po, checking.', at: '2026-12-02T00:00:10.000Z' }];
  assertEquals((await guestTurn('I want to book', { ...base({ history: hist }), psid: 'probe:veto1' })).filter((c) => c.fx === 'card').length, 0);
});

Deno.test('card off: the message that gets a card when on gets none through handle() when off', async () => {
  CARD.on = false;
  try {
    const fx = (await guestTurn('I want to book', { ...base({ history: [] }), psid: 'probe:off1' })).map((c) => c.fx);
    assert(fx.includes('send') && !fx.includes('card'), JSON.stringify(fx));
  } finally { CARD.on = true; }
});
Deno.test('button rule: a plain stay question; never with a photo, and never for a guest who already has a booking', () => {
  const link = `Check-in is from 2:00 PM. Which dates?\n\n👉 ${SITE_URL}`;
  assert(cardAsked('How much per night?', QUOTE, [], false, T0)); assertFalse(cardAsked('How much per night?', QUOTE, [], true, T0));
  for (const s of ['What time is our check in tomorrow?', 'We arrive tomorrow, how do we get in?', 'I booked on Airbnb', 'may booking na po kami', 'I have a reservation', 'nakabayad na ko', 'papunta na kami', 'naka book na po kami', 'padulong na mi']) assertFalse(cardAsked(s, link, [], false, T0), s);
});
Deno.test('button handle: "I want to book" sent with a photo gives no button', async () => {
  const { db } = fakeDb({ ...base({ history: [] }), psid: 'probe:pic1' }); const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'probe:pic1' }, recipient: { id: 'page' }, message: { mid: 'm-pic', text: 'I want to book', attachments: [{ type: 'image', payload: { url: 'https://example.test/a.jpg' } }] } }, 'auto', probeEffects(calls as any, 'Heather', now), now);
  assertEquals(calls.filter((c) => c.fx === 'card').length, 0, JSON.stringify(calls));
});

Deno.test('a price question with dates and guests (step offer) gets the button; the steps after the yes do not', () => {
  const gate: CardGate = { mode: 'auto', replySent: true, text: 'Magkano po for 2 guests, February 10 to 12?', asked: true, staying: false, verified: false, hostHeld: false, handoff: false, hostOpen: 0, risk: 'routine', flowStep: 'offer', hasBooking: false, longStay: false };
  assertEquals(cardBlock(gate), null);
  for (const s of ['pax', 'contact', 'confirm', 'await_receipt']) assertEquals(cardBlock({ ...gate, flowStep: s }), 'flow_past_dates', s);
});
Deno.test('button handle: a stay ask with dates and guests goes to step offer and gets one button; the "yes please" after it goes to the details and gets none', async () => {
  // deno-lint-ignore no-explicit-any
  const turn = async (row: Row, text: string) => { const { db, writes } = fakeDb(row); const calls: Call[] = [];
    await handle(db as any, { sender: { id: row.psid }, recipient: { id: 'page' }, message: { mid: 'm-' + text.length, text } }, 'auto', probeEffects(calls as any, 'Heather', now), now);
    const w = writes.filter((x) => x.table === 'concierge_threads').map((x) => x.v as any).find((v) => v.booking_flow);
    return { flow: w?.booking_flow, history: w?.history, cards: calls.filter((c) => c.fx === 'card').length }; };
  const row = { ...base({ history: [] }), psid: 'probe:offer1' };
  const a = await turn(row, 'I want to book Dec 14 to 16 for 2 guests');
  assertEquals([a.flow?.step, a.cards], ['offer', 1]);
  const b = await turn({ ...row, history: a.history, booking_flow: a.flow } as Row, 'yes please');
  assertEquals([b.flow?.step, b.cards], ['contact', 0]);
});
