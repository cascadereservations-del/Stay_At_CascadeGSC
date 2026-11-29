// Owner rule 2026-11-29: the complete name is the booking's name and Cassy always asks for it. All names here are invented.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import * as B from './booking.ts';
import * as P from './persona.ts';
import { lintReply, toneRules } from './voice.ts';

const now = new Date('2026-09-18T02:00:00Z');
const base: B.Flow = { step: 'contact', checkin: '2026-11-17', checkout: '2026-11-19', pax: 2, lang: 'en', started_at: now.toISOString(), updated_at: now.toISOString() };
const say = (f: B.Flow, ...turns: string[]) => turns.reduce((s, t) => B.answer(s.flow, t, now), { flow: f, reply: null, action: 'ask' } as B.Step);
const FULL = /full name, first and last/i;
const complete = (n: string | null | undefined) => B.isCompleteName(n);

Deno.test('isCompleteName: a first and a last name', () => {
  for (const n of ['Ben Cruz', 'Ma. Elizabeth Reyes', 'Maria dela Cruz', 'Maria De La Cruz', 'Juan D. Reyes', 'Anna Uy', 'Cruz, Ben', 'Ben Cruz Jr.', 'BEN CRUZ'])
    assertEquals(complete(n), true, n);
  for (const n of ['Ben', 'Juan D.', 'Ma. Elizabeth', 'Ma Elizabeth', 'Dela Cruz', 'Juan dela', 'Ben Jr.', 'Mr. Ben', 'Ben C', 'Messenger guest', 'Airbnb Guest', 'Ben Here', 'Got It', '', null, undefined])
    assertEquals(complete(n), false, String(n));
});

Deno.test('a first name is kept, the full name is asked once, and a later full name replaces it', () => {
  const one = say(base, 'Ben');
  assertEquals(one.flow.name, 'Ben');
  assert(FULL.test(one.reply!), one.reply!);
  const two = say(one.flow, 'Ben Cruz');
  assertEquals(two.flow.name, 'Ben Cruz');
  assert(/mobile number/.test(two.reply!) && !FULL.test(two.reply!), two.reply!);
});

Deno.test('all three with a first name only: one full-name ask, then the full name submits', () => {
  const one = say(base, 'Ben 09171234567 ben@example.com');
  assertEquals([one.action, one.flow.name], ['ask', 'Ben']);
  assert(FULL.test(one.reply!), one.reply!);
  const two = say(one.flow, 'Benjamin Cruz po'); // a different first name, answering the ask
  assertEquals([two.action, two.flow.name], ['submit', 'Benjamin Cruz']);
});

Deno.test('no full name after the one ask: a yes or "that is all" accepts what they gave', () => {
  const one = say(base, 'Ben 09171234567 ben@example.com');
  for (const t of ['Ben lang po', 'yun lang', 'yes po', 'wala po akong apelyido', 'wala na po', 'Ben only', 'same', 'Ben', 'my name is Ben', 'sige po']) {
    const two = say(one.flow, t);
    assertEquals([two.action, two.flow.name], ['submit', 'Ben'], t);
  }
});
Deno.test('never asked twice: after a first name the next asks are the phone and the e-mail', () => {
  let s = say(base, 'Ben');
  s = say(s.flow, 'Ben lang po');
  assert(/mobile number/.test(s.reply!), s.reply!);
  s = say(s.flow, '09171234567');
  assert(/email address/.test(s.reply!), s.reply!);
  s = say(s.flow, 'ben@example.com');
  assertEquals([s.action, s.flow.name], ['submit', 'Ben']);
});

Deno.test('a partial or chatter never replaces a complete name; chatter never replaces a partial one', () => {
  for (const t of ['Ben', 'Juan D.', 'wait lang po', 'got it']) assertEquals(say({ ...base, name: 'Ben Cruz' }, t).flow.name, 'Ben Cruz', t);
  for (const t of ['got it', 'send ko mamaya', 'Ben here']) assertEquals(say({ ...base, name: 'Ben' }, t).flow.name, 'Ben', t);
  assertEquals(say({ ...base, name: 'Ben' }, 'my full name is Ben Cruz').flow.name, 'Ben Cruz');
});

