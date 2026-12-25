// deno test --no-check ocr-receipt/scan.test.ts  (from supabase/functions). D-479 scan mode: no live calls, fakes only.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { addSuggestions, aliasNorm, autoSaveCheck, buildLines, cardLast4, duplicateCheck, scanHandler, scanLimit, SCAN_DAILY_LIMIT, shapeScan, suggestTokens, type Alias, type Catalog, type ScanDeps, type ScanLine } from './scan.ts';
import { supplyLimit } from './logic.ts';

const PROP = 'P', USER = 'U';
const ITEM_TISSUE = 'item-tissue', ITEM_BREEZE = 'item-breeze', ITEM_BAG = 'item-bag';
const CAT: Catalog = {
  cands: [{ item_id: ITEM_TISSUE, names: ['Bath tissue 2PLY 12S'] }, { item_id: ITEM_BREEZE, names: ['Breeze detergent sachet'] }, { item_id: ITEM_BAG, names: ['Garbage bags large'] }],
  upp: new Map<string, number | null>([[ITEM_TISSUE, 1], [ITEM_BREEZE, 7], [ITEM_BAG, null]]),
};
const NOALIAS = new Map<string, Alias>();
const line = (o: Partial<ScanLine> = {}): ScanLine => ({ line_no: 1, description: 'Bath tissue 2PLY 12S', qty: 2, pack_size: null, line_total: 90, match_item_id: ITEM_TISSUE, match_score: 1, match_source: 'score',
  suggest_item_id: null, suggest_confidence: null, ...o });
const PAID = { paid: true as boolean | null, method: 'cash' as const, total: 90 as number | null };

Deno.test('aliasNorm matches the SQL alias_norm example', () => {
  assertEquals(aliasNorm('  Breeze  6+1 Sachet!! '), 'breeze 6 1 sachet');
  assertEquals(aliasNorm(null), '');
});

Deno.test('cardLast4 keeps four digits at most and never more', () => {
  assertEquals(cardLast4('4111 1111 1111 1234'), '1234');
  assertEquals(cardLast4('**** 9876'), '9876');
  assertEquals(cardLast4('123'), null);
  assertEquals(cardLast4(null), null);
  assertEquals(shapeScan({ lines: [{ description: 'x' }], card_last4: '5555555555554444' }).card_last4, '4444');
});

Deno.test('shapeScan: money, paid and method words, scrubbed description, empty rows dropped', () => {
  const s = shapeScan({ store: 'Demo shop', date: '2026-12-10', total: '₱1,234.50', paid: 'Paid', payment_method: 'GCash',
    lines: [{ description: 'TISSUE 12S 45.00', qty: 2, pack_size: 12, line_total: '90' }, { description: '  ' }] }, Date.parse('2026-12-16'));
  assertEquals(s.total, 1234.5); assertEquals(s.paid, true); assertEquals(s.method, 'gcash'); assertEquals(s.date, '2026-12-10');
  assertEquals(s.lines, [{ description: 'TISSUE 12S', qty: 2, pack_size: 12, line_total: 90 }]);
  assertEquals(shapeScan({ paid: 'pending', payment_method: 'bitcoin' }).paid, false);
  assertEquals(shapeScan({ payment_method: 'bitcoin' }).method, null);
  assertEquals(shapeScan({ payment_method: 'Bank transfer' }).method, 'bank');
});

Deno.test('auto-save: the happy path posts one stock line and the centavo sum holds', () => {
  const r = autoSaveCheck([line()], PAID, CAT, NOALIAS);
  assert(r.ok);
  if (r.ok) assertEquals(r.lines, [{ line_no: 1, kind: 'stock', item_id: ITEM_TISSUE, packs: 2, pack_size: 1, line_total: 90, remember: false }]);
  // 0.1 + 0.2 style float: 3 lines of 33.33 vs total 99.99 must add to the centavo
  const three = [1, 2, 3].map((n) => line({ line_no: n, line_total: 33.33, qty: 1 }));
  assert(autoSaveCheck(three, { ...PAID, total: 99.99 }, CAT, NOALIAS).ok);
  const off = autoSaveCheck(three, { ...PAID, total: 100 }, CAT, NOALIAS);
  assertEquals(off, { ok: false, reason: 'sum_mismatch' });
});

