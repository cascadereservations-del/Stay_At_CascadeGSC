// Owner rule 2026-11-29: the complete name is the booking's name and Cassy always asks for it. All names here are invented.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import * as B from './booking.ts';
import * as P from './persona.ts';
import { lintReply, STAY_PAY_CAP, toneRules } from './voice.ts';

const now = new Date('2026-09-18T02:00:00Z');
const base: B.Flow = { step: 'contact', checkin: '2026-11-17', checkout: '2026-11-19', pax: 2, lang: 'en', started_at: now.toISOString(), updated_at: now.toISOString() };
const say = (f: B.Flow, ...turns: string[]) => turns.reduce((s, t) => B.answer(s.flow, t, now), { flow: f, reply: null, action: 'ask' } as B.Step);
const FULL = /"Full name: first and last"/;
const LANGS = ['en', 'tl', 'bis'] as const;
const FULL_OR_NAME = /full name/i;
const complete = (n: string | null | undefined) => B.isCompleteName(n);

Deno.test('isCompleteName: a first and a last name', () => {
  for (const n of ['Ben Cruz', 'Ma. Elizabeth Reyes', 'Maria dela Cruz', 'Maria De La Cruz', 'Juan D. Reyes', 'Anna Uy', 'Cruz, Ben', 'Ben Cruz Jr.', 'BEN CRUZ'])
    assertEquals(complete(n), true, n);
  for (const n of ['Ben', 'Juan D.', 'Ma. Elizabeth', 'Ma Elizabeth', 'Dela Cruz', 'Juan dela', 'Ben Jr.', 'Mr. Ben', 'Ben C', 'Messenger guest', 'Airbnb Guest', 'Ben Here', 'Got It', '', null, undefined])
    assertEquals(complete(n), false, String(n));
});

Deno.test('a first name only: the next ask also asks for the full name, once', () => {
  const one = say(base, 'Ben');
  assertEquals([one.action, one.flow.name], ['ask', 'Ben']);
  assert(FULL.test(one.reply!) && /mobile number/.test(one.reply!), one.reply!);
  const again = say(one.flow, 'ok'); // a retry does not repeat it
  assert(/mobile number/.test(again.reply!) && !FULL.test(again.reply!), again.reply!);
  assert(!FULL.test(B.prompt(one.flow, 'Ben', true, now)), 'follow-up under a model answer');
  const two = say(one.flow, '09171234567');
  assert(/email address/.test(two.reply!) && !FULL.test(two.reply!), two.reply!);
  assertEquals(say(two.flow, 'ben@example.com').action, 'submit');
});

Deno.test('a first name with the phone: the e-mail ask carries the full-name ask; a stored flow without the mark gets it once', () => {
  const one = say(base, 'Ben 09171234567');
  assert(FULL.test(one.reply!) && /email address/.test(one.reply!), one.reply!);
  const old = say({ ...base, name: 'Ben' }, 'ok');
  assert(FULL.test(old.reply!), old.reply!);
  assert(!FULL.test(say(old.flow, 'ok').reply!));
  const dated = say({ ...base, name: 'Ben' }, 'Nov 20 to 22 na lang');
  assert(FULL.test(dated.reply!) && !FULL.test(say(dated.flow, 'ok').reply!), dated.reply!);
});

Deno.test('a complete name: no extra full-name ask', () => {
  const one = say(base, 'Ben Cruz');
  assert(/mobile number/.test(one.reply!) && !FULL.test(one.reply!), one.reply!);
});

Deno.test('all details with a first name only submit on that same message, as before the name rule', () => {
  for (const t of ['Ben 09171234567 ben@example.com', 'Ben, ben@example.com, 09171234567']) {
    const s = say(base, t);
    assertEquals([s.action, s.flow.step, s.flow.name, s.flow.pay_full, s.reply], ['submit', 'confirm', 'Ben', true, null], t);
  }
  const last = say(base, 'Ben', '09171234567', 'ben@example.com');
  assertEquals([last.action, last.flow.name], ['submit', 'Ben']);
});

