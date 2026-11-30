import { assertEquals } from 'jsr:@std/assert@1';
import { closerKind, lineKind, replyNeed, type InTurn } from './reply-need.ts';

const T = (...xs: Array<[('guest' | 'host'), string]>): InTurn[] => xs.map(([from, text], i) => ({ id: `t${i}`, from, text, at: new Date(Date.UTC(2026, 10, 30, 1, i)).toISOString() }));
const g = (...texts: string[]) => T(...texts.map((x) => ['guest', x] as ['guest', string]));

Deno.test('real production phrases', () => {
  const none = (t: string) => replyNeed(g(t));
  assertEquals(none('Okay wait po'), { need: 'none', reason: 'will_write_again', open: [] });
  assertEquals(none('welcome te, ya ❤️').need, 'ack');
  assertEquals(none('Thank you! We made it 🙏').need, 'ack'); // decision 10
  assertEquals(none('Thank you so much po 🙏🥰 balik po kami').need, 'ack');
  assertEquals(none('do you have reservation fee or none?'), { need: 'reply', reason: 'question', open: ['t0'] });
});

Deno.test('three bubbles are one request, all three open', () => {
  const r = replyNeed(g('10 nights po sana', 'Nov 29', 'Gaano kalayo ito sa malls po?'));
  assertEquals(r, { need: 'reply', reason: 'question', open: ['t0', 't1', 't2'] });
});

Deno.test('IDs promised plus a photo is a reply (attachment)', () => {
  const r = replyNeed(g('Will send you our IDs shortly', '[photo]'));
  assertEquals(r.need, 'reply');
  assertEquals(r.reason, 'attachment');
  assertEquals(r.open, ['t0', 't1']);
});

Deno.test('attachment markers: photo, voice, file and the old [attachment] need a look; a sticker does not', () => {
  for (const m of ['[photo]', '[voice]', '[file]', '[attachment]']) assertEquals(replyNeed(g(m)).need, 'reply', m);
  assertEquals(replyNeed(g('[sticker]')), { need: 'ack', reason: 'sticker', open: [] });
});

Deno.test('emoji-only is an ack', () => {
  for (const e of ['🙏', '👍🏻', '❤️❤️', ':)', '<3']) assertEquals(replyNeed(g(e)).need, 'ack', e);
});

Deno.test('thanks words incl. Bisaya and short forms', () => {
  for (const t of ['daghang salamat', 'Daghang salamat po!', 'salamat kaayo', 'thx', 'tnx', 'thank u', 'thanks', 'ok po salamat, ingat', 'sige po, salamat', 'noted'])
    assertEquals(replyNeed(g(t)).need, 'ack', t);
});

Deno.test('thanks that also asks or sends stays a reply', () => {
  for (const t of ['thanks, is there parking?', 'thank you for the info, how about Oct 3?', 'thank you, will send IDs', 'thanks! can we check in early'])
    assertEquals(replyNeed(g(t)).need, 'reply', t);
});

Deno.test('wait / sige / later: the guest will write again', () => {
  for (const t of ['wait po', 'sige', 'later po', 'mamaya po', 'ok wait lang po'])
    assertEquals(replyNeed(g(t)), { need: 'none', reason: 'will_write_again', open: [] }, t);
});

Deno.test('every line of a multi-line run is tested on its own', () => {
  assertEquals(replyNeed(g('thanks po\n🙏\nsalamat')).need, 'ack');
  const r = replyNeed(g('thanks po\nwhat time is check-in?'));
  assertEquals(r.need, 'reply');
  assertEquals(r.open, ['t0']);
  assertEquals(replyNeed(g('ok\nwait po')).reason, 'will_write_again');
  assertEquals(replyNeed(g('wait po\nokay pala, may tanong ako')).need, 'reply');
});

Deno.test('host last = none; an earlier guest question stays answered', () => {
  assertEquals(replyNeed(T(['guest', 'is it available?'], ['host', 'yes po'])), { need: 'none', reason: 'host_last', open: [] });
  assertEquals(replyNeed([]).need, 'none');
});

Deno.test('lastHostAt newer than the last guest turn (a Page-inbox reply writes no turn)', () => {
  const t = g('available po ba Nov 29?');
  assertEquals(replyNeed(t, { lastHostAt: new Date(Date.UTC(2026, 10, 30, 2)).toISOString() }).reason, 'host_last');
  assertEquals(replyNeed(t, { lastHostAt: new Date(Date.UTC(2026, 10, 30, 0)).toISOString() }).need, 'reply'); // an older host line changes nothing
  assertEquals(replyNeed(t, { lastHostAt: 'garbage' }).need, 'reply'); // unknown is not "answered"
  assertEquals(replyNeed(t, { lastHostAt: null }).need, 'reply');
});