Deno.test('auto-save: every refusal branch', () => {
  const no = (l: ScanLine[], x = PAID, a = NOALIAS) => { const r = autoSaveCheck(l, x, CAT, a); return r.ok ? 'ok' : r.reason; };
  assertEquals(no([]), 'no_lines');
  assertEquals(no([line()], { ...PAID, paid: false }), 'not_paid');
  assertEquals(no([line()], { ...PAID, paid: null }), 'not_paid');
  assertEquals(no([line()], { ...PAID, method: null as never }), 'no_method');
  assertEquals(no([line()], { ...PAID, total: null }), 'no_total');
  assertEquals(no([line({ match_item_id: null, match_source: null, match_score: 0 })]), 'unmatched');
  assertEquals(no([line({ match_score: 0.89 })]), 'low_score'); // just under 0.9
  assertEquals(no([line({ match_score: 0.9 })]), 'ok');
  // an LLM suggestion on an unmatched line never counts
  assertEquals(no([line({ match_item_id: null, match_source: null, match_score: 0.3, suggest_item_id: ITEM_TISSUE, suggest_confidence: 0.99 })]), 'unmatched');
  assertEquals(no([line({ qty: null })]), 'missing_amount');
  assertEquals(no([line({ line_total: null })]), 'missing_amount');
});

Deno.test('auto-save F8: an item sold in packs needs the alias pack_factor; a printed pack size needs it too', () => {
  const breeze = line({ description: 'Breeze 6+1 Sachet', match_item_id: ITEM_BREEZE, match_source: 'alias', match_score: 1, qty: 5, pack_size: 7, line_total: 90 });
  assertEquals(autoSaveCheck([breeze], PAID, CAT, new Map([['breeze 6 1 sachet', { item_id: ITEM_BREEZE, pack_factor: null }]])), { ok: false, reason: 'pack_unknown' });
  assertEquals(autoSaveCheck([{ ...breeze, match_source: 'score' }], PAID, CAT, NOALIAS), { ok: false, reason: 'pack_unknown' });
  const r = autoSaveCheck([breeze], PAID, CAT, new Map([['breeze 6 1 sachet', { item_id: ITEM_BREEZE, pack_factor: 7 }]]));
  assert(r.ok);
  if (r.ok) assertEquals([r.lines[0].packs, r.lines[0].pack_size], [5, 7]); // 5 packs x 7 = 35 sachets
  // upp 1 item but the receipt prints a pack size, no learned factor: a person decides
  assertEquals(autoSaveCheck([line({ pack_size: 12 })], PAID, CAT, NOALIAS), { ok: false, reason: 'pack_unknown' });
});

Deno.test('buildLines: alias first (score 1), then score; unmatched stays null', () => {
  const al = new Map([['garbage bag xl', { item_id: ITEM_BAG, pack_factor: null }]]);
  const l = buildLines([{ description: 'Garbage Bag XL!', qty: 1, pack_size: null, line_total: 50 }, { description: 'Bath tissue 2PLY 12S', qty: 1, pack_size: null, line_total: 45 }, { description: 'Zzz unknown', qty: 1, pack_size: null, line_total: 5 }], CAT, al);
  assertEquals(l.map((x) => [x.match_item_id, x.match_source]), [[ITEM_BAG, 'alias'], [ITEM_TISSUE, 'score'], [null, null]]);
  assertEquals(l[0].match_score, 1);
});

Deno.test('addSuggestions: one call, only for unmatched lines, ids outside the list are dropped, failure is harmless', async () => {
  const base = buildLines([{ description: 'Bath tissue 2PLY 12S', qty: 1, pack_size: null, line_total: 45 }, { description: 'Zzz', qty: 1, pack_size: null, line_total: 5 }, { description: 'Yyy', qty: 1, pack_size: null, line_total: 5 }], CAT, NOALIAS);
  let calls = 0, asked = '';
  const chat = (_s: string, q: string) => { calls++; asked = q; return Promise.resolve(JSON.stringify({ suggestions: [{ line_no: 2, item_id: ITEM_BAG, confidence: 0.8 }, { line_no: 3, item_id: 'made-up', confidence: 1 }, { line_no: 1, item_id: ITEM_BAG, confidence: 1 }] })); };
  const r = await addSuggestions(base, CAT, chat);
  assertEquals(calls, 1);
  assert(!asked.includes('"line_no":1'));
  assertEquals(r.map((l) => [l.suggest_item_id, l.suggest_confidence]), [[null, null], [ITEM_BAG, 0.8], [null, null]]);
  assertEquals(r[1].match_item_id, null); // never a match
  assertEquals(await addSuggestions(base, CAT, () => Promise.reject(new Error('boom'))), base);
  let none = 0;
  await addSuggestions([base[0]], CAT, () => { none++; return Promise.resolve('{}'); });
  assertEquals(none, 0); // nothing unmatched, no call
});