Deno.test('a partial or chatter never replaces a complete name; chatter never replaces a partial one', () => {
  for (const t of ['Ben', 'Juan D.', 'wait lang po', 'got it']) assertEquals(say({ ...base, name: 'Ben Cruz' }, t).flow.name, 'Ben Cruz', t);
  for (const t of ['got it', 'send ko mamaya', 'Ben here']) assertEquals(say({ ...base, name: 'Ben' }, t).flow.name, 'Ben', t);
  assertEquals(say({ ...base, name: 'Ben' }, 'full name: Ben Cruz').flow.name, 'Ben Cruz');
});

Deno.test('phone, e-mail and "yes po" are never names', () => {
  for (const t of ['09171234567', 'ben@example.com', 'yes po', 'my number is 09171234567']) assertEquals(say(base, t).flow.name, undefined, t);
});

Deno.test('the name asks say full name and pass the gate in three registers', () => {
  for (const lang of LANGS) {
    for (const m of [B.nextAsk({ ...base, lang }), B.nextAsk({ ...base, lang, name: 'Ben' }), B.nextAsk({ ...base, lang, name: 'Ben', phone: '09171234567' })]) {
      assert(/full name/i.test(m) && (m.match(/\?/g) ?? []).length <= 1, `${lang}: ${m}`);
      assertEquals([...lintReply(m), ...toneRules(m, lang)], [], `${lang}: ${m}`);
    }
  }
});

// Audit 2026-11-29: ordinary chat never replaces a stored partial name.
const CHATTER = ['ok thanks so much', 'thank you very much', 'good evening po', 'hold on please', 'let me check with my husband', 'how about parking', 'nasa trabaho pa ako'];
const CHATTER_TL_BIS = ['ok salamat kaayo', 'maraming salamat po', 'magandang gabi po', 'maayong gabii', 'teka lang po', 'kadiyot lang sa', 'itatanong ko muna sa asawa ko', 'pangutan-on sa nako akong bana', 'paano po ang parking', 'naa moy parking', 'naa pa ko sa trabaho'];
const CHATTER_MORE = ['I am at work', "I'm interested in booking", 'my name is on the booking already', 'my name is not Ben Cruz', 'Maria Santos', 'ang pangalan ko sa gcash iba'];

Deno.test('chatter never replaces a stored partial name', () => {
  for (const t of [...CHATTER, ...CHATTER_TL_BIS, ...CHATTER_MORE]) assertEquals(say({ ...base, name: 'Ben' }, t).flow.name, 'Ben', t);
  for (const t of CHATTER) assertEquals(say({ ...base, name: 'Juan D.' }, t).flow.name, 'Juan D.', t);
});

