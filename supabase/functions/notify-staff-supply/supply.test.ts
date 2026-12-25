// deno test --node-modules-dir=none --allow-env --allow-read notify-staff-supply/supply.test.ts
// s136: the lock-screen words, the grouping, the audience per kind, the order of events, the stamps, the caller check and the exact table/RPC names.
// Frozen clock: no Date.now() anywhere.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { bodyFor, claimKey, CORS_H, eventAudience, eventMessage, groupRows, handle, namesText, parseBody, type ReminderRow, runSupply, type Stamp, type Sub, type SupplyDeps } from './supply.ts';
import { BASE_COLS, type DbLike, makeDeps, S137_COLS } from './deps.ts';
import type { PushResult } from '../_shared/C_webpush.ts';

const NOW = Date.UTC(2026, 11, 16, 2, 0, 0); // 10:00 Manila
const P = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
const id = (n: number) => `e1360000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const subs: Sub[] = [
  { id: 's1', endpoint: 'https://fcm.googleapis.com/fcm/send/a', p256dh: 'p', auth: 'a' },
  { id: 's2', endpoint: 'https://fcm.googleapis.com/fcm/send/b', p256dh: 'p', auth: 'a' },
];
const ok: PushResult = { ok: true, status: 201, gone: false, transient: false };
const row = (n: number, kind: ReminderRow['kind'], item: number | null, o: Partial<ReminderRow> = {}): ReminderRow => ({
  id: id(n), property_id: P, item_id: item == null ? null : id(100 + item), kind, ref: 'r1',
  created_at: new Date(NOW - 1000 + n).toISOString(), push_due_at: new Date(NOW - 1000).toISOString(), pushed_at: null, ...o,
});
const NAMES: Record<string, string> = { [id(101)]: 'Toilet paper', [id(102)]: 'Drinking water', [id(103)]: 'Soap', [id(104)]: 'Coffee', [id(105)]: 'Tea' };

function fake(rows: ReminderRow[], o: Partial<SupplyDeps> & { results?: PushResult[] } = {}) {
  const calls: string[] = [], sent: Array<{ id: string; m: unknown }> = [], stamps: Array<{ ids: string[]; s: Stamp }> = [], results = [...(o.results ?? [])];
  const deps: SupplyDeps = {
    nowMs: () => NOW,
    reminders: async () => { calls.push('reminders'); return rows; },
    itemNames: async (ids) => Object.fromEntries(ids.filter((i) => NAMES[i]).map((i) => [i, NAMES[i]])),
    shoppingNames: async () => ({ [id(900)]: 'Dish sponge' }),
    recipients: async () => { calls.push('admins'); return subs; },
    noticeRecipients: async (p) => { calls.push(`everyone:${p}`); return subs; },
    roleRecipients: async (p, roles, to, skip) => { calls.push(`roles:${p}|${roles.join(',')}|${to}|${skip}`); return subs; },
    claim: async (k) => { calls.push(`claim:${k}`); return true; },
    stamp: async (ids, s) => { stamps.push({ ids, s }); return true; },
    deleteSub: async (i) => { calls.push(`delete:${i}`); },
    touchSub: async (i) => { calls.push(`touch:${i}`); },
    push: async (s, m) => { sent.push({ id: s.id, m }); return results.shift() ?? ok; },
    log: () => {},
    ...o,
  };
  return { deps, calls, sent, stamps };
}

Deno.test('names: up to three, then "and N more"; control characters and long names are cleaned', () => {
  assertEquals(namesText(['A']), 'A');
  assertEquals(namesText(['A', 'B', 'C']), 'A, B, C');
  assertEquals(namesText(['A', 'B', 'C', 'D', 'E']), 'A, B, C and 2 more');
  assertEquals(namesText(['Line\nbreak']), 'Line break');
  assertEquals(namesText(['x'.repeat(60)]).length, 40);
});

Deno.test('the lock-screen words per kind match the contract', () => {
  assertEquals(bodyFor('staff', ['Toilet paper', 'Drinking water'], 2), 'Running low: Toilet paper, Drinking water');
  assertEquals(bodyFor('critical_out', ['Drinking water'], 1), 'Drinking water is out');
  assertEquals(bodyFor('critical_out', ['Drinking water', 'Gas'], 2), 'Drinking water, Gas are out');
  assertEquals(bodyFor('arrival', ['Soap'], 1), 'Guests arrive tomorrow. Low: Soap');
  assertEquals(bodyFor('daily_low', ['Soap', 'Tea'], 2), 'Newly low: Soap, Tea');
  assertEquals(bodyFor('sunday_count', ['A', 'B', 'C'], 3), '3 items need a count this week');
  assertEquals(bodyFor('sunday_count', ['A'], 1), '1 item needs a count this week');
  assertEquals(bodyFor('proposed_stale', ['Dish sponge'], 1), 'Still to buy: Dish sponge');
  assertEquals(bodyFor('staff', [], 2), 'Running low: 2 items'); // names unreadable: a count, never a blank
});

Deno.test('body: reminder_ids only, 1 to 100 uuids, duplicates collapse, the reason never echoes input', () => {
  assertEquals(parseBody({ reminder_ids: [id(1), id(1).toUpperCase(), id(2)] }), { ok: true, ids: [id(1), id(2)] });
  for (const b of [null, [], 'x', {}, { reminder_ids: [] }, { reminder_ids: ['nope'] }, { reminder_ids: Array.from({ length: 101 }, (_, i) => id(i)) }]) {
    const r = parseBody(b);
    assert(!r.ok);
  }
  assertEquals(parseBody({ reminder_ids: ["'; drop"] }), { ok: false, reason: 'bad_reminder_ids' });
});

Deno.test('grouping: one push per property and kind; staff and arrival split by ref', () => {
  const g = groupRows([row(1, 'staff', 1), row(2, 'staff', 2), row(3, 'staff', 3, { ref: 'r2' }), row(4, 'daily_low', 1, { ref: 'a' }), row(5, 'daily_low', 2, { ref: 'b' }),
    row(6, 'arrival', 1, { ref: 's1' }), row(7, 'arrival', 1, { ref: 's2' }), row(8, 'proposed_stale', null, { ref: id(900) }), row(9, 'proposed_stale', 2, { ref: id(901) })]);
  assertEquals(g.map((x) => x.map((r) => r.id.slice(-1))), [['1', '2'], ['3'], ['4', '5'], ['6'], ['7'], ['8', '9']]);
});

Deno.test('a staff reminder: owners/admins, one claim per row, one push for all items, exact payload, stamped sent', async () => {
  const f = fake([row(1, 'staff', 1), row(2, 'staff', 2)]);
  const out = await runSupply([id(1), id(2)], f.deps);
  assertEquals(f.calls, ['reminders', 'admins', `claim:supply:${id(1)}`, `claim:supply:${id(2)}`, 'touch:s1', 'touch:s2']);
  assertEquals(f.sent.length, 2);
  assertEquals(f.sent[0].m, { title: 'Cascade', body: 'Running low: Toilet paper, Drinking water', url: './#stock', tag: 'supply' });
  assertEquals(Object.keys(f.sent[0].m as object), ['title', 'body', 'url', 'tag']);
  assertEquals(f.stamps, [{ ids: [id(1), id(2)], s: { pushed_at: new Date(NOW).toISOString(), push_status: 'sent' } }]);
  assertEquals(out, { ok: true, rows: 2, not_due: 0, already_pushed: 0, no_s137_columns: 0, groups: [{ kind: 'staff', rows: 2, status: 'sent', sent: 2, gone: 0, failed: 0, subscriptions: 2 }] });
});

Deno.test('audience: critical_out, arrival and sunday_count go to everyone of the property; daily_low and proposed_stale to owners/admins', async () => {
  for (const [kind, who] of [['critical_out', `everyone:${P}`], ['arrival', `everyone:${P}`], ['sunday_count', `everyone:${P}`], ['daily_low', 'admins'], ['proposed_stale', 'admins']] as const) {
    const f = fake([row(1, kind, 1)]);
    await runSupply([id(1)], f.deps);
    assertEquals(f.calls[1], who, kind);
  }
});

Deno.test('one recipients read per audience per request', async () => {
  const f = fake([row(1, 'daily_low', 1), row(2, 'proposed_stale', null, { ref: id(900) }), row(3, 'critical_out', 2), row(4, 'sunday_count', 3)]);
  await runSupply([id(1), id(2), id(3), id(4)], f.deps);
  assertEquals(f.calls.filter((c) => c === 'admins' || c.startsWith('everyone')), ['admins', `everyone:${P}`]);
  assertEquals(f.sent.map((s) => (s.m as { body: string }).body).filter((_, i) => i % 2 === 0),
    ['Newly low: Toilet paper', 'Still to buy: Dish sponge', 'Drinking water is out', '1 item needs a count this week']);
});

Deno.test('the note and staff names never reach the lock screen', async () => {
  const r = { ...row(1, 'staff', 1), note: 'Call Marta at 0917', sent_by: id(55) } as unknown as ReminderRow;
  const f = fake([r]);
  await runSupply([id(1)], f.deps);
  const text = JSON.stringify(f.sent);
  assert(!text.includes('Marta') && !text.includes('0917'));
});

Deno.test('rows already pushed are left alone; not-due rows go back to push_status null for the 07:00 job', async () => {
  const f = fake([row(1, 'staff', 1, { pushed_at: new Date(NOW - 5000).toISOString() }), row(2, 'staff', 2, { push_due_at: new Date(NOW + 3_600_000).toISOString() })]);
  const out = await runSupply([id(1), id(2)], f.deps);
  assertEquals(f.sent.length, 0);
  assertEquals(f.stamps, [{ ids: [id(2)], s: { pushed_at: null, push_status: null } }]);
  assertEquals(out.skipped, 'not_due');
  assertEquals([out.already_pushed, out.not_due], [1, 1]);
});

Deno.test('a second ask: rows already claimed are dropped from the push and stamped already_sent', async () => {
  const f = fake([row(1, 'staff', 1), row(2, 'staff', 2)], { claim: async (k) => k.endsWith(id(2)) });
  await runSupply([id(1), id(2)], f.deps);
  assertEquals((f.sent[0].m as { body: string }).body, 'Running low: Drinking water');
  assertEquals(f.stamps[0], { ids: [id(1)], s: { pushed_at: null, push_status: 'already_sent' } });
  const g = fake([row(1, 'staff', 1)], { claim: async () => false });
  const out = await runSupply([id(1)], g.deps);
  assertEquals(g.sent.length, 0);
  assertEquals(out.groups[0].status, 'already_sent');
});

Deno.test('no phone listening: nothing is claimed, stamped no_recipients', async () => {
  const f = fake([row(1, 'staff', 1)], { recipients: async () => [] });
  await runSupply([id(1)], f.deps);
  assert(!f.calls.some((c) => c.startsWith('claim')));
  assertEquals(f.stamps, [{ ids: [id(1)], s: { pushed_at: null, push_status: 'no_recipients' } }]);
});

Deno.test('VAPID secrets missing: no recipients read, stamped push_not_configured', async () => {
  const f = fake([row(1, 'staff', 1)], { push: null });
  const out = await runSupply([id(1)], f.deps);
  assertEquals(out.skipped, 'push_not_configured');
  assertEquals(f.calls, ['reminders']);
  assertEquals(f.stamps[0].s.push_status, 'push_not_configured');
});

Deno.test('one retry on a transient answer; 410 deletes the phone; nothing delivered is stamped failed with no pushed_at', async () => {
  const transient: PushResult = { ok: false, status: 503, gone: false, transient: true };
  const gone: PushResult = { ok: false, status: 410, gone: true, transient: false };
  const f = fake([row(1, 'staff', 1)], { results: [transient, ok, gone] });
  const out = await runSupply([id(1)], f.deps);
  assertEquals(f.sent.length, 3);
  assert(f.calls.includes('delete:s2') && f.calls.includes('touch:s1'));
  assertEquals(out.groups[0], { kind: 'staff', rows: 1, status: 'sent', sent: 1, gone: 1, failed: 0, subscriptions: 2 });
  const g = fake([row(1, 'staff', 1)], { results: [transient, transient, transient, transient] });
  await runSupply([id(1)], g.deps);
  assertEquals(g.sent.length, 4);
  assertEquals(g.stamps.at(-1), { ids: [id(1)], s: { pushed_at: null, push_status: 'failed' } });
});

Deno.test('a failed read: 502 shape, rows stamped rpc_failed (no automatic retry)', async () => {
  const f = fake([row(1, 'staff', 1)], { recipients: async () => null });
  const out = await runSupply([id(1)], f.deps);
  assertEquals([out.ok, out.reason], [false, 'rpc_failed']);
  assertEquals(f.stamps, [{ ids: [id(1)], s: { pushed_at: null, push_status: 'rpc_failed' } }]);
  const g = fake([], { reminders: async () => null });
  assertEquals((await runSupply([id(1)], g.deps)).reason, 'rpc_failed');
  const h = fake([]);
  assertEquals((await runSupply([id(1)], h.deps)).skipped, 'not_found');
});

Deno.test('a failed name read still sends, with a count', async () => {
  const f = fake([row(1, 'staff', 1), row(2, 'staff', 2)], { itemNames: async () => null });
  await runSupply([id(1), id(2)], f.deps);
  assertEquals((f.sent[0].m as { body: string }).body, 'Running low: 2 items');
});

Deno.test('handle: preflight, method, caller, body', async () => {
  const f = fake([row(1, 'staff', 1)]);
  const req = (m: string, body?: unknown) => new Request('https://x/notify-staff-supply', { method: m, body: body === undefined ? undefined : JSON.stringify(body) });
  assertEquals((await handle(req('OPTIONS'), { authorized: () => false, deps: f.deps })).headers.get('Access-Control-Allow-Methods'), CORS_H['Access-Control-Allow-Methods']);
  assertEquals((await handle(req('GET'), { authorized: () => true, deps: f.deps })).status, 405);
  assertEquals((await handle(req('POST', { reminder_ids: [id(1)] }), { authorized: () => false, deps: f.deps })).status, 401);
  assertEquals((await handle(req('POST', { reminder_ids: 'x' }), { authorized: () => true, deps: f.deps })).status, 400);
  const r = await handle(req('POST', { reminder_ids: [id(1)] }), { authorized: () => true, deps: f.deps });
  assertEquals(r.status, 200);
  assertEquals((await r.json()).groups[0].status, 'sent');
  assertEquals(claimKey(id(1)), `supply:${id(1)}`);
});

Deno.test('makeDeps: exact tables, columns, RPC names and argument keys', async () => {
  const log: string[] = [];
  const q = (t: string) => {
    const b: Record<string, unknown> = {};
    const chain = (name: string) => (...a: unknown[]) => { log.push(`${t}.${name}(${JSON.stringify(a)})`); return b; };
    for (const n of ['select', 'in', 'eq', 'update', 'delete']) b[n] = chain(n);
    b.then = (res: (v: unknown) => void) => res({ data: t === 'inventory_items' ? [{ id: id(101).toUpperCase(), name: 'Toilet paper' }] : [], error: null });
    return b;
  };
  const db: DbLike = { rpc: (fn, args) => { log.push(`rpc:${fn}(${JSON.stringify(args ?? null)})`); return Promise.resolve({ data: fn === 'staff_push_claim_v1' ? true : [], error: null }); }, from: q };
  const d = makeDeps(db, null, () => NOW);
  await d.reminders([id(1)]);
  assertEquals(await d.itemNames([id(101)]), { [id(101)]: 'Toilet paper' });
  await d.shoppingNames([id(900)]);
  await d.recipients();
  await d.noticeRecipients(P);
  await d.roleRecipients(P, ['admin', 'laundry'], null, id(5));
  assertEquals(await d.claim('supply:x'), true);
  assertEquals(await d.stamp([id(1)], { pushed_at: null, push_status: 'sent' }), true);
  assertEquals(log, [
    `supply_reminders.select(["id,property_id,item_id,kind,ref,created_at,push_due_at,pushed_at,audience_roles,to_user,skip_user,push_title,push_body"])`, `supply_reminders.in(["id",["${id(1)}"]])`,
    `inventory_items.select(["id,name"])`, `inventory_items.in(["id",["${id(101)}"]])`,
    `inventory_shopping_list.select(["id,item_name"])`, `inventory_shopping_list.in(["id",["${id(900)}"]])`,
    'rpc:staff_push_inbox_recipients_v1(null)', `rpc:staff_push_notice_recipients_v1({"p_property_id":"${P}"})`,
    `rpc:staff_push_role_recipients_v1({"p_property_id":"${P}","p_roles":["admin","laundry"],"p_to_user":null,"p_skip_user":"${id(5)}"})`, 'rpc:staff_push_claim_v1({"p_key":"supply:x"})',
    `supply_reminders.update([{"pushed_at":null,"push_status":"sent"}])`, `supply_reminders.in(["id",["${id(1)}"]])`,
  ]);
});

Deno.test('daily-digest and telegram-expense: optional items never count as low', async () => {
  const dg = await Deno.readTextFile(new URL('../daily-digest/index.ts', import.meta.url));
  assertEquals(dg.match(/\.not\('reorder_below', 'is', null\)\.eq\('is_optional', false\)/g)?.length, 2);
  const tg = await Deno.readTextFile(new URL('../telegram-expense/index.ts', import.meta.url));
  assert(tg.includes("const isLowFn=(r:any)=>!r.is_optional&&Number(r.qty_on_hand)<=Number(r.reorder_below);"));
  assert(tg.includes("select('qty_on_hand,reorder_below').eq('property_id',PROPERTY_ID).eq('is_active',true).eq('is_optional',false)"));
  assert(tg.includes('unit_cost,sort_order,is_optional'));
});

// ---- s137: item requests and the day-before ask (audience 'roles', the database's own words) ---------------------------------------------------------------------------------
const U = (n: number) => `51370000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const ev = (n: number, kind: ReminderRow['kind'], o: Partial<ReminderRow> = {}): ReminderRow =>
  row(n, kind, null, { ref: U(900 + n), audience_roles: ['owner', 'admin', 'cleaner', 'inspector'], to_user: null, skip_user: U(5), push_title: 'Item request: Laundry', push_body: 'Bath mat, Extra blanket x2 for Mira (Thu)', ...o });

