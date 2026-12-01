// deno test --no-lock --node-modules-dir=auto --allow-env --allow-read supabase/functions/guest-messages/
// Staff 3.4.70 controls: v2/v1 fallback, remind, template text, refusals, holds. Hand-computed expectations, no network.
import { assert, assertEquals, assertRejects, assertStringIncludes } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { channelForTemplate, fetchDue, fillPlaceholders, isMissingRpc, needsComplaintCheck, normalizeDue, remindOutcome, templateIdOf, templateSubject, templateText, templateTexts, type Tpl } from './controls.ts';
import { messageCards, type Fields } from './templates.ts';
import { firstMonthDue } from '../_shared/cascade-core/pricing.ts';

const ID = '3f2b8c1e-5a4d-4e6f-9a1b-0c2d3e4f5a6b';
const f: Fields = { guest_name: 'Ben Cruz', checkin_date: '2026-10-20', checkout_date: '2026-10-22', pax: 2, total_amount: 3560, deposit_amount: 3560 };
const tpl = (o: Partial<Tpl> = {}): Tpl => ({ id: ID, title: 'Early check-in', body_airbnb: 'Hi {first_name}, see you on {checkin_date}.', body_messenger: null, stage: 'booked', archived_at: null, ...o });

type R = { data: unknown; error: { code?: string; message?: string } | null };
const rpcOf = (map: Record<string, R>, calls: string[] = []) => (name: string, _a?: Record<string, unknown>) => { calls.push(name); return Promise.resolve(map[name]); };

Deno.test('v2 rows are read with mode, text source and template id', async () => {
  const calls: string[] = [];
  const got = await fetchDue(rpcOf({ due_guest_messages_v2: { data: [
    { booking_id: 'b1', message_key: 'pre_arrival', mode: 'remind', text_source: 'builtin', template_id: null },
    { booking_id: 'b2', message_key: `tpl:${ID}`, mode: 'auto', text_source: 'template', template_id: ID },
  ], error: null } }, calls), '2026-12-01T00:00:00Z');
  assertEquals(got.rpc, 'v2'); assertEquals(calls, ['due_guest_messages_v2']);
  assertEquals(got.rows[0], { booking_id: 'b1', message_key: 'pre_arrival', mode: 'remind', text_source: 'builtin', template_id: null });
  assertEquals(got.rows[1], { booking_id: 'b2', message_key: `tpl:${ID}`, mode: 'auto', text_source: 'template', template_id: ID });
});

Deno.test('missing v2 (PGRST202, or "does not exist") falls back to v1: every row auto + built-in', async () => {
  for (const error of [{ code: 'PGRST202', message: 'Could not find the function' }, { message: 'function public.due_guest_messages_v2(p_now) does not exist' }]) {
    const calls: string[] = [];
    const got = await fetchDue(rpcOf({ due_guest_messages_v2: { data: null, error }, due_guest_messages_v1: { data: [{ booking_id: 'b1', message_key: 'after_departure' }], error: null } }, calls), 'x');
    assertEquals(got.rpc, 'v1'); assertEquals(calls, ['due_guest_messages_v2', 'due_guest_messages_v1']);
    assertEquals(got.rows, [{ booking_id: 'b1', message_key: 'after_departure', mode: 'auto', text_source: 'builtin', template_id: null }]);
  }
});

Deno.test('any other v2 error stops the run (no silent v1 fallback), and a v1 error stops it too', async () => {
  assert(!isMissingRpc({ code: '57014', message: 'canceling statement due to statement timeout' }));
  await assertRejects(() => fetchDue(rpcOf({ due_guest_messages_v2: { data: null, error: { code: '57014', message: 'timeout' } } }), 'x'), Error, 'due_guest_messages_v2: timeout');
  await assertRejects(() => fetchDue(rpcOf({ due_guest_messages_v2: { data: null, error: { code: 'PGRST202' } }, due_guest_messages_v1: { data: null, error: { message: 'boom' } } }), 'x'), Error, 'due_guest_messages_v1: boom');
});