// Audit of fea6609 (2026-11-29): words after a labelled name became part of a write-once name. A replacement is now one
// whole line, "Full name: <stored first name> <one surname>", and nothing else on that line.
const LABELLED: Array<[string, string, string?]> = [
  ['Full name: Ben Cruz', 'Ben Cruz'], ['full name: Ben Cruz po', 'Ben Cruz'], ['Full Name: Ben Dela Cruz', 'Ben Dela Cruz'], ['full name: Ben de los Santos Jr', 'Ben De Los Santos Jr'],
  ['Full name: Ben Cruz\n09171234567', 'Ben Cruz'], ['Hi po\n  my full name: Ben Cruz.  \nsalamat', 'Ben Cruz'], ['full name ko: Ben Cruz opo.', 'Ben Cruz'], ['full name nako po\uff1a Ben Cruz', 'Ben Cruz'],
  ['tibuok ngalan nako: Ben Cruz', 'Ben Cruz'], ['full name: Ben Cruz, Jr.', 'Ben Cruz Jr'], ['full name: Ben Cruz III', 'Ben Cruz III'], ['full name: Ben Cruz iv', 'Ben Cruz iv'],
  ['full name: BEN GO', 'Ben Go'], ["full name: Ben O'Shea", "Ben O'shea"],
  ['full name: Juan Reyes', 'Juan Reyes', 'Juan D.'], ['full name: Ma. Elizabeth Reyes', 'Ma. Elizabeth Reyes', 'Ma. Elizabeth'],
];
const AFTER = ['haha', 'mam', 'tnx', 'kuya', 'rin', 'din', 'naman', 'ra', 'daghang', 'God bless', 'sir', 'salamat', 'diay', 'later', 'Cell 09171234567', 'Phone 09171234567', 'Age 30', 'x2', 'CP', '09171234567', 'ben@example.com', '(husband)', '!', '\u{1F60A}'];
const UNLABELLED = [
  ...AFTER.map((w) => `Full name: Ben Cruz ${w}`),
  'Ben Cruz', 'Ben Cruz po', 'Ben po ito', 'Ben Cruz sir', 'Ben to po', 'Ben otw po', 'Ben outside', 'Ben husband ko', 'Ben 3pm', 'Ben Block 47', 'Ben Lagao', 'Ben bdo', 'Ben thx', 'Ben Ana Cruz',
  'Ben will pay tonight', 'I am Ben still waiting', 'ako si Ben', 'my name is Ben nga pala', 'full name po?', 'my full name is Ben po ito', 'I am Ben Cruz', "I'm Ben Cruz po", 'ako po si Ben Cruz',
  'my name is Ben Cruz', 'Name: Ben Cruz', 'ang pangalan ko po ay Ben Cruz', 'Benjamin Cruz', 'full name: Benjamin Cruz', 'full name: Roberto Cruz', 'full name: Cruz, Ben', 'full name: Ben, Cruz',
  'full name Ben Cruz', 'my full name is Ben Cruz', 'full name ko po ay Ben Cruz', 'full name nako kay Ben Cruz', 'full name= Ben Cruz', 'Full name:\nBen Cruz', 'ito po full name: Ben Cruz', 'akong full name: Ben Cruz',
  'Full name: first and last', '"Full name: Ben Cruz"', 'Full name: Ben Last', 'Full name: Ben lastname', 'full name: Ben Surname', 'full name: Ben', 'full name: Ben po', 'full name: Ben thank you',
  'full name: Ben Cruz, thank you', 'full name: Ben Cruz. I will pay later', 'full name: Ben Cruz po sir', 'full name: Ben Cruz po po', 'full name: Ben D. Cruz', 'full name: Ben Santos Cruz', 'full name: Ben San',
  'full name: Ben dela', 'full name: Ben Cruz Jr Sr', 'full name: Ben Jr', 'full name: Ben Cruz, Ana', "full name: Ben Cruz's", "full name: Ben's wife", 'full name: Ben and', 'full name: Ben ug', 'full name: Ben ok',
  'full name: Ben later', 'full name: Ben sir', 'full name: Ben & Ana', 'full name: Ben at Ana', 'my full name is not Ben Cruz', 'full name\nben@example.com', 'full name later',
];

Deno.test('one labelled line with the stored first name and one surname replaces the partial; nothing else does', () => {
  for (const [t, want, had = 'Ben'] of LABELLED) assertEquals(say({ ...base, name: had }, t).flow.name, want, `${had} + ${t}`);
  for (const t of UNLABELLED) assertEquals(say({ ...base, name: 'Ben' }, t).flow.name, 'Ben', t);
  assertEquals(say({ ...base, name: 'Ma. Elizabeth' }, 'full name: Ma. Teresa Cruz').flow.name, 'Ma. Elizabeth');
  for (const [t] of LABELLED) assertEquals(say({ ...base, name: 'Ben Reyes' }, t).flow.name, 'Ben Reyes', t);
});

Deno.test('first capture: a full-name label without ":", is, ay or kay is no name', () => {
  for (const t of ['full name ba kailangan', 'full name para saan', 'full name pa jud', 'full name ng nagbayad: Ben Santos', 'full name ng asawa ko Ben Santos', 'full name Ben Cruz', 'full name nako Ben Cruz', 'buong pangalan ko Ben Cruz', 'complete name ng kasama ko Ben Santos', 'full name= Ben Cruz']) {
    assertEquals(say(base, t).flow.name, undefined, t);
    const all = say(base, `${t}\n09171234567 ben@example.com`);
    assertEquals([all.flow.name, all.action], [undefined, 'ask'], t);
  }
});

// Expected actions are what base 0d4d27c returns for the same stored flow and text (differential run, 2026-11-29).
Deno.test('chat, declines and cancels at the details step end as they did before the name rule', () => {
  const cases: Array<[string, string]> = [
    ['Haha', 'ask'], ['ok', 'ask'], ['hindi na po, Ben lang', 'ask'], ['Ben lang po', 'ask'], ['yes po', 'ask'], ['no', 'ask'], ['wait lang', 'ask'],
    ['is there parking?', 'passthrough'], ['cancel po', 'cancelled'],
  ];
  for (const [t, want] of cases) {
    const s = say({ ...base, name: 'Ben' }, t);
    assertEquals([s.action, s.flow.name], [want, 'Ben'], t);
  }
});