Deno.test('s137: an item request goes to the roles on the row, never the requester, with the database words, one push per row', async () => {
  const f = fake([ev(1, 'item_request_new')]);
  const out = await runSupply([id(1)], f.deps);
  assertEquals(f.calls, ['reminders', `roles:${P}|admin,cleaner,inspector,owner|null|${U(5)}`, `claim:supply:${id(1)}`, 'touch:s1', 'touch:s2']);
  assertEquals(f.sent[0].m, { title: 'Item request: Laundry', body: 'Bath mat, Extra blanket x2 for Mira (Thu)', url: './#home', tag: `item-request:${U(901)}` });
  assertEquals(f.stamps, [{ ids: [id(1)], s: { pushed_at: new Date(NOW).toISOString(), push_status: 'sent' } }]);
  assertEquals(out.groups, [{ kind: 'item_request_new', rows: 1, status: 'sent', sent: 2, gone: 0, failed: 0, subscriptions: 2 }]);
});

Deno.test('s137: event rows never merge; one recipients read per distinct audience', async () => {
  const same = { audience_roles: ['laundry'], skip_user: U(4) };
  const f = fake([ev(1, 'item_request_new', same), ev(2, 'item_request_new', same), ev(3, 'item_request_resolved', { audience_roles: [], to_user: U(4), skip_user: U(2) })]);
  const out = await runSupply([id(1), id(2), id(3)], f.deps);
  assertEquals(out.groups.map((g) => [g.kind, g.rows]), [['item_request_new', 1], ['item_request_new', 1], ['item_request_resolved', 1]]);
  assertEquals(f.calls.filter((c) => c.startsWith('roles:')), [`roles:${P}|laundry,supplies|null|${U(4)}`, `roles:${P}||${U(4)}|${U(2)}`]);
  assertEquals(f.sent.length, 6);
});