Deno.test('confirmation is always built-in, whatever the row says', () => {
  const d = normalizeDue({ booking_id: 'b', message_key: 'confirmation', mode: 'auto', text_source: 'template', template_id: ID });
  assertEquals([d.text_source, d.template_id, templateIdOf(d)], ['builtin', null, null]);
  // a tpl: key is a template even when text_source is missing; an unknown mode reads as auto
  const t = normalizeDue({ booking_id: 'b', message_key: `tpl:${ID}`, mode: 'weird' });
  assertEquals([t.text_source, t.mode, templateIdOf(t)], ['template', 'auto', ID]);
  assertEquals(templateIdOf(normalizeDue({ booking_id: 'b', message_key: 'tpl:not-a-uuid' })), null);
  // a built-in key the owner gave a template text: the template id comes from the row
  assertEquals(templateIdOf(normalizeDue({ booking_id: 'b', message_key: 'pre_arrival', text_source: 'template', template_id: ID })), ID);
});

Deno.test('placeholders fill from the booking fields (both brace styles, any case)', () => {
  const r = fillPlaceholders('{first_name} / {{Checkin_Date}} / {checkout_date} / {nights} nights / {guests} guests / {total} / {deposit} / {checkin_time}', f);
  assertEquals(r.text, 'Ben / Tue, Oct 20 / Thu, Oct 22 / 2 nights / 2 guests / ₱3,560 / ₱800 / 2:00 PM');
  assertEquals([r.unfilled, r.secret], [[], []]);
});

Deno.test('a placeholder this booking cannot fill is reported, never blanked', () => {
  const r = fillPlaceholders('Pay {total}, call {onground_contact}, wifi {wifi_name}, {made_up}', { ...f, total_amount: null });
  assertEquals(r.unfilled, ['total', 'onground_contact', 'wifi_name', 'made_up']);
  assertStringIncludes(r.text, '{total}');
  assertEquals(fillPlaceholders('{onground_contact}', { ...f, onground_name: 'Kris', onground_phone: '0900' }).text, '0900'); // phone only: the template text names the person
  const h = { ...f, wifi_name: 'FakeNet', wifi_password: 'fake-pass-1' };
  assertEquals(fillPlaceholders('{wifi_name}|{wifi_password}', h).text, 'FakeNet|fake-pass-1');
  assertEquals(fillPlaceholders('{wifi_name}|{wifi_password}', { ...f, wifi_name: '  ', wifi_password: '' }).unfilled, ['wifi_name', 'wifi_password']);
  assertEquals(fillPlaceholders('{address} {maps_link}', f).text, 'Block 47 Lot 39, Bria Homes, Conel Road, Barangay San Isidro, General Santos City https://www.google.com/maps/dir/?api=1&destination=6.1545469,125.1852321&travelmode=driving');
  assertEquals(fillPlaceholders('{guests}', { ...f, pax: null }).unfilled, ['guests']);
});

Deno.test('Messenger text: body_messenger, null follows the Airbnb text, empty means none', () => {
  const same = templateTexts(tpl(), f);
  assertEquals([same.messenger, same.email, same.problem], ['Hi Ben, see you on Tue, Oct 20.', 'Hi Ben, see you on Tue, Oct 20.', null]);
  const own = templateTexts(tpl({ body_messenger: 'Ben, Oct 20!' }), f);
  assertEquals([own.messenger, own.email], ['Ben, Oct 20!', 'Hi Ben, see you on Tue, Oct 20.']);
  const none = templateTexts(tpl({ body_messenger: '' }), f);
  assertEquals([none.messenger, none.email, none.problem], [null, 'Hi Ben, see you on Tue, Oct 20.', null]);
  assertEquals(templateText(none, 'card_only'), 'Hi Ben, see you on Tue, Oct 20.');
});