const held = (name: string, lang: 'en' | 'tl' | 'bis'): B.Flow => ({ ...base, lang, step: 'await_receipt', name, phone: '09171234567', email: 'ben@example.com', ref: 'DIR-1', deposit: 3382, total: 3382, hold: true, hold_expires_at: '2026-09-19T02:00:00Z' });

Deno.test('a partial name at submit: one extra line on the payment message; a complete name gets the message unchanged', () => {
  for (const lang of LANGS) for (const tone of ['brisk', 'warm', 'gentle'] as const) {
    const f = { ...held('Ben', lang), tone };
    const card = B.stayPayMessage(f, 'Ben', now), line = P.fullNameAfter(lang);
    const sent = B.submitMessage(f, 'Ben', now), noLeaf = (t: string) => t.replace(/ 🌿$/u, '');
    assertEquals(noLeaf(sent), `${noLeaf(card)}\n${line}`); // the card's words unchanged, one line added
    assertEquals(noLeaf(sent) !== sent, noLeaf(card) !== card);
    assert(FULL.test(line) && line.length <= 90 && !line.includes('?') && !/updat|will |we'll|change|add it/i.test(line), line);
    assertEquals([...lintReply(sent, '', { cap: STAY_PAY_CAP }), ...toneRules(sent, lang)], [], `${tone}/${lang} ${sent.length}`);
    const g = { ...f, name: 'Ben Cruz' };
    assertEquals(B.submitMessage(g, 'Ben', now), B.stayPayMessage(g, 'Ben', now));
  }
});

// ---- Fix round after the audit of 7e786ad ----

Deno.test('first capture: a label or self-statement is stripped, in three languages', () => {
  for (const t of [
    'full name: Ben Cruz', 'my full name is Ben Cruz', 'Full name ko po ay Ben Cruz', 'Full Name:\nBen Cruz', 'my complete name is Ben Cruz',
    'Buong pangalan: Ben Cruz', 'ang buong pangalan ko po ay Ben Cruz', 'pangalan ko po ay Ben Cruz',
    'akong full name kay Ben Cruz', 'ang akong tibuok ngalan kay Ben Cruz', 'full name nako kay Ben Cruz',
  ]) {
    assertEquals(say(base, t).flow.name, 'Ben Cruz', t);
    const all = say(base, `${t}, 09171234567, ben@example.com`);
    assertEquals([all.action, all.flow.name], ['submit', 'Ben Cruz'], t);
  }
  assertEquals(say(base, 'full name: Ben').flow.name, 'Ben');
});

Deno.test('first capture: a label with no name is no name, and the name is still asked', () => {
  for (const t of ['full name', 'full name po', 'Full name:', 'my full name is', 'buong pangalan ko po', 'akong full name', 'full name later', 'my full name is not Ben Cruz', 'full name ko is on my ID', 'full name: full name']) {
    const s = say(base, t);
    assertEquals(s.flow.name, undefined, t);
    const all = say(base, `${t}\n09171234567 ben@example.com`);
    if (!all.flow.name) assert(all.action === 'ask' && FULL_OR_NAME.test(all.reply!), `${t}: ${all.action} ${all.reply}`);
  }
});

Deno.test('a possessive clause never replaces a partial name; an apostrophe inside a surname still does', () => {
  for (const t of ["I'm Ben's wife, Ana Cruz", 'I’m Ben’s wife, Ana Cruz', "Ben's wife Ana Cruz", "my name is Ben's friend Ana", "I am Ben's mom"]) {
    assertEquals(say({ ...base, name: 'Ben' }, t).flow.name, 'Ben', t);
    assertEquals(say(held('Ben', 'en'), t).flow.name, 'Ben', t);
  }
  assertEquals(say({ ...base, name: 'Ben' }, "full name: Ben O'Shea").flow.name, "Ben O'shea");
});

const sent = (name: string, lang: 'en' | 'tl' | 'bis' = 'en'): B.Flow => ({ ...held(name, lang), step: 'receipt_sent' });
const lateStep = (f: B.Flow, t: string) => f.step === 'receipt_sent' ? B.nameAfterReceipt(f, t, now, 'Ben') : B.answer(f, t, now, 'Ben');

Deno.test('after the request is sent, the same allow rule turns a full name into a correction', () => {
  for (const f of [held('Ben', 'en'), sent('Ben')]) for (const [t, want] of LABELLED.filter((l) => !l[2])) {
    const s = lateStep(f, t);
    assertEquals([s.action, s.flow.name, s.flow.step], ['correct', want, f.step], t);
    assert(s.reply!.includes(`👤 ${want}`), s.reply!);
  }
  assert(!lateStep(sent('Ben'), 'full name: Ben Cruz').reply!.includes('⏳'), 'no payment-waiting line after the receipt');
  for (const lang of LANGS) for (const f of [held('Ben', lang), sent('Ben', lang)]) {
    const m = lateStep(f, 'full name: Ben Cruz').reply!;
    assertEquals(lintReply(m, 'Ben Cruz'), [], m);
  }
});

Deno.test('after the request is sent, chatter, questions and a complete stored name behave as before', () => {
  for (const f of [held('Ben', 'en'), sent('Ben')]) for (const t of [...CHATTER, ...CHATTER_TL_BIS, ...CHATTER_MORE, ...UNLABELLED, 'ok', 'Ben', 'full name: Ben Cruz?', 'is it ok if my name is Ben Cruz?', 'sent na po']) {
    const s = lateStep(f, t);
    assert(s.flow.name === 'Ben' && (s.action !== 'correct' || /@|\d{11}/.test(t)), `${f.step} ${t}: ${s.action} ${s.flow.name}`);
  }
  for (const f of [held('Ben Cruz', 'en'), sent('Ben Cruz')]) for (const t of ['Ben Reyes', 'my full name is Roberto Cruz', 'Ben']) {
    const s = lateStep(f, t);
    assertEquals([s.flow.name, s.action], ['Ben Cruz', 'passthrough'], t);
  }
});

Deno.test('both submit paths send the message with the line (the live submit and the probe)', () => {
  const src = Deno.readTextFileSync(new URL('./index.ts', import.meta.url));
  assertEquals([(src.match(/reply: submitMessage\(/g) ?? []).length, /reply: stayPayMessage\(/.test(src)], [2, false]);
});

// index.ts serves on import; the test only needs handle().
(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, probeEffects } = await import('./index.ts');

type Call = { fx: string; text?: string; detail?: unknown };
/** One guest turn through the real handle(). `rowTaken` false: the amend finds no pending request. */
async function turn(bf: B.Flow, text: string, rowTaken = true) {
  const row = { psid: 'probe:n1', guest_name: 'Ben', human_until: null, bot_turns: 1, last_risk: null, last_mid: null, history: [], booking_flow: { ...bf, updated_at: now.toISOString() } };
  // deno-lint-ignore no-explicit-any
  const writes: any[] = [];
  // deno-lint-ignore no-explicit-any
  const q = (table: string): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: [], error: null });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve({ data: table === 'concierge_threads' ? row : null, error: null });
    // deno-lint-ignore no-explicit-any
    if (k === 'upsert' || k === 'insert' || k === 'update') return (v: any) => { writes.push({ table, op: k, v }); return q(table); };
    return () => q(table);
  } });
  const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  const fx = probeEffects(calls as any, 'Ben', now);
  const taken = fx.amend;
  if (!rowTaken) fx.amend = async (...a) => { await taken(...a); return false; };
  // deno-lint-ignore no-explicit-any
  await handle({ from: q } as any, { sender: { id: 'probe:n1' }, recipient: { id: 'page' }, message: { mid: 'm-' + Math.random(), text } }, 'auto', fx, now);
  return { calls, flow: writes.find((w) => w.table === 'concierge_threads' && w.op === 'upsert')?.v.booking_flow as B.Flow, said: calls.filter((c) => c.fx === 'send').map((c) => c.text).join('\n\n') };
}
const amends = (calls: Call[]) => calls.filter((c) => c.fx === 'amend').map((c) => c.detail);
const booked = (name: string, step: 'await_receipt' | 'receipt_sent' = 'await_receipt'): B.Flow => ({ ...held(name, 'en'), step, booking_id: 'b1', receipt_token: 't', receipt_expires_at: '2026-09-19T02:00:00Z' });