// ---- recording fake db ----
type Call = { table: string; op: string; args: unknown[] };
type Resp = { data?: unknown[]; count?: number; error?: { message: string }; scanData?: unknown[]; raceData?: unknown[] };
function fakeDb(t: Record<string, Resp> = {}, opts: { insertError?: boolean } = {}) {
  const calls: Call[] = [], inserts: Array<{ table: string; row: Record<string, unknown> }> = [], uploads: string[] = [], removes: string[] = [], updates: Array<{ table: string; row: Record<string, unknown> }> = [], rpcs: Array<{ fn: string; args: Record<string, unknown> }> = [];
  // deno-lint-ignore no-explicit-any
  const from = (table: string): any => {
    const c = t[table] ?? {}; let ins = false, upd = false, del = false, head = false, scan = false, race = false;
    // deno-lint-ignore no-explicit-any
    const b: any = {};
    for (const m of ['eq', 'neq', 'gte', 'like', 'in', 'limit', 'is', 'not', 'order']) b[m] = (...args: unknown[]) => { calls.push({ table, op: m, args }); if (m === 'not') scan = true; if (m === 'order') race = true; return b; };
    b.select = (_c?: string, o?: { head?: boolean }) => { if (o?.head) head = true; return b; };
    b.insert = (row: Record<string, unknown>) => { inserts.push({ table, row }); ins = true; return b; };
    b.update = (row: Record<string, unknown>) => { updates.push({ table, row }); upd = true; return b; };
    b.delete = () => { del = true; return b; };
    b.single = () => Promise.resolve(opts.insertError ? { data: null, error: { message: 'x' } } : { data: { id: 'draft-1' }, error: null });
    b.then = (res: (v: unknown) => unknown, rej?: (e: unknown) => unknown) => Promise.resolve((upd || del) && table === 'inventory_receipt_drafts' ? { error: { message: 'permission denied' } } : ins || upd || del ? { error: null } : head ? { count: c.count, error: c.error ?? null } : { data: (scan ? c.scanData : race ? c.raceData : undefined) ?? c.data ?? [], error: c.error ?? null }).then(res, rej);
    return b;
  };
  const storage = { from: () => ({ upload: (p: string) => { uploads.push(p); return Promise.resolve({ error: null }); }, remove: (p: string[]) => { removes.push(...p); return Promise.resolve({ error: null }); } }) };
  const rpc = (fn: string, args: Record<string, unknown>) => { rpcs.push({ fn, args }); return Promise.resolve({ data: 'task-1', error: null }); };
  return { db: { from, storage, rpc }, calls, inserts, uploads, removes, updates, rpcs };
}

Deno.test('supplyLimit counts only rows with receipt_sha256 null, any status (F4, ML-08)', async () => {
  const f = fakeDb({ inventory_receipt_drafts: { count: 3 } });
  assertEquals(await supplyLimit(f.db, USER), null);
  assertEquals(f.calls.find((c) => c.op === 'is')!.args, ['receipt_sha256', null]);
  assert(!f.calls.some((c) => c.op === 'in')); // no status filter: a cancelled supply draft still counts, a cancelled scan draft never does
});

const dayRows = (n: number, from = 0) => Array.from({ length: n }, (_, i) => ({ receipt_path: `${PROP}/${USER}/${from + i}`, path: `${PROP}/${USER}/${from + i}` }));