Deno.test('an open hand-off outranks host-last and thanks; risk decides urgent', () => {
  const hostLast = T(['guest', 'where is the key?'], ['host', 'one moment po (bot hand-off line)']);
  assertEquals(replyNeed(hostLast, { openHandoffs: 1 }).reason, 'open_handoff');
  assertEquals(replyNeed(hostLast, { openHandoffs: 1 }).need, 'reply');
  assertEquals(replyNeed(g('thank you'), { openHandoffs: 2 }), { need: 'reply', reason: 'open_handoff', open: ['t0'] });
  const urgent = replyNeed(g('may sunog dito, emergency'), { openHandoffs: 1 });
  assertEquals(urgent.need, 'urgent');
  assertEquals(urgent.reason, 'open_handoff');
});

Deno.test('a risky message is urgent with reason risk', () => {
  const r = replyNeed(g('i want a refund, this is a complaint'));
  assertEquals(r.need, 'urgent');
  assertEquals(r.reason, 'risk');
});

Deno.test('closerKind keeps the concierge behaviour: thanks vs closer, emoji / wait / sticker are not closers', () => {
  assertEquals(closerKind('Thanks and God bless'), 'thanks');
  assertEquals(closerKind('ok'), 'closer');
  assertEquals(closerKind('welcome te, ya'), 'closer');
  assertEquals(closerKind('thanks, is there parking?'), null);
  assertEquals(closerKind('🙏'), null);
  assertEquals(closerKind('wait po'), null);
  assertEquals(lineKind('[sticker]'), 'sticker');
});

Deno.test('fix2: thanks that carries a problem is never an ack (the five probe lines)', () => {
  for (const t of ['thanks, wala pang tubig', 'salamat, nawala ang kuryente', 'Thank you! We made it, nasira yung lock', 'thank you, the aircon is not working', 'thanks we arrived but the door wont open']) {
    assertEquals(lineKind(t), 'text', t);
    const r = replyNeed(g(t));
    assertEquals(r.need === 'ack' || r.need === 'none', false, t);
  }
});

Deno.test('fix2: "Thank you! We made it" with an emoji stays an ack; the courtesy allowlist', () => {
  assertEquals(replyNeed(g('Thank you! We made it 🙏')).need, 'ack');
  for (const t of ['thanks, ingat po', 'salamat po, god bless', 'thank you, safe na kami', 'thank you, balik po kami']) assertEquals(replyNeed(g(t)).need, 'ack', t);
});

Deno.test('fix2: an ack or a wait line with a risk word goes urgent / reply (classify runs on those paths)', () => {
  const r = replyNeed(g('thanks, emergency may sunog dito'));
  assertEquals(r.need === 'ack' || r.need === 'none', false);
});

Deno.test('fix2: closerKind is strict only; a bare sige is a closer again', () => {
  assertEquals(closerKind('sige'), 'closer');
  assertEquals(closerKind('sige po'), 'closer');
  assertEquals(closerKind('thanks, wala pang tubig'), null);
  assertEquals(closerKind('Thank you! We made it'), null);
  assertEquals(closerKind('thank you 🙏'), null); // as before: an emoji is no strict closer
  assertEquals(closerKind('salamat po'), 'thanks');
  assertEquals(closerKind('ok po'), 'closer');
});

Deno.test('fix2: a host reply with no turn (last_host_at) answers the earlier guest turns; a later thanks is an ack', () => {
  const at = (m: number) => new Date(Date.UTC(2026, 10, 30, 2, m)).toISOString();
  const turns: InTurn[] = [{ id: 'a', from: 'guest', text: 'What time is check-in?', at: at(0) }, { id: 'b', from: 'guest', text: 'salamat po', at: at(10) }];
  assertEquals(replyNeed(turns, { lastHostAt: at(5) }), { need: 'ack', reason: 'thanks', open: [] });
  assertEquals(replyNeed(turns, { lastHostAt: at(15) }).reason, 'host_last');
  assertEquals(replyNeed(turns).need, 'reply'); // without the column the question is still open
  const later: InTurn[] = [...turns, { id: 'c', from: 'guest', text: 'and is there parking?', at: at(12) }];
  assertEquals(replyNeed(later, { lastHostAt: at(5) }).open, ['c']);
});