Deno.test('through handle(): a first name only submits on the details turn and the card ends on the full-name line', async () => {
  const { calls } = await turn({ ...base, name: 'Ben', phone: '09171234567' }, 'ben@example.com');
  assertEquals(calls.map((c) => c.fx), ['submit', 'send', 'qr', 'send']);
  assert(calls[1].text!.includes(`\n${P.fullNameAfter('en')}`), calls[1].text);
});

Deno.test('through handle(): a full name after the request is saved by a name-only amend, before and after the receipt', async () => {
  for (const step of ['await_receipt', 'receipt_sent'] as const) {
    const r = await turn(booked('Ben', step), 'Full name: Ben Cruz');
    assertEquals(amends(r.calls), [{ booking: 'b1', guest_name: 'Ben Cruz' }], step);
    assertEquals([r.flow.name, r.flow.step], ['Ben Cruz', step]);
    assert(r.said.includes('👤 Ben Cruz'), r.said);
    assertEquals(r.calls.map((c) => c.fx).filter((x) => x !== 'inbox'), ['amend', 'send'], step);
  }
  const both = await turn(booked('Ben'), 'Full name: Ben Cruz\n09998887777');
  assertEquals(amends(both.calls), [{ booking: 'b1', pax: 2, guest_phone: '09998887777', guest_email: 'ben@example.com', guest_name: 'Ben Cruz' }]);
});