Deno.test('scanLimit: scan, cancel, scan counts 2 (a cancelled scan draft still counts)', async () => {
  const two = fakeDb({ inventory_receipt_drafts: { scanData: dayRows(2) }, staff_upload_hashes: { data: dayRows(2) } });
  assertEquals(await scanLimit(two.db, PROP, USER), null);
  assert(two.calls.some((c) => c.table === 'inventory_receipt_drafts' && c.op === 'not' && String(c.args) === 'receipt_sha256,is,'));
  assert(!two.calls.some((c) => c.table === 'inventory_receipt_drafts' && (c.op === 'neq' || c.op === 'in' || c.op === 'like'))); // no status filter: cancelled and undone count
  // 19 scan drafts (some cancelled) -> the 20th is allowed; 20 -> refused
  assertEquals(await scanLimit(fakeDb({ inventory_receipt_drafts: { scanData: dayRows(SCAN_DAILY_LIMIT - 1) }, staff_upload_hashes: { data: dayRows(SCAN_DAILY_LIMIT - 1) } }).db, PROP, USER), null);
  const over = await scanLimit(fakeDb({ inventory_receipt_drafts: { scanData: dayRows(SCAN_DAILY_LIMIT) }, staff_upload_hashes: { data: dayRows(SCAN_DAILY_LIMIT) } }).db, PROP, USER);
  assertEquals([over?.status, over?.body.error], [429, 'daily_limit']);
});

Deno.test('scanLimit: failed reads count (an upload with no draft), exactly once each', async () => {
  // 15 scan drafts + 5 uploads that never became a draft = 20 -> refused
  const f = fakeDb({ inventory_receipt_drafts: { scanData: dayRows(15) }, staff_upload_hashes: { data: [...dayRows(15), ...dayRows(5, 100)] } });
  assertEquals((await scanLimit(f.db, PROP, USER))?.body.error, 'daily_limit');
  const g = fakeDb({ inventory_receipt_drafts: { scanData: dayRows(15) }, staff_upload_hashes: { data: [...dayRows(15), ...dayRows(4, 100)] } });
  assertEquals(await scanLimit(g.db, PROP, USER), null); // 19
});

Deno.test('scanLimit: an upload-photo row is not a failed read', async () => {
  const photos = [{ path: `items/item-1/a.jpg` }, { path: `${PROP}/${USER}/sub-1/a-photo.jpg` }, { path: `${PROP}/other/a.jpg` }];
  const f = fakeDb({ inventory_receipt_drafts: { scanData: dayRows(19) }, staff_upload_hashes: { data: [...dayRows(19), ...photos] } });
  assertEquals(await scanLimit(f.db, PROP, USER), null);
});

Deno.test('fake db: like the live grants, the service role cannot update or delete a draft', async () => {
  const f = fakeDb();
  assert((await f.db.from('inventory_receipt_drafts').update({ status: 'cancelled' }).eq('id', 'x')).error);
  assert((await f.db.from('inventory_receipt_drafts').delete().eq('id', 'x')).error);
});

Deno.test('scanLimit: a missing answer or an error fails closed', async () => {
  assertEquals((await scanLimit(fakeDb({ inventory_receipt_drafts: { error: { message: 'x' } } }).db, PROP, USER))?.status, 500);
  assertEquals((await scanLimit(fakeDb({ staff_upload_hashes: { error: { message: 'x' } } }).db, PROP, USER))?.status, 500);
});

Deno.test('duplicateCheck: a draft or a non-void ledger row with the same hash is a 409', async () => {
  const f = fakeDb({ inventory_receipt_drafts: { data: [{ id: 'd9' }] } });
  const r = await duplicateCheck(f.db, PROP, 'a'.repeat(64));
  assertEquals([r?.status, r?.body], [409, { ok: false, error: 'duplicate_receipt', draft_id: 'd9' }]);
  // an undone or cancelled scan does not hold the hash (L1 s_d479_scan_dup_v1): it may be scanned again
  assertEquals(f.calls.find((c) => c.table === 'inventory_receipt_drafts' && c.op === 'in')!.args, ['status', ['scan_review', 'scan_waiting', 'scan_posted']]);
  const g = fakeDb({ transactions: { data: [{ id: 't7' }] } });
  const r2 = await duplicateCheck(g.db, PROP, 'b'.repeat(64));
  assertEquals(r2?.body, { ok: false, error: 'duplicate_receipt', transaction_id: 't7' });
  assert(g.calls.some((c) => c.table === 'transactions' && c.op === 'neq' && String(c.args) === 'status,void'));
  assertEquals(await duplicateCheck(fakeDb().db, PROP, 'c'.repeat(64)), null);
});