Deno.test('s137: the day-before ask opens the Ask sheet for its stay', async () => {
  const f = fake([ev(1, 'prep_ask', { ref: 'zz137-nextairbnbcom', audience_roles: ['cleaner', 'inspector', 'laundry'], skip_user: null, push_title: 'VIP arriving tomorrow', push_body: 'What are you preparing for Mira?' })]);
  await runSupply([id(1)], f.deps);
  assertEquals(f.calls[1], `roles:${P}|cleaner,inspector,laundry,supplies|null|null`);
  assertEquals(f.sent[0].m, { title: 'VIP arriving tomorrow', body: 'What are you preparing for Mira?', url: './?ask=zz137-nextairbnbcom#home', tag: 'prep-ask:zz137-nextairbnbcom' });
});

Deno.test('s137: words are cleaned and capped; empty words fall back; a bad ref never reaches the URL', () => {
  const m = eventMessage(ev(1, 'item_request_resolved', { push_title: 'Done\n\u0007now', push_body: 'x'.repeat(300) }));
  assertEquals(m.title, 'Done now');
  assertEquals(m.body.length, 160);
  assert(m.body.endsWith('…'));
  assertEquals(eventMessage(ev(1, 'item_request_new', { push_title: '  ', push_body: null })), { title: 'Cascade', body: 'New item request', url: './#home', tag: `item-request:${U(901)}` });
  assertEquals(eventMessage(ev(1, 'prep_ask', { ref: '../x?y=1', push_body: null })), { title: 'Item request: Laundry', body: 'What are you preparing for the next guest?', url: './#home', tag: 'prep-ask' });
  assertEquals(eventMessage(ev(1, 'item_request_new', { ref: 'not-a-uuid' })).tag, 'item-request');
});

