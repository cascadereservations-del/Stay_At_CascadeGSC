// Owner rule 2026-11-29: the complete name is the booking's name and Cassy always asks for it. All names here are invented.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import * as B from './booking.ts';
import * as P from './persona.ts';
import { lintReply, STAY_PAY_CAP, toneRules } from './voice.ts';

const now = new Date('2026-09-18T02:00:00Z');
const base: B.Flow = { step: 'contact', checkin: '2026-11-17', checkout: '2026-11-19', pax: 2, lang: 'en', started_at: now.toISOString(), updated_at: now.toISOString() };
const say = (f: B.Flow, ...turns: string[]) => turns.reduce((s, t) => B.answer(s.flow, t, now), { flow: f, reply: null, action: 'ask' } as B.Step);
const FULL = /full name, first and last/i;
const LANGS = ['en', 'tl', 'bis'] as const;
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
  assertEquals(say({ ...base, name: 'Ben' }, 'my full name is Ben Cruz').flow.name, 'Ben Cruz');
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

Deno.test('a self-statement, or a reply that is only the name, replaces the partial', () => {
  for (const [had, t, want] of [
    ['Ben', 'Ben Cruz', 'Ben Cruz'], ['Ben', 'Benjamin Cruz po', 'Benjamin Cruz'], ['Ben', 'Ben Cruz 09171234567', 'Ben Cruz'], ['Ben', 'Name: Ben Cruz', 'Ben Cruz'],
    ['Ben', 'my full name is Roberto Cruz', 'Roberto Cruz'], ['Ben', 'My name is Ben Cruz and my number is 09171234567', 'Ben Cruz'], ['Ben', 'I am Ben Cruz', 'Ben Cruz'], ['Ben', "I'm Ben Cruz po", 'Ben Cruz'],
    ['Ben', 'ako po si Ben Cruz', 'Ben Cruz'], ['Ben', 'ang pangalan ko po ay Ben Cruz', 'Ben Cruz'], ['Juan D.', 'Juan Reyes', 'Juan Reyes'], ['Ma. Elizabeth', 'Ma. Elizabeth Reyes', 'Ma. Elizabeth Reyes'],
  ]) assertEquals(say({ ...base, name: had }, t).flow.name, want, `${had} + ${t}`);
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
    assert(/full name, first and last/i.test(line) && !line.includes('?') && !/updat|will |we'll|change|add it/i.test(line), line);
    assertEquals([...lintReply(sent, '', { cap: STAY_PAY_CAP }), ...toneRules(sent, lang)], [], `${tone}/${lang} ${sent.length}`);
    const g = { ...f, name: 'Ben Cruz' };
    assertEquals(B.submitMessage(g, 'Ben', now), B.stayPayMessage(g, 'Ben', now));
  }
});

Deno.test('after the request is sent a name message changes nothing on the booking', () => {
  const s = say(held('Ben', 'en'), 'Ben Cruz');
  assertEquals([s.action, s.flow.name, s.flow.step], ['passthrough', 'Ben', 'await_receipt']);
});

Deno.test('both submit paths send the message with the line (the live submit and the probe)', () => {
  const src = Deno.readTextFileSync(new URL('./index.ts', import.meta.url));
  assertEquals([(src.match(/reply: submitMessage\(/g) ?? []).length, /reply: stayPayMessage\(/.test(src)], [2, false]);
});

// index.ts serves on import; the test only needs handle().
(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, probeEffects } = await import('./index.ts');

Deno.test('through handle(): a first name only submits on the details turn and the card ends on the full-name line', async () => {
  const row = { psid: 'probe:n1', guest_name: 'Ben', human_until: null, bot_turns: 1, last_risk: null, last_mid: null, history: [], booking_flow: { ...base, name: 'Ben', phone: '09171234567', updated_at: now.toISOString() } };
  // deno-lint-ignore no-explicit-any
  const q = (table: string): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: [], error: null });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve({ data: table === 'concierge_threads' ? row : null, error: null });
    return () => q(table);
  } });
  const calls: Array<{ fx: string; text?: string }> = [];
  // deno-lint-ignore no-explicit-any
  await handle({ from: q } as any, { sender: { id: 'probe:n1' }, recipient: { id: 'page' }, message: { mid: 'm-n1', text: 'ben@example.com' } }, 'auto', probeEffects(calls as any, 'Ben', now), now);
  assertEquals(calls.map((c) => c.fx), ['submit', 'send', 'qr', 'send']);
  assert(calls[1].text!.includes(`\n${P.fullNameAfter('en')}`), calls[1].text);
});