Deno.test("a Messenger '' falls to e-mail when the guest has an address, else a card", () => {
  const none = templateTexts(tpl({ body_messenger: '' }), f);
  assertEquals(channelForTemplate({ channel: 'messenger', humanAgent: true }, none, true), { channel: 'email', humanAgent: false });
  assertEquals(channelForTemplate({ channel: 'messenger', humanAgent: false }, none, false), { channel: 'card_only', humanAgent: false });
  const ok = templateTexts(tpl(), f);
  assertEquals(channelForTemplate({ channel: 'messenger', humanAgent: true }, ok, false), { channel: 'messenger', humanAgent: true });
  assertEquals(channelForTemplate({ channel: 'email', humanAgent: false }, ok, true).channel, 'email');
  assertEquals(channelForTemplate({ channel: 'email', humanAgent: false }, ok, false).channel, 'card_only');
  assertEquals(channelForTemplate({ channel: 'card_only', humanAgent: false }, ok, true).channel, 'card_only');
  // a Messenger-only template (no Airbnb text) cannot go by e-mail
  const mo = templateTexts(tpl({ body_airbnb: null, body_messenger: 'Hi {first_name}' }), f);
  assertEquals([mo.messenger, mo.email], ['Hi Ben', null]);
  assertEquals(channelForTemplate({ channel: 'email', humanAgent: false }, mo, true).channel, 'card_only');
});

Deno.test('an unfilled placeholder: no guest send, a card, the reason named', () => {
  const x = templateTexts(tpl({ body_airbnb: 'Wifi is {wifi_name}, hi {first_name}' }), f);
  assertEquals(x.problem, '{wifi_name} cannot be filled for this booking');
  assertEquals(x.card, 'Wifi is {wifi_name}, hi Ben');
  for (const c of ['messenger', 'email'] as const) assertEquals(channelForTemplate({ channel: c, humanAgent: false }, x, true).channel, 'card_only');
  // unfilled in the Messenger version only still blocks the whole template
  assert(templateTexts(tpl({ body_messenger: 'Hi {outage_date}' }), f).problem !== null);
});

Deno.test('{door_pin} is never sent, even filled-looking, and the card keeps it literal', () => {
  for (const body of ['PIN {door_pin}', 'PIN {{door_pin}}', 'PIN {DOOR_PIN}']) {
    const x = templateTexts(tpl({ body_airbnb: body }), f);
    assert(x.hasSecret && x.problem?.includes('never sent automatically'), body);
    assertEquals(channelForTemplate({ channel: 'messenger', humanAgent: false }, x, true).channel, 'card_only');
    assertStringIncludes(x.card, body.includes('{{') ? '{{door_pin}}' : body.includes('DOOR') ? '{DOOR_PIN}' : '{door_pin}');
  }
  // present in the Messenger version only
  assert(templateTexts(tpl({ body_messenger: 'PIN {door_pin}' }), f).hasSecret);
});

Deno.test('{wifi_password} fills from House details; with none it is a card with the reason, never blank', () => {
  const h = { ...f, wifi_name: 'FakeNet', wifi_password: 'fake-pass-1' };
  const ok = templateTexts(tpl({ body_airbnb: 'Wi-Fi {wifi_name} / {wifi_password}' }), h);
  assertEquals([ok.problem, ok.hasSecret, ok.card], [null, false, 'Wi-Fi FakeNet / fake-pass-1']);
  assertEquals(channelForTemplate({ channel: 'messenger', humanAgent: false }, ok, true).channel, 'messenger');
  const none = templateTexts(tpl({ body_airbnb: 'Wi-Fi {wifi_password}' }), f);
  assertEquals(none.problem, '{wifi_password} cannot be filled for this booking');
  assertEquals(channelForTemplate({ channel: 'messenger', humanAgent: false }, none, true).channel, 'card_only');
});