Deno.test('s137: the audience keeps known roles only (sorted, once) and well-formed user ids', () => {
  assertEquals(eventAudience(ev(1, 'item_request_new', { audience_roles: ['laundry', 'superuser', 'admin', 'laundry'], to_user: 'x', skip_user: U(5).toUpperCase() })),
    { roles: ['admin', 'laundry', 'supplies'], to: null, skip: U(5) });
  assertEquals(eventAudience(ev(1, 'item_request_new', { audience_roles: null, to_user: U(4) })), { roles: [], to: U(4), skip: U(5) });
});

Deno.test('r5: supplies and its old word laundry go together in an audience; other roles are left as they are', () => {
  assertEquals(eventAudience(ev(1, 'prep_tell_laundry', { audience_roles: ['supplies'] })).roles, ['laundry', 'supplies']);
  assertEquals(eventAudience(ev(1, 'prep_tell_laundry', { audience_roles: ['laundry'] })).roles, ['laundry', 'supplies']);
  assertEquals(eventAudience(ev(1, 'prep_ask', { audience_roles: ['cleaner', 'inspector', 'supplies', 'laundry'] })).roles, ['cleaner', 'inspector', 'laundry', 'supplies']);
  assertEquals(eventAudience(ev(1, 'prep_laundry_ready', { audience_roles: ['cleaner', 'inspector'] })).roles, ['cleaner', 'inspector']);
});