// ---- handler ----
const b64 = (bytes: number[]) => btoa(String.fromCharCode(...bytes));
const JPEG = b64([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
const PDF = b64([0x25, 0x50, 0x44, 0x46, 0x2d, 1, 2, 3]);
const ITEMS: Record<string, Resp> = { staff_upload_hashes: { data: [] }, inventory_items: { data: [{ id: ITEM_TISSUE, name: 'Bath tissue 2PLY 12S', units_per_purchase: 1 }] }, inventory_item_options: { data: [] }, receipt_item_aliases: { data: [] }, inventory_receipt_drafts: { data: [], scanData: [] }, transactions: { data: [] } };
const READ = { store: 'Demo shop', date: '2026-12-10', total: 90, paid: true, payment_method: 'cash', lines: [{ description: 'Bath tissue 2PLY 12S', qty: 2, line_total: 90 }] };

function deps(f: ReturnType<typeof fakeDb>, over: Partial<ScanDeps> = {}) {
  const log = { rpc: [] as Array<{ fn: string; args: Record<string, unknown> }>, reads: [] as string[], chats: 0 };
  const d: ScanDeps = {
    db: f.db, propertyId: PROP, newId: () => '00000000-0000-4000-8000-000000000001', toB64: (b) => btoa(String.fromCharCode(...b)),
    read: (_b, mime) => { log.reads.push(mime); return Promise.resolve(READ); },
    chat: () => { log.chats++; return Promise.resolve('{"suggestions":[]}'); },
    callerRpc: (fn, args) => { log.rpc.push({ fn, args }); return Promise.resolve({ data: { ok: true, status: 'scan_posted', replay: false }, error: null }); },
    ...over,
  };
  return { d, log };
}

Deno.test('scanHandler: a PDF is read with application/pdf and stored as .pdf; auto-save goes through the caller token path', async () => {
  const f = fakeDb(ITEMS); const { d, log } = deps(f);
  const o = await scanHandler({ file_base64: PDF, mime_type: 'application/pdf' }, { userId: USER }, d);
  assertEquals(o.status, 200);
  assertEquals(log.reads, ['application/pdf']);
  assert(f.uploads[0].endsWith('.pdf'));
  assertEquals([o.body.ok, o.body.draft_id, o.body.auto_saved], [true, 'draft-1', true]);
  assertEquals(log.rpc.map((r) => r.fn), ['receipt_lookalike_v1', 'receipt_scan_post_v1'], 'asked first, then saved');
  assertEquals(log.rpc[1].args.p_idempotency_key, 'scan:auto:draft-1');
  assertEquals(log.rpc[1].args.p_payment, { method: 'cash', card_last4: null, auto: true });
  const row = f.inserts.find((i) => i.table === 'inventory_receipt_drafts')!.row;
  assertEquals(row.status, 'scan_review'); assertEquals(row.receipt_sha256, (row.receipt_sha256 as string).toLowerCase()); assertEquals((row.receipt_sha256 as string).length, 64);
});

Deno.test('scanHandler: pending receipt is not auto-saved and no RPC is called; the draft keeps paid=false', async () => {
  const f = fakeDb(ITEMS); const { d, log } = deps(f, { read: () => Promise.resolve({ ...READ, paid: false }) });
  const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
  assertEquals([o.body.auto_saved, log.rpc.length], [false, 0]);
  assertEquals(f.inserts.find((i) => i.table === 'inventory_receipt_drafts')!.row.paid, false);
});

Deno.test('scanHandler: an earlier entry like it, or no clear answer, is left for a person: nothing is saved by itself', async () => {
  for (const ans of [{ data: { ok: true, earlier: { kind: 'order' } }, error: null }, { data: null, error: { message: 'down' } }, { data: { ok: false, error: 'not_found' }, error: null }]) {
    const f = fakeDb(ITEMS); const seen: string[] = []; const { d } = deps(f, { callerRpc: (fn: string) => { seen.push(fn); return Promise.resolve(ans); } });
    const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
    assertEquals([o.status, o.body.auto_saved, seen], [200, false, ['receipt_lookalike_v1']]);
  }
});

Deno.test('scanHandler: a refused post leaves the draft for review (auto_saved false)', async () => {
  const f = fakeDb(ITEMS); const { d } = deps(f, { callerRpc: () => Promise.resolve({ data: { ok: false, error: 'forbidden' }, error: null }) });
  const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
  assertEquals([o.status, o.body.ok, o.body.auto_saved], [200, true, false]);
});

Deno.test('scanHandler: bad type, too large, duplicate, limit; nothing uploaded or read before the checks pass', async () => {
  const f = fakeDb(ITEMS); const { d, log } = deps(f);
  assertEquals((await scanHandler({ file_base64: JPEG, mime_type: 'image/heic' }, { userId: USER }, d)).body.error, 'bad_type');
  assertEquals((await scanHandler({ file_base64: 'A'.repeat(8_000_001), mime_type: 'image/png' }, { userId: USER }, d)).status, 413);
  assertEquals((await scanHandler({ file_base64: 'A'.repeat(7_000_001), mime_type: 'application/pdf' }, { userId: USER }, d)).body.error, 'file_too_large');
  const dup = fakeDb({ ...ITEMS, inventory_receipt_drafts: { data: [{ id: 'd1' }], scanData: [] } }); const dd = deps(dup);
  const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, dd.d);
  assertEquals([o.status, o.body.error], [409, 'duplicate_receipt']);
  const full = fakeDb({ ...ITEMS, inventory_receipt_drafts: { data: [], scanData: dayRows(SCAN_DAILY_LIMIT) }, staff_upload_hashes: { data: dayRows(SCAN_DAILY_LIMIT) } }); const ff = deps(full);
  assertEquals((await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, ff.d)).status, 429);
  assertEquals([f.uploads.length, dup.uploads.length, full.uploads.length, log.reads.length, dd.log.reads.length, ff.log.reads.length], [0, 0, 0, 0, 0, 0]);
});