Deno.test('F2 a text holding {wifi_password} or {door_pin} is show-only for the Ops card; a plain text is not', () => {
  const h = { ...f, wifi_name: 'FakeNet', wifi_password: 'fake-pass-1' };
  assertEquals(templateTexts(tpl({ body_airbnb: 'Wi-Fi {wifi_password}' }), h).showOnly, true);
  assertEquals(templateTexts(tpl({ body_airbnb: 'Hi', body_messenger: 'Pass {{WIFI_PASSWORD}}' }), h).showOnly, true);
  assertEquals(templateTexts(tpl({ body_airbnb: 'PIN {door_pin}' }), h).showOnly, true);
  assertEquals(templateTexts(tpl({ body_airbnb: 'Wi-Fi {wifi_name}' }), h).showOnly, false);
  assertEquals(templateTexts(null, h).showOnly, false);
});

Deno.test('an archived template is not sendable but its text still reaches the card; a missing one says so', () => {
  const a = templateTexts(tpl({ archived_at: '2026-11-30T00:00:00Z' }), f);
  assertEquals(a.problem, 'the template is archived');
  assertEquals(a.card, 'Hi Ben, see you on Tue, Oct 20.');
  assertEquals(channelForTemplate({ channel: 'email', humanAgent: false }, a, true).channel, 'card_only');
  const m = templateTexts(null, f);
  assertEquals([m.problem, m.card, m.messenger, m.email], ['the template was not found', '', null, null]);
  assertEquals(templateTexts(tpl({ body_airbnb: ' ', body_messenger: null }), f).problem, 'the template has no text');
});

Deno.test('the complaint hold covers after_departure and every checked_out template, nothing else', () => {
  const co = templateTexts(tpl({ stage: 'checked_out' }), f), booked = templateTexts(tpl({ stage: 'booked' }), f), nostage = templateTexts(tpl({ stage: null }), f);
  assert(needsComplaintCheck('after_departure', null));
  assert(needsComplaintCheck(`tpl:${ID}`, co));
  assert(needsComplaintCheck('checkout_reminder', co)); // a built-in key carrying a checked_out template
  assert(!needsComplaintCheck(`tpl:${ID}`, booked));
  assert(!needsComplaintCheck(`tpl:${ID}`, nostage));
  assert(!needsComplaintCheck('pre_arrival', null));
});

Deno.test('e-mail subject: the template title for tpl: keys, SUBJECT for built-ins', () => {
  const x = templateTexts(tpl({ title: 'Early check-in' }), f);
  assertEquals(templateSubject(`tpl:${ID}`, x, ''), 'Early check-in');
  assertEquals(templateSubject('pre_arrival', x, 'Your arrival at Cascade Hideaway'), 'Your arrival at Cascade Hideaway');
});

Deno.test('a reminder card says "Reminder: please send this", carries the text, and offers it by hand', () => {
  const x = templateTexts(tpl(), f);
  assertEquals(remindOutcome(x), '🔔 Reminder: please send this to the guest');
  assertEquals(remindOutcome(templateTexts(tpl({ archived_at: 'x' }), f)), '🔔 Reminder: please send this to the guest (the template is archived)');
  const c = messageCards({ key: `tpl:${ID}`, ref: 'DIR-3F2B8C1E', name: 'Ben Cruz', checkin: f.checkin_date, checkout: f.checkout_date, outcome: remindOutcome(x),
    status: 'skipped', hold: false, text: x.card, label: 'Template "Early check-in"' });
  assertStringIncludes(c.ops, 'Reminder: please send this');
  assertStringIncludes(c.ops, 'Template "Early check-in" for Ben Cruz');
  assertStringIncludes(c.ops, '📨 ⤵\nHi Ben, see you on Tue, Oct 20.');
  assertStringIncludes(c.ops, 'Do: send it by hand');
  assert(!c.ops.includes(`tpl:${ID}`)); // the header names it a template, not by uuid
  assertEquals(c.finance, null);
});