Deno.test('s137: nobody named (no roles, no person) reads no phones and is stamped no_recipients', async () => {
  const f = fake([ev(1, 'item_request_resolved', { audience_roles: [], to_user: null })]);
  await runSupply([id(1)], f.deps);
  assert(!f.calls.some((c) => c.startsWith('roles:') || c.startsWith('claim')));
  assertEquals(f.stamps, [{ ids: [id(1)], s: { pushed_at: null, push_status: 'no_recipients' } }]);
});

Deno.test('s137: a failed role read is stamped rpc_failed; quiet hours still defer an event row', async () => {
  const f = fake([ev(1, 'item_request_new')], { roleRecipients: async () => null });
  const out = await runSupply([id(1)], f.deps);
  assertEquals([out.ok, out.reason], [false, 'rpc_failed']);
  assertEquals(f.stamps, [{ ids: [id(1)], s: { pushed_at: null, push_status: 'rpc_failed' } }]);
  const g = fake([ev(1, 'prep_ask', { ref: 'k1', push_due_at: new Date(NOW + 3_600_000).toISOString() })]);
  assertEquals((await runSupply([id(1)], g.deps)).skipped, 'not_due');
});

Deno.test('s137: supply rows and event rows in one call keep their own audiences', async () => {
  const f = fake([row(1, 'staff', 1), ev(2, 'item_request_new')]);
  await runSupply([id(1), id(2)], f.deps);
  assertEquals(f.calls.filter((c) => c === 'admins' || c.startsWith('roles:')), ['admins', `roles:${P}|admin,cleaner,inspector,owner|null|${U(5)}`]);
  assertEquals(f.sent.map((s) => (s.m as { body: string }).body).filter((_, i) => i % 2 === 0), ['Running low: Toilet paper', 'Bath mat, Extra blanket x2 for Mira (Thu)']);
});