Deno.test('scanHandler: a failed read answers ocr_failed, opens the follow-up task, inserts nothing', async () => {
  for (const read of [() => Promise.reject(new Error('openrouter_500')), () => Promise.resolve({ lines: [] })]) {
    const f = fakeDb(ITEMS); const { d } = deps(f, { read });
    const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
    assertEquals([o.status, o.body.error], [502, 'ocr_failed']);
    assertEquals(f.rpcs.length, 1);
    assertEquals(f.rpcs[0].fn, 'system_task_open_v1');
    assert(String(f.rpcs[0].args.p_detail).includes(`staff_upload_hashes, sha256 ${f.rpcs[0].args.p_source_ref}`));
    const a = f.rpcs[0].args;
    assertEquals([a.p_property_id, a.p_source_kind, a.p_title, a.p_priority], [PROP, 'receipt_scan_failed', 'Receipt scan could not be read', 'normal']);
    assert(/^[0-9a-f]{64}$/.test(String(a.p_source_ref)));
    assert(String(a.p_detail).includes(f.uploads[0]) && String(a.p_detail).includes(USER));
    assertEquals(f.inserts.filter((i) => i.table === 'inventory_receipt_drafts').length, 0);
  }
});

Deno.test('scanHandler: a task failure (error or throw) never changes the 502 answer', async () => {
  for (const rpc of [() => Promise.resolve({ data: null, error: { message: 'denied' } }), () => Promise.reject(new Error('boom'))]) {
    const f = fakeDb(ITEMS); f.db.rpc = rpc as never;
    const { d } = deps(f, { read: () => Promise.reject(new Error('x')) });
    const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
    assertEquals([o.status, o.body.error], [502, 'ocr_failed']);
  }
});

// ML-24: a fake clock. The first call is t0; the later ones jump forward.
const clock = (...ts: number[]) => { let i = 0; return () => ts[Math.min(i++, ts.length - 1)]; };
const OPEN_READ = { ...READ, paid: false, lines: [{ description: 'Zzz unknown', qty: 1, line_total: 90 }] };

Deno.test('scanHandler: past 80 s the suggestion call is skipped but the draft is still inserted', async () => {
  const f = fakeDb(ITEMS); const { d, log } = deps(f, { read: () => Promise.resolve(OPEN_READ), now: clock(0, 0, 0, 81_000) });
  const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
  assertEquals([o.status, o.body.ok, o.body.draft_id], [200, true, 'draft-1']);
  assertEquals(log.chats, 0);
  const row = f.inserts.find((i) => i.table === 'inventory_receipt_drafts')!.row as { lines: Array<{ suggest_item_id: unknown }> };
  assertEquals(row.lines[0].suggest_item_id, null);
});

Deno.test('scanHandler: under 80 s the suggestion call runs', async () => {
  const f = fakeDb(ITEMS); const { d, log } = deps(f, { read: () => Promise.resolve(OPEN_READ), now: clock(0, 0, 0, 79_000) });
  await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
  assertEquals(log.chats, 1);
});