Deno.test('built-in cards keep their format (label from LABEL, key in the header)', () => {
  const c = messageCards({ key: 'checkout_reminder', ref: 'DIR-X', name: 'Ben', checkin: f.checkin_date, checkout: f.checkout_date, outcome: '✅ sent on Messenger', status: 'sent', hold: false, text: 'hello' });
  assertStringIncludes(c.ops, 'Message 5.1 (check-out reminder) for Ben');
  assertStringIncludes(c.ops, 'checkout_reminder DIR-X');
});

// Source-level wiring checks, in the style of templates.test.ts (index.ts is an HTTP handler, not importable).
const src = Deno.readTextFileSync(new URL('./index.ts', import.meta.url)).replace(/\r\n/g, '\n');
Deno.test('index.ts: asks v2 through fetchDue, never calls v1 directly, logs which RPC was used', () => {
  assertStringIncludes(src, 'fetchDue(');
  assert(!src.includes("rpc('due_guest_messages_v1'"));
  assertStringIncludes(src, "event: 'guest_messages_due_rpc'");
  assertStringIncludes(src, "mode: d.mode, text_source: d.text_source"); // ?dry=1 prints both
});
Deno.test('index.ts: a reminder is a card_only skipped row with detail reminder and has no hold or send path', () => {
  assertStringIncludes(src, "const remind = d.mode === 'remind'");
  assertStringIncludes(src, "plan = remind || hold ? { channel: 'card_only'");
  assertStringIncludes(src, "detail: remind ? 'reminder'");
  assertStringIncludes(src, 'const hostHolds = !remind &&');
});

// Audit sender-r1 fixes (orchestrator, 2026-12-01). Hand-computed values.
Deno.test('S-R1-1 {balance}: ₱0 only when paid in full; zero deposit, new long stay or unknown total stay unfilled', () => {
  const bal = (o: Partial<Fields>) => fillPlaceholders('{balance}', { ...f, ...o });
  assertEquals(bal({}).text, '₱0'); // total 3560, deposit 3560: proven paid
  assertEquals(bal({ deposit_amount: 0 }).unfilled, ['balance']); // nothing paid: the whole stay is owed, never ₱0
  assertEquals(bal({ checkout_date: '2026-11-18', total_amount: 40000, deposit_amount: firstMonthDue(40000, 29) }).unfilled, ['balance']); // 29-night new long stay: first 28 nights paid (input from the pricing rule)
  assertEquals(bal({ total_amount: 40000, deposit_amount: 30000 }).text, '₱10,000'); // part payment under the old rule: total minus paid
  assertEquals(bal({ total_amount: null as unknown as number }).unfilled, ['balance']);
});
Deno.test('S-R1-2 the template title is the subject: filled, and an unfilled or secret slot there blocks the guest send', () => {
  const ok = templateTexts(tpl({ title: 'Welcome {first_name}' }), f);
  assertEquals(ok.title, 'Welcome Ben'); assertEquals(ok.problem, null);
  assertEquals(templateSubject(`tpl:${ID}`, ok, ''), 'Welcome Ben');
  const bad = templateTexts(tpl({ title: 'Wi-Fi {wifi_name}' }), f);
  assertEquals(bad.problem, '{wifi_name} cannot be filled for this booking');
  assertEquals(channelForTemplate({ channel: 'email', humanAgent: false }, bad, true).channel, 'card_only');
  assert(templateTexts(tpl({ title: 'PIN {door_pin}' }), f).hasSecret);
});
Deno.test('S-R1-3 a reminder card warns about an open complaint', () => {
  assertEquals(remindOutcome(null, true), '🔔 Reminder: please send this to the guest (open complaint: write personally instead)');
  assertEquals(remindOutcome(null), '🔔 Reminder: please send this to the guest');
  assertStringIncludes(Deno.readTextFileSync(new URL('./index.ts', import.meta.url)), 'remindOutcome(tx, remindComplaint)');
});