Deno.test('phone, e-mail and "yes po" are never names', () => {
  for (const t of ['09171234567', 'ben@example.com', 'yes po', 'my number is 09171234567']) assertEquals(say(base, t).flow.name, undefined, t);
});

Deno.test('a question while the full name is pending: the follow-up is not empty and does not ask the name again', () => {
  const one = say(base, 'Ben 09171234567 ben@example.com');
  const q = say(one.flow, 'is there parking?');
  assertEquals(q.action, 'passthrough');
  const follow = B.prompt(q.flow, 'Ben', true, now);
  assert(follow.length > 0 && !/name/i.test(follow), follow);
});

Deno.test('the name asks say full name and pass the gate in three registers', () => {
  for (const lang of ['en', 'tl', 'bis'] as const) {
    for (const m of [B.nextAsk({ ...base, lang }), B.nextAsk({ ...base, lang, name: 'Ben' })]) {
      assert(/full name/i.test(m), `${lang}: ${m}`);
      assertEquals([...lintReply(m), ...toneRules(m, lang)], [], `${lang}: ${m}`);
    }
    const ready = P.nextDetail('ready', 'Ben', lang);
    assertEquals([...lintReply(ready), ...toneRules(ready, lang)], [], `${lang}: ${ready}`);
  }
});

// Audit 2026-11-29: ordinary chat never replaces a stored partial name, and never opens a hold.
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

const waiting = () => say(base, 'Ben 09171234567 ben@example.com').flow;
const thenYes = (s: B.Step, t: string) => {
  const next = say(s.flow, 'yes po');
  assertEquals([next.action, next.flow.name], ['submit', 'Ben'], `after ${t}`);
};

Deno.test('while the full name is pending, chatter goes to the model; the next clear answer still sends the request', () => {
  for (const t of [...CHATTER, ...CHATTER_TL_BIS, ...CHATTER_MORE, 'I will send it later', 'ok', 'send ko mamaya', 'wait lang', 'magkano parking']) {
    const two = say(waiting(), t);
    assertEquals([two.action, two.flow.name, two.flow.step], ['passthrough', 'Ben', 'contact'], t);
    const follow = B.prompt(two.flow, 'Ben', true, now);
    assert(follow.length > 0 && !/name/i.test(follow), follow);
    thenYes(two, t);
  }
});

Deno.test('while the full name is pending, a decline cancels and opens no hold', () => {
  for (const t of ['ayaw na lang', 'next time na lang', 'di na po', 'dili na lang', 'ayaw ko na', 'hindi na po', 'no', 'not now', 'later', 'wag na lang po', 'wala pa'])
    assertEquals(say(waiting(), t).action, 'cancelled', t);
});

Deno.test('while the full name is pending, a corrected number or e-mail is kept and the request waits for a clear answer', () => {
  const two = say(waiting(), '09998887777');
  assertEquals([two.action, two.flow.phone], ['ask', '09998887777']);
  assert(!/name/i.test(two.reply!), two.reply!);
  thenYes(two, 'a new number');
});

Deno.test('a surname alone completes a single first name while the full name is pending', () => {
  for (const [t, want] of [['Cruz', 'Ben Cruz'], ['Cruz po', 'Ben Cruz'], ['dela Cruz', 'Ben dela Cruz'], ['Dela Cruz', 'Ben Dela Cruz'], ['CRUZ', 'Ben Cruz']]) {
    const two = say(waiting(), t);
    assertEquals([two.action, two.flow.name], ['submit', want], t);
  }
});

Deno.test('a single chatter word is never taken as a surname', () => {
  for (const t of ['cruz', 'Ok', 'Thanks', 'Hello', 'Noted', 'Wait', 'Teka', 'Sandali', 'Parking', 'Magkano', 'Salamat', 'Great', 'Goodnight', 'Later po', 'Dela', 'Gabii']) {
    const two = say(waiting(), t);
    assert(two.flow.name === 'Ben' && !(two.action === 'submit' && !B.isChatYes(t)), `${t}: ${two.action} ${two.flow.name}`);
  }
});