Deno.test('scanHandler: a slow suggestion call is cut off and the draft is still inserted without suggestions', async () => {
  const f = fakeDb(ITEMS);
  const { d } = deps(f, { read: () => Promise.resolve(OPEN_READ), suggestCapMs: 20, chat: () => new Promise((r) => setTimeout(() => r(JSON.stringify({ suggestions: [{ line_no: 1, item_id: ITEM_TISSUE, confidence: 0.9 }] })), 300)) });
  const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
  assertEquals([o.status, o.body.draft_id], [200, 'draft-1']);
  const row = f.inserts.find((i) => i.table === 'inventory_receipt_drafts')!.row as { lines: Array<{ suggest_item_id: unknown }> };
  assertEquals(row.lines[0].suggest_item_id, null);
  await new Promise((r) => setTimeout(r, 350)); // let the abandoned timer finish so the test leaks nothing
});

Deno.test('scanHandler: double tap race - an older non-cancelled draft with the same hash cancels mine and answers 409', async () => {
  const f = fakeDb({ ...ITEMS, inventory_receipt_drafts: { data: [], scanData: [], raceData: [{ id: 'older-9' }] } }); const { d, log } = deps(f);
  const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
  assertEquals([o.status, o.body.error, o.body.draft_id], [409, 'duplicate_receipt', 'older-9']);
  assertEquals(f.updates.length, 0); // never a service-role update: L1 grants the service role no UPDATE on drafts
  assertEquals(log.rpc, [{ fn: 'receipt_scan_cancel_v1', args: { p_draft_id: 'draft-1' } }]); // cancelled with the caller's token; nothing auto-saves
  assertEquals(f.removes.length, 1); // my file is dropped after the cancel succeeded
  // the cancel is refused: still 409, but my draft keeps its file
  const h = fakeDb({ ...ITEMS, inventory_receipt_drafts: { data: [], scanData: [], raceData: [{ id: 'older-9' }] } });
  const hd = deps(h, { callerRpc: () => Promise.resolve({ data: { ok: false, error: 'forbidden' }, error: null }) });
  const ho = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, hd.d);
  assertEquals([ho.status, ho.body.draft_id], [409, 'older-9']);
  assertEquals(h.removes.length, 0);
  // I am the oldest: proceed
  const g = fakeDb({ ...ITEMS, inventory_receipt_drafts: { data: [], scanData: [], raceData: [{ id: 'draft-1' }] } }); const gd = deps(g);
  assertEquals((await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, gd.d)).status, 200);
  assertEquals(g.updates.length, 0);
});

Deno.test('suggestTokens scales with open lines and the call gets the number', async () => {
  assertEquals([suggestTokens(0), suggestTokens(1), suggestTokens(10), suggestTokens(60), suggestTokens(500)], [200, 260, 800, 3800, 4000]);
  const base = buildLines([1, 2, 3].map((n) => ({ description: `Zzz${n}`, qty: 1, pack_size: null, line_total: 5 })), CAT, NOALIAS);
  let got = -1;
  await addSuggestions(base, CAT, (_s, _q, max) => { got = max; return Promise.resolve('{}'); });
  assertEquals(got, 380);
});

Deno.test('shapeScan masks 12-19 digit runs to the last 4 (ML-80)', () => {
  const d = (x: string) => shapeScan({ lines: [{ description: x }] }).lines[0].description;
  assertEquals(d('VISA 4111 1111 1111 1111'), 'VISA •••• 1111');
  assertEquals(d('card 4111-1111-1111-9876 ok'), 'card •••• 9876 ok');
  assertEquals(d('EAN 4800016644801'), 'EAN •••• 4801');
  assert(!d('VISA 4111 1111 1111 1111').includes('4111'));
  assertEquals(d('Tissue 12S'), 'Tissue 12S'); // short numbers stay
});

Deno.test('scanHandler: insert failure removes the upload', async () => {
  const f = fakeDb(ITEMS, { insertError: true }); const { d } = deps(f);
  const o = await scanHandler({ file_base64: JPEG, mime_type: 'image/jpeg' }, { userId: USER }, d);
  assertEquals([o.status, o.body.error, f.removes.length], [500, 'insert_failed', 1]);
});
