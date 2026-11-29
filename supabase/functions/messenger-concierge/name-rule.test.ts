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

Deno.test('no full name after the one ask: what they gave is accepted, whatever the reply', () => {
  const one = say(base, 'Ben 09171234567 ben@example.com');
  for (const t of ['Ben lang po', 'yes po', 'wala po akong apelyido', 'ok', '09171234567', 'send ko mamaya', 'Cruz']) {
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