Deno.test('s137 makeDeps: a database without the s137 columns (42703) is read again with the s136 columns', async () => {
  const sel: string[] = [];
  const q = () => {
    let cols = '';
    const b: Record<string, unknown> = {};
    b.select = (c: string) => { cols = c; sel.push(c); return b; };
    b.in = () => b;
    b.then = (res: (v: unknown) => void) => res(cols.includes('audience_roles') ? { data: null, error: { code: '42703' } } : { data: [{ id: id(1) }], error: null });
    return b;
  };
  const db: DbLike = { rpc: () => Promise.resolve({ data: null, error: null }), from: q };
  const rows = await makeDeps(db, null, () => NOW).reminders([id(1)]);
  assertEquals(rows, [{ id: id(1) }] as unknown as ReminderRow[]);
  assertEquals(sel, [`${BASE_COLS},${S137_COLS}`, BASE_COLS]);
});

Deno.test('s137: event rows read without the s137 columns are left unstamped (null) for a retry, never stamped no_recipients; supply rows still go', async () => {
  const bare = (n: number, kind: ReminderRow['kind']) => row(n, kind, null, { ref: 'zz137-nextairbnbcom' }); // the fallback read: no audience_roles key at all
  const f = fake([row(1, 'staff', 1), bare(2, 'item_request_new'), bare(3, 'prep_ask'), bare(4, 'prep_tell_laundry')]);
  const out = await runSupply([id(1), id(2), id(3), id(4)], f.deps);
  assertEquals(out.no_s137_columns, 3);
  assertEquals(f.stamps[0], { ids: [id(2), id(3), id(4)], s: { pushed_at: null, push_status: null } });
  assert(!f.calls.some((c) => c.startsWith('roles:') || c === `claim:supply:${id(2)}` || c === `claim:supply:${id(3)}` || c === `claim:supply:${id(4)}`));
  assert(!f.stamps.some((x) => x.s.push_status === 'no_recipients'));
  assertEquals(out.groups.map((g) => [g.kind, g.status]), [['staff', 'sent']]);
  const g = fake([bare(1, 'item_request_resolved')]);
  const o2 = await runSupply([id(1)], g.deps);
  assertEquals([o2.skipped, g.sent.length, g.stamps], ['no_s137_columns', 0, [{ ids: [id(1)], s: { pushed_at: null, push_status: null } }]]);
  // with the columns read (even empty), the usual path: nobody named is no_recipients
  const h = fake([ev(1, 'item_request_resolved', { audience_roles: null, to_user: null })]);
  await runSupply([id(1)], h.deps);
  assertEquals(h.stamps, [{ ids: [id(1)], s: { pushed_at: null, push_status: 'no_recipients' } }]);
});

