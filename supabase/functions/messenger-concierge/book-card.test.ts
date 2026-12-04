// deno test --no-lock --node-modules-dir=auto --allow-env --allow-read messenger-concierge/book-card.test.ts
// D-472 contract sections 3-5 on the messenger-concierge side: the booking card (words, body, gates, once per conversation, probe), the chat menu bodies,
// the Page-inbox echo alert and the Telegram card send alert. Frozen clock: `now`. No network: probeEffects and a fake db.
import { assert, assertEquals, assertFalse } from 'jsr:@std/assert@1';
import { CARD_BUTTON, CARD_TEXT, CARD_URL, cardBlock, cardMarkerKey, cardPayload, type CardGate, GET_STARTED_PAYLOAD, MENU_TITLE, MENU_URL, PROFILE_CLEAR_BODY, PROFILE_SET_BODY, sendCardOnce } from './book-card.ts';
import { postbackText } from './priority.ts';

(Deno as unknown as { serve: unknown }).serve = () => ({ finished: Promise.resolve(), shutdown: () => Promise.resolve() });
const { handle, probeEffects, sendHostReply } = await import('./index.ts');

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
    [{ flowStep: 'pax' }, 'flow_past_dates'], [{ flowStep: 'offer' }, 'flow_past_dates'], [{ flowStep: 'contact' }, 'flow_past_dates'], [{ flowStep: 'confirm' }, 'flow_past_dates'], [{ flowStep: 'await_receipt' }, 'flow_past_dates'],
    [{ hasBooking: true }, 'booked'],
    [{ longStay: true }, 'long_stay'],
  ];
  for (const [o, why] of cases) assertEquals(cardBlock({ ...open, ...o }), why, JSON.stringify(o));
});

// ---- once per conversation, durable marker, failure is one log line ----
// deno-lint-ignore no-explicit-any
function markerDb(o: { existing?: boolean; upsertError?: boolean } = {}) {
  const rows = new Set<string>(o.existing ? [cardMarkerKey('777')] : []), ops: string[] = [];
  // deno-lint-ignore no-explicit-any
  const db: any = { from: (t: string) => {
    assertEquals(t, 'app_settings');
    return {
      // deno-lint-ignore no-explicit-any
      upsert: (v: any, opt: any) => {
        ops.push(`upsert ${v.key} ignore=${opt.ignoreDuplicates} on=${opt.onConflict}`);
        return { select: () => {
          if (o.upsertError) return Promise.resolve({ data: null, error: { message: 'denied' } });
          const fresh = !rows.has(v.key); rows.add(v.key);
          return Promise.resolve({ data: fresh ? [{ key: v.key }] : [], error: null });
        } };
      },
      delete: () => ({ eq: (_c: string, k: string) => { ops.push(`delete ${k}`); rows.delete(k); return Promise.resolve({ error: null }); } }),
    };
  } };
  return { db, rows, ops };
}
Deno.test('once: the first call claims the marker and sends; the second sends nothing', async () => {
  const { db, ops } = markerDb(); const sent: string[] = []; const logs: string[] = [];
  const send = (p: string) => { sent.push(p); return Promise.resolve(true); };
  assertEquals(await sendCardOnce(db, '777', send, 'T', (m) => logs.push(m)), 'sent');
  assertEquals(await sendCardOnce(db, '777', send, 'T', (m) => logs.push(m)), 'skipped');
  assertEquals(sent, ['777']);
  assertEquals(ops[0], 'upsert messenger_card:777 ignore=true on=key');
  assertEquals(logs, []);
});
Deno.test('once: a marker that already exists (an earlier conversation turn) sends nothing', async () => {
  const { db } = markerDb({ existing: true }); let n = 0;
  assertEquals(await sendCardOnce(db, '777', () => { n++; return Promise.resolve(true); }, 'T'), 'skipped');
  assertEquals(n, 0);
});
Deno.test('failure: a refused card releases the marker (a later answer may try again) and logs one line', async () => {
  const { db, rows, ops } = markerDb(); const logs: string[] = [];
  assertEquals(await sendCardOnce(db, '777', () => Promise.resolve(false), 'T', (m) => logs.push(m)), 'failed');
  assertFalse(rows.has(cardMarkerKey('777')));
  assertEquals(ops[1], 'delete messenger_card:777');
  assertEquals(logs.length, 1);
});
Deno.test('failure: a marker that cannot be written, or a throwing send, sends nothing / never throws; one log line each', async () => {
  const a = markerDb({ upsertError: true }); const la: string[] = []; let n = 0;
  assertEquals(await sendCardOnce(a.db, '777', () => { n++; return Promise.resolve(true); }, 'T', (m) => la.push(m)), 'failed');
  assertEquals(n, 0); assertEquals(la.length, 1);
  const b = markerDb(); const lb: string[] = [];
  assertEquals(await sendCardOnce(b.db, '777', () => Promise.reject(new Error('net')), 'T', (m) => lb.push(m)), 'failed');
  assertEquals(lb.length, 1);
});

// ---- through the real handle() with probe effects ----
const now = new Date('2026-12-04T00:05:30Z');
const GUEST_AT = '2026-12-04T00:00:00.000Z';
type Call = { fx: string; text?: string; detail?: Record<string, unknown> };
type Row = { psid: string; guest_name: string | null; human_until: string | null; bot_turns: number; history: unknown[]; last_risk: null; last_mid: null; booking_flow: unknown; verified_until?: string; last_host_at?: string | null };
function fakeDb(row: Row, o: { readError?: boolean } = {}) {
  const writes: Array<{ table: string; v: unknown }> = [];
  // deno-lint-ignore no-explicit-any
  const q = (table: string): any => new Proxy({}, { get(_t, k) {
    if (k === 'then') return (res: (x: unknown) => void) => res({ data: [], error: null });
    if (k === 'maybeSingle' || k === 'single') return () => Promise.resolve(o.readError && table === 'concierge_threads' ? { data: null, error: { message: 'boom' } } : { data: table === 'concierge_threads' ? row : null, error: null });
    if (k === 'upsert' || k === 'insert' || k === 'update') return (v: unknown) => { writes.push({ table, v }); return q(table); };
    return () => q(table);
  } });
  return { db: { from: (t: string) => q(t), rpc: () => Promise.resolve({ data: [], error: null }) }, writes };
}
const base = (over: Partial<Row> = {}): Row => ({ psid: '6543210', guest_name: 'Heather Smith', human_until: null, bot_turns: 0, last_risk: null, last_mid: null, booking_flow: null,
  history: [{ role: 'guest', text: 'Available Dec 14 to 16?', at: GUEST_AT }], last_host_at: null, ...over });
async function echo(row: Row, text = 'Upon checking, our next available dates are open.', o: { readError?: boolean } = {}) {
  const { db, writes } = fakeDb(row, o); const calls: Call[] = [];
  // deno-lint-ignore no-explicit-any
  await handle(db as any, { sender: { id: 'page' }, recipient: { id: row.psid }, message: { mid: 'm-e', is_echo: true, text } }, 'auto', probeEffects(calls as any, 'Heather', now), now);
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