Deno.test('through handle(): with no pending request the reply claims no save and the flow keeps the old name', async () => {
  for (const step of ['await_receipt', 'receipt_sent'] as const) {
    const r = await turn(booked('Ben', step), 'Full name: Ben Cruz', false);
    assertEquals(amends(r.calls).length, 1);
    assertEquals(r.flow.name, 'Ben', step);
    assert(!/Ben Cruz|👤/.test(r.said), r.said);
  }
  const both = await turn(booked('Ben'), 'Full name: Ben Cruz\n09998887777', false);
  assertEquals(both.flow.name, 'Ben');
  assert(both.said.includes('👤 Ben') && !both.said.includes('Ben Cruz'), both.said);
});

Deno.test('through handle(): "ok", a complete stored name and a contact-only correction write no name', async () => {
  for (const [f, t] of [[booked('Ben'), 'ok'], [booked('Ben Cruz'), 'Full name: Ben Reyes'], [booked('Ben'), 'Ben po ito'], [booked('Ben', 'receipt_sent'), 'Ben Cruz'], [booked('Ben'), 'my name is Ben Cruz'], [booked('Ben', 'receipt_sent'), 'ok'], [booked('Ben', 'receipt_sent'), '09998887777']] as const)
    assertEquals(amends((await turn(f, t)).calls), [], t);
  assertEquals(amends((await turn(booked('Ben'), '09998887777')).calls), [{ booking: 'b1', pax: 2, guest_phone: '09998887777', guest_email: 'ben@example.com' }]);
});

Deno.test('a sentence that opens with the stored first name is chatter, not a surname, before and after the request is sent', () => {
  const said = ['Ben will pay tonight', 'Ben will send later', 'Ben just sent', 'Ben paid already', 'Ben check in late', "I am Ben still waiting", 'Ben magbabayad mamaya', 'Ben nagbayad kanina', 'Ben mobayad unya', 'Ben mubayad ugma', 'Ben arriving tomorrow'];
  for (const t of said) {
    for (const f of [held('Ben', 'en'), sent('Ben')]) {
      const s = lateStep(f, t);
      assert(s.flow.name === 'Ben' && s.action !== 'correct', `${f.step} ${t}: ${s.action} ${s.flow.name}`);
    }
    assertEquals(say({ ...base, name: 'Ben' }, t).flow.name, 'Ben', t);
  }
  for (const [had, t] of [['Ben', 'full name: Ben Go'], ['Ben', 'full name: Ben So'], ['Ben', 'full name: Ben dela Cruz'], ['Will', 'full name: Will Cruz']]) assert(say({ ...base, name: had }, t).flow.name !== had, t);
});