// ---- s137 Addendum A: the hand-off pushes (prep_handoff_v1) -----------------------------------------------------------------------------------------------------------------
Deno.test('s137 hand-off: Mark ready goes to the cleaner side only, never the sender, with the database words; tagged per stay', async () => {
  const f = fake([ev(1, 'prep_laundry_ready', { ref: 'zz137-nextairbnbcom', audience_roles: ['cleaner', 'inspector'], skip_user: U(5), push_title: 'Linens and pack ready', push_body: 'Ready for Mira (Fri). Short: 2 bath towels' })]);
  const out = await runSupply([id(1)], f.deps);
  assertEquals(f.calls, ['reminders', `roles:${P}|cleaner,inspector|null|${U(5)}`, `claim:supply:${id(1)}`, 'touch:s1', 'touch:s2']);
  assertEquals(f.sent[0].m, { title: 'Linens and pack ready', body: 'Ready for Mira (Fri). Short: 2 bath towels', url: './#home', tag: 'prep-ready:zz137-nextairbnbcom' });
  assertEquals(out.groups, [{ kind: 'prep_laundry_ready', rows: 1, status: 'sent', sent: 2, gone: 0, failed: 0, subscriptions: 2 }]);
});

Deno.test('s137 hand-off: Tell laundry goes to laundry only; no admin or owner audience is added by the edge', async () => {
  const f = fake([ev(1, 'prep_tell_laundry', { ref: 'zz137-nextairbnbcom', audience_roles: ['laundry'], skip_user: U(4), push_title: 'Short for the next guest', push_body: 'Short: Hand towel x2. For Mira (Fri).' })]);
  await runSupply([id(1)], f.deps);
  assertEquals(f.calls.filter((c) => c.startsWith('roles:') || c === 'admins' || c.startsWith('everyone:')), [`roles:${P}|laundry,supplies|null|${U(4)}`]);
  assertEquals(f.sent[0].m, { title: 'Short for the next guest', body: 'Short: Hand towel x2. For Mira (Fri).', url: './#home', tag: 'prep-short:zz137-nextairbnbcom' });
});

Deno.test('s137 hand-off: empty words fall back to role-free text; a bad stay key never reaches the tag', () => {
  assertEquals(eventMessage(ev(1, 'prep_laundry_ready', { ref: 'a b', push_title: null, push_body: '' })),
    { title: 'Cascade', body: 'Linens and pack ready for the next guest', url: './#home', tag: 'prep-ready' });
  assertEquals(eventMessage(ev(1, 'prep_tell_laundry', { ref: U(1), push_title: '', push_body: null })),
    { title: 'Cascade', body: 'Some items are short for the next guest', url: './#home', tag: `prep-short:${U(1)}` });
  assertEquals(bodyFor('prep_laundry_ready', [], 1), 'Linens and pack ready for the next guest');
});

Deno.test('s137 hand-off: two hand-offs and an item request in one call stay separate pushes with their own audiences', async () => {
  const f = fake([
    ev(1, 'prep_laundry_ready', { ref: 'k1', audience_roles: ['cleaner', 'inspector'], skip_user: U(5) }),
    ev(2, 'prep_tell_laundry', { ref: 'k1', audience_roles: ['laundry'], skip_user: U(4) }),
    ev(3, 'item_request_new'),
  ]);
  const out = await runSupply([id(1), id(2), id(3)], f.deps);
  assertEquals(out.groups.map((g) => g.kind), ['prep_laundry_ready', 'prep_tell_laundry', 'item_request_new']);
  assertEquals(f.calls.filter((c) => c.startsWith('roles:')),
    [`roles:${P}|cleaner,inspector|null|${U(5)}`, `roles:${P}|laundry,supplies|null|${U(4)}`, `roles:${P}|admin,cleaner,inspector,owner|null|${U(5)}`]);
});

Deno.test('s137 hand-off: quiet hours defer a hand-off row for the 07:00 job', async () => {
  const f = fake([ev(1, 'prep_tell_laundry', { ref: 'k1', audience_roles: ['laundry'], push_due_at: new Date(NOW + 3_600_000).toISOString() })]);
  const out = await runSupply([id(1)], f.deps);
  assertEquals(out.skipped, 'not_due');
  assertEquals(f.stamps, [{ ids: [id(1)], s: { pushed_at: null, push_status: null } }]);
  assertEquals(f.sent.length, 0);
});

Deno.test('while the staff-alerts job runs: low stock, counts, answers and list changes show in the app only, and are stamped so no sweep sends them', async () => {
  const rows = [row(1, 'staff', 1), row(2, 'daily_low', 1), row(3, 'proposed_stale', 1), row(4, 'sunday_count', 1), row(5, 'arrival', 1), row(6, 'item_request_resolved', null, { audience_roles: ['cleaner'] }),
    row(7, 'item_request_new', null, { ref: 'stay-key-1', audience_roles: ['cleaner'] })];
  const f = fake(rows, { alertsLive: async () => true });
  assertEquals((await runSupply(rows.map((r) => r.id), f.deps)).skipped, 'in_app');
  assertEquals(f.sent.length, 0);
  assertEquals(f.stamps, [{ ids: rows.map((r) => r.id), s: { pushed_at: new Date(NOW).toISOString(), push_status: 'in_app' } }]);
  const off = fake(rows, { alertsLive: async () => false });
  await runSupply(rows.map((r) => r.id), off.deps);
  assert(off.sent.length > 0);
});

Deno.test('while it runs: a critical item goes to admins and supplies, a real request is pushed, and the day-before question names what is low', async () => {
  const f = fake([row(1, 'critical_out', 2), row(2, 'item_request_new', null, { ref: id(700), audience_roles: ['supplies'], push_title: 'Extra items requested', push_body: '2 towels' }),
    row(3, 'prep_ask', null, { ref: 'stay-key-1', audience_roles: ['cleaner'], push_title: 'Guest arriving tomorrow', push_body: 'What are you preparing?' })],
    { alertsLive: async () => true, lowNames: async () => ['Coffee', 'Soap'] });
  await runSupply([id(1), id(2), id(3)], f.deps);
  assert(f.calls.includes(`roles:${P}|admin,supplies|null|null`));
  const bodies = f.sent.map((s) => (s.m as { body: string }).body);
  assert(bodies.includes('Drinking water is out') && bodies.includes('2 towels') && bodies.includes('What are you preparing? Low: Coffee, Soap.'));
});
