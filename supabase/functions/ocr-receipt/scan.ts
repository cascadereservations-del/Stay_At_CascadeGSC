// ocr-receipt mode "scan" (D-479, receipt scan in Expenses). Pure helpers plus scanHandler with injected dependencies, so scan.test.ts runs it with fakes.
// Contract: docs/receipt-upload-ocr-20261216/contracts.md ("ocr-receipt mode scan"). Order: decode -> sha256 -> duplicate -> daily limit -> upload -> read -> alias + score
// -> one LLM suggestion call for the lines still unmatched -> insert the draft (scan_review) -> auto-save only when every rule holds.
import { matchLine, type Candidate } from './match.ts';
import { clamp01, decodeFile, receiptPath, recordUploadHash, RECEIPTS_BUCKET, scrubMoney, sha256Hex, validDate } from './logic.ts';

export type Out = { status: number; body: Record<string, unknown> };
const out = (status: number, body: Record<string, unknown>): Out => ({ status, body });

export const SCAN_DAILY_LIMIT = 20; // scans per user per Manila day; each makes at most 2 model calls
export const AUTO_SAVE_SCORE = 0.9;
export const MAX_SCAN_LINES = 60;
export const PAY_METHODS = ['gcash', 'bank', 'cash', 'card', 'other'] as const; // the s143 transactions.payment_method check values
export type PayMethod = typeof PAY_METHODS[number];

/** Same text as the SQL alias_norm: lower-case, every run of non [a-z0-9] to one space, trimmed. */
export const aliasNorm = (s: unknown): string => String(s ?? '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();

/** Card last 4 only: digits are kept, anything longer is cut to its final four, fewer than four is null. */
export function cardLast4(v: unknown): string | null {
  const d = String(v ?? '').replace(/\D+/g, '');
  return d.length >= 4 ? d.slice(-4) : null;
}

/** A run of 12-19 digits (spaces or dashes inside) is a card number or a barcode: keep only its last 4. */
export const maskLongDigits = (s: string): string => s.replace(/\d(?:[ -]?\d){11,18}/g, (m) => `•••• ${m.replace(/\D/g, '').slice(-4)}`);

const money = (v: unknown): number | null => {
  const x = typeof v === 'number' ? v : Number(String(v ?? '').replace(/[₱,\s]|php/gi, ''));
  return Number.isFinite(x) && x >= 0 ? Math.round(x * 100) / 100 : null;
};
const posNum = (v: unknown): number | null => { const x = Number(v); return Number.isFinite(x) && x > 0 ? x : null; };
const cents = (n: number) => Math.round(n * 100);

export function payMethod(v: unknown): PayMethod | null {
  const m = String(v ?? '').toLowerCase().trim().replace(/[\s_-]+/g, '');
  if (!m) return null;
  if (m === 'cash') return 'cash';
  if (m === 'gcash') return 'gcash';
  if (m === 'card' || m === 'creditcard' || m === 'debitcard' || m === 'credit' || m === 'debit') return 'card';
  if (m === 'bank' || m === 'banktransfer' || m === 'transfer') return 'bank';
  if (m === 'maya' || m === 'paymaya' || m === 'other') return 'other';
  return null;
}

export const SCAN_PROMPT = `You read ONE shop receipt or order for a small guesthouse in the Philippines. Return ONLY a JSON object (no markdown, no prose) with exactly these keys:
{
  "store": string | null,          // shop name as printed
  "date": string | null,           // purchase date "YYYY-MM-DD", or null
  "lines": [                       // one entry per purchased line, in printed order, else []
    { "description": string,       // item text as printed, without the price
      "qty": number | null,        // how many were bought (the count on the receipt)
      "pack_size": number | null,  // units inside ONE pack when the text says so (Breeze 6+1 sachet -> 7, tissue 12s -> 12), else null
      "line_total": number | null  // the amount charged for this line in pesos, plain number
    } ],
  "total": number | null,          // the receipt TOTAL in pesos, plain number
  "paid": true | false | null,     // true when the receipt shows it was paid (cash, change, card or e-wallet approved), false when it is an unpaid order or pending, null when unclear
  "payment_method": "cash" | "gcash" | "card" | "bank" | "other" | null,
  "card_last4": string | null      // ONLY the last 4 digits of a card, never more digits
}
STRICT: never output more than 4 digits of a card number. Use null for anything you cannot read.`;

export type Shaped = { store: string | null; date: string | null; total: number | null; paid: boolean | null; method: PayMethod | null; card_last4: string | null;
  lines: Array<{ description: string; qty: number | null; pack_size: number | null; line_total: number | null }> };

// deno-lint-ignore no-explicit-any
export function shapeScan(p: any, now = Date.now()): Shaped {
  const paidRaw = typeof p?.paid === 'string' ? p.paid.toLowerCase().trim() : p?.paid;
  const lines = (Array.isArray(p?.lines) ? p.lines : []).slice(0, MAX_SCAN_LINES).map((l: any) => ({
    description: maskLongDigits(scrubMoney(String(l?.description ?? '').slice(0, 200))),
    qty: posNum(l?.qty), pack_size: posNum(l?.pack_size), line_total: money(l?.line_total),
    raw: String(l?.description ?? '').trim(),
  })).filter((l: { raw: string }) => l.raw).map(({ raw: _r, ...l }: { raw: string }) => l);
  return {
    store: p?.store ? String(p.store).slice(0, 200) : null,
    date: validDate(p?.date, now),
    total: money(p?.total),
    paid: paidRaw === true || paidRaw === 'paid' || paidRaw === 'true' ? true : paidRaw === false || paidRaw === 'pending' || paidRaw === 'unpaid' || paidRaw === 'false' ? false : null,
    method: payMethod(p?.payment_method),
    card_last4: cardLast4(p?.card_last4),
    lines,
  };
}

// ---- catalog, aliases, matching ----

export type Catalog = { cands: Candidate[]; upp: Map<string, number | null> }; // upp = units_per_purchase of each active item
export type Alias = { item_id: string; pack_factor: number | null };

// deno-lint-ignore no-explicit-any
type Db = any;

export async function loadCatalog(db: Db, propertyId: string): Promise<Catalog | null> {
  const [items, opts] = await Promise.all([
    db.from('inventory_items').select('id,name,units_per_purchase').eq('property_id', propertyId).eq('is_active', true),
    db.from('inventory_item_options').select('item_id,title'),
  ]);
  if (items.error) { console.warn('ocr_scan_items_failed', String(items.error.message).slice(0, 120)); return null; }
  const names = new Map<string, string[]>();
  const upp = new Map<string, number | null>();
  for (const i of (items.data ?? []) as Array<{ id: string; name: string; units_per_purchase: unknown }>) { names.set(i.id, [String(i.name ?? '')]); upp.set(i.id, posNum(i.units_per_purchase)); }
  for (const o of (opts.error ? [] : opts.data ?? []) as Array<{ item_id: string; title: string }>) names.get(o.item_id)?.push(String(o.title ?? ''));
  return { cands: [...names].map(([item_id, n]) => ({ item_id, names: n.filter(Boolean) })), upp };
}

/** Learned names (receipt_item_aliases, service role). A read error only costs the aliases: auto-save gets stricter, never looser. */
export async function loadAliases(db: Db, propertyId: string, active: Set<string>): Promise<Map<string, Alias>> {
  const r = await db.from('receipt_item_aliases').select('alias_norm,item_id,pack_factor').eq('property_id', propertyId);
  if (r.error) { console.warn('ocr_scan_aliases_failed', String(r.error.message).slice(0, 120)); return new Map(); }
  const m = new Map<string, Alias>();
  for (const a of (r.data ?? []) as Array<{ alias_norm: string; item_id: string; pack_factor: unknown }>) if (active.has(a.item_id)) m.set(a.alias_norm, { item_id: a.item_id, pack_factor: posNum(a.pack_factor) });
  return m;
}

export type ScanLine = { line_no: number; description: string; qty: number | null; pack_size: number | null; line_total: number | null;
  match_item_id: string | null; match_score: number; match_source: 'alias' | 'score' | null; suggest_item_id: string | null; suggest_confidence: number | null };

export function buildLines(read: Shaped['lines'], cat: Catalog, aliases: Map<string, Alias>): ScanLine[] {
  return read.map((l, i) => {
    const a = aliases.get(aliasNorm(l.description));
    const base = { line_no: i + 1, ...l, suggest_item_id: null, suggest_confidence: null };
    if (a) return { ...base, match_item_id: a.item_id, match_score: 1, match_source: 'alias' as const };
    const m = matchLine(l.description, cat.cands);
    return { ...base, match_item_id: m.item_id, match_score: m.score, match_source: m.item_id ? 'score' as const : null };
  });
}

export const SUGGEST_SYSTEM = `You match shop receipt lines to a guesthouse's stock items. You get "lines" (line_no, description) that could not be matched and "items" as [id, name] pairs. For each line, pick the ONE item id that is the same product, or null when none is. Never invent an id: use only ids from "items". Return JSON only: {"suggestions":[{"line_no":number,"item_id":string|null,"confidence":number}]} where confidence is 0 to 1.`;

/** About 60 tokens per open line plus 200, at most 4000. */
export const suggestTokens = (openLines: number) => Math.min(4000, 200 + 60 * openLines);

/** One model call for the lines still unmatched. A failure or a bad answer costs the suggestions only; an id outside the list is dropped. */
export async function addSuggestions(lines: ScanLine[], cat: Catalog, chat: (system: string, question: string, maxTokens: number) => Promise<string>): Promise<ScanLine[]> {
  const open = lines.filter((l) => !l.match_item_id);
  if (!open.length || !cat.cands.length) return lines;
  const names = new Map(cat.cands.map((c) => [c.item_id, c.names[0] ?? '']));
  try {
    const raw = await chat(SUGGEST_SYSTEM, JSON.stringify({ lines: open.map((l) => ({ line_no: l.line_no, description: l.description })), items: [...names].map(([id, n]) => [id, n]) }), suggestTokens(open.length));
    const parsed = JSON.parse(String(raw).replace(/^```json\s*|\s*```$/g, '').trim());
    const byNo = new Map<number, { id: string; conf: number }>();
    for (const s of Array.isArray(parsed?.suggestions) ? parsed.suggestions : []) {
      const no = Number(s?.line_no), id = typeof s?.item_id === 'string' ? s.item_id : null;
      if (id && names.has(id) && open.some((l) => l.line_no === no)) byNo.set(no, { id, conf: Math.round(clamp01(s?.confidence) * 100) / 100 });
    }
    return lines.map((l) => { const s = byNo.get(l.line_no); return s ? { ...l, suggest_item_id: s.id, suggest_confidence: s.conf } : l; });
  } catch (e) {
    console.warn('ocr_scan_suggest_failed', String(e).slice(0, 160));
    return lines;
  }
}

// ---- auto-save rule (PLAN rule 5 + F8) ----

export type AutoSave = { ok: true; lines: Array<Record<string, unknown>> } | { ok: false; reason: string };

/** Auto-save only when every line has an alias or a score >= 0.9 (an LLM suggestion never counts), no matched item sold in packs lacks a stored pack_factor (F8),
 *  the receipt is paid with a known method, and the line totals add up to the receipt total to the centavo. */
export function autoSaveCheck(lines: ScanLine[], x: Pick<Shaped, 'paid' | 'method' | 'total'>, cat: Catalog, aliases: Map<string, Alias>): AutoSave {
  if (!lines.length) return { ok: false, reason: 'no_lines' };
  if (x.paid !== true) return { ok: false, reason: 'not_paid' };
  if (!x.method) return { ok: false, reason: 'no_method' };
  if (x.total === null) return { ok: false, reason: 'no_total' };
  const post: Array<Record<string, unknown>> = [];
  let sum = 0;
  for (const l of lines) {
    if (!l.match_item_id) return { ok: false, reason: 'unmatched' };
    if (l.match_source !== 'alias' && !(l.match_source === 'score' && l.match_score >= AUTO_SAVE_SCORE)) return { ok: false, reason: 'low_score' };
    if (l.qty === null || l.line_total === null) return { ok: false, reason: 'missing_amount' };
    const alias = l.match_source === 'alias' ? aliases.get(aliasNorm(l.description)) : undefined;
    const upp = cat.upp.get(l.match_item_id) ?? null;
    // F8: an item bought in packs needs the learned pack size; a printed pack size with no learned factor is a guess about stock units, so a person decides.
    if (upp !== null && upp > 1 && !alias?.pack_factor) return { ok: false, reason: 'pack_unknown' };
    if (l.pack_size !== null && l.pack_size > 1 && !alias?.pack_factor) return { ok: false, reason: 'pack_unknown' };
    sum += cents(l.line_total);
    post.push({ line_no: l.line_no, kind: 'stock', item_id: l.match_item_id, packs: l.qty, pack_size: alias?.pack_factor ?? 1, line_total: l.line_total, remember: false });
  }
  if (sum !== cents(x.total)) return { ok: false, reason: 'sum_mismatch' };
  return { ok: true, lines: post };
}

// ---- limits and duplicates ----

const manilaDayStart = (now: number) => `${new Date(now + 8 * 3_600_000).toISOString().slice(0, 10)}T00:00:00+08:00`;

/** At most SCAN_DAILY_LIMIT scan uploads per user per Manila day (ML-08). A scan upload is a draft with receipt_sha256 not null in ANY status (cancelled and undone
 *  count) plus a failed read. A failed read leaves a file and no draft, so it is counted exactly from staff_upload_hashes (one row per upload, written best effort
 *  next to the upload): today's rows of this user whose path is no scan draft's receipt_path. Only receipts-bucket paths (property/user/file) count: upload-photo rows use
 *  other shapes. attach and extract uploads by the same user count too (stricter, never looser).
 *  A missing answer fails closed. Null = under the limit. */
export async function scanLimit(db: Db, propertyId: string, userId: string, now = Date.now()): Promise<Out | null> {
  const since = manilaDayStart(now);
  const [dr, up] = await Promise.all([
    db.from('inventory_receipt_drafts').select('receipt_path').eq('created_by', userId).not('receipt_sha256', 'is', null).gte('created_at', since).limit(500),
    db.from('staff_upload_hashes').select('path').eq('uploaded_by', userId).gte('created_at', since).limit(500),
  ]);
  if (dr.error || up.error || !Array.isArray(dr.data) || !Array.isArray(up.data)) { console.warn('ocr_scan_limit_check_failed', String(dr.error?.message ?? up.error?.message ?? 'no rows').slice(0, 120)); return out(500, { ok: false, error: 'load_failed' }); }
  const draftPaths = new Set((dr.data as Array<{ receipt_path: string }>).map((r) => r.receipt_path));
  const mine = `${propertyId}/${userId}/`;
  const failed = (up.data as Array<{ path: string }>).filter((r) => r.path.startsWith(mine) && !r.path.slice(mine.length).includes('/') && !draftPaths.has(r.path)).length;
  if (dr.data.length + failed >= SCAN_DAILY_LIMIT) return out(429, { ok: false, error: 'daily_limit' });
  return null;
}

/** F3: the same file (sha256) as a draft that is not cancelled or undone (an undone scan may be scanned again), or a non-void ledger row. Returns the 409 answer, null when new, or a 500 when the check could not run. */
export async function duplicateCheck(db: Db, propertyId: string, sha: string): Promise<Out | null> {
  const dr = await db.from('inventory_receipt_drafts').select('id').eq('property_id', propertyId).eq('receipt_sha256', sha).in('status', ['scan_review', 'scan_waiting', 'scan_posted']).limit(1);
  if (dr.error) { console.warn('ocr_scan_dup_check_failed', String(dr.error.message).slice(0, 120)); return out(500, { ok: false, error: 'load_failed' }); }
  if (dr.data?.length) return out(409, { ok: false, error: 'duplicate_receipt', draft_id: dr.data[0].id });
  const tx = await db.from('transactions').select('id').eq('property_id', propertyId).eq('ocr_raw->>receipt_sha256', sha).neq('status', 'void').limit(1);
  if (tx.error) { console.warn('ocr_scan_dup_check_failed', String(tx.error.message).slice(0, 120)); return out(500, { ok: false, error: 'load_failed' }); }
  if (tx.data?.length) return out(409, { ok: false, error: 'duplicate_receipt', transaction_id: tx.data[0].id });
  return null;
}

// ---- the handler ----

export type ScanDeps = {
  db: Db; propertyId: string; newId: () => string; toB64: (b: Uint8Array) => string;
  /** The vision read of the image or PDF: the parsed model answer (SCAN_PROMPT). Throws on a failed read. */
  read: (b64: string, mime: string) => Promise<unknown>;
  /** One text model call (JSON reply) for the suggestion step. */
  chat: (system: string, question: string, maxTokens: number) => Promise<string>;
  /** The caller's own token on the RPC (F12): the post function re-checks approve_payment for the caller. */
  callerRpc: (fn: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: { code?: string; message?: string } | null }>;
  now?: () => number;
  /** Test hook: the longest the suggestion step may run (default 40 s). */
  suggestCapMs?: number;
};

// deno-lint-ignore no-explicit-any
export async function scanHandler(body: any, who: { userId: string }, d: ScanDeps): Promise<Out> {
  const now = d.now ?? Date.now;
  const t0 = now();
  const f = decodeFile(body?.file_base64, body?.mime_type);
  if (!f.ok) return f.status === 413 ? out(413, { ok: false, error: 'file_too_large' }) : out(400, { ok: false, error: 'bad_type' });
  const sha = await sha256Hex(f.bytes);
  const dup = await duplicateCheck(d.db, d.propertyId, sha);
  if (dup) return dup;
  const lim = await scanLimit(d.db, d.propertyId, who.userId, now());
  if (lim) return lim;
  const path = receiptPath(d.propertyId, who.userId, f.ext, d.newId());
  const up = await d.db.storage.from(RECEIPTS_BUCKET).upload(path, f.bytes, { contentType: f.mime, upsert: false });
  if (up.error) { console.warn('ocr_scan_upload_failed', String(up.error.message).slice(0, 120)); return out(500, { ok: false, error: 'upload_failed' }); }
  await recordUploadHash(d.db, { path, sha256: sha, uploaded_by: who.userId }); // best effort: the same proof row attach writes
  const drop = () => d.db.storage.from(RECEIPTS_BUCKET).remove([path]).catch(() => {});

  let x: Shaped;
  try {
    x = shapeScan(await d.read(d.toB64(f.bytes), f.mime), now());
    if (!x.lines.length) throw new Error('no_lines_read'); // an unreadable file parses to an empty receipt: that is a failed read, not a draft
  } catch (e) {
    console.warn('ocr_scan_failed', String(e).slice(0, 300));
    // The file stays so the task can find it. A task failure never changes the 502 answer.
    try {
      const t = await d.db.rpc('system_task_open_v1', { p_property_id: d.propertyId, p_source_kind: 'receipt_scan_failed', p_source_ref: sha, p_title: 'Receipt scan could not be read',
        p_detail: `File ${path}. Uploaded by user ${who.userId}. The task opens once per file: find later tries in staff_upload_hashes, sha256 ${sha}.`, p_priority: 'normal' });
      if (t?.error) console.warn('ocr_scan_task_failed', String(t.error.message).slice(0, 120));
    } catch (te) { console.warn('ocr_scan_task_failed', String(te).slice(0, 120)); }
    return out(502, { ok: false, error: 'ocr_failed' });
  }

  const cat = await loadCatalog(d.db, d.propertyId);
  if (!cat) { await drop(); return out(500, { ok: false, error: 'load_failed' }); }
  const aliases = await loadAliases(d.db, d.propertyId, new Set(cat.upp.keys()));
  const built = buildLines(x.lines, cat, aliases);
  // ML-24: the suggestion step is optional. Skip it past 80 s; else cap it so the insert and the post still fit under the 150 s wall clock (20 s reserve).
  const elapsed = now() - t0;
  let lines = built;
  if (elapsed <= 80_000) {
    const cap = Math.min(d.suggestCapMs ?? 40_000, 150_000 - elapsed - 20_000);
    let timer: ReturnType<typeof setTimeout> | undefined;
    lines = await Promise.race([addSuggestions(built, cat, d.chat), new Promise<ScanLine[]>((r) => { timer = setTimeout(() => r(built), Math.max(cap, 0)); })]);
    clearTimeout(timer);
  }

  const { data: row, error } = await d.db.from('inventory_receipt_drafts').insert({
    property_id: d.propertyId, created_by: who.userId, receipt_path: path, receipt_sha256: sha, vendor: x.store, purchased_on: x.date, total: x.total, lines,
    status: 'scan_review', paid: x.paid, payment_method: x.method, card_last4: x.card_last4,
  }).select('id').single();
  if (error || !row) { console.warn('ocr_scan_insert_failed', String(error?.message).slice(0, 200)); await drop(); return out(500, { ok: false, error: 'insert_failed' }); }

  // ML-09: two taps at once both pass the duplicate check. The oldest non-cancelled draft with this hash keeps the receipt; the other cancels itself.
  const first = await d.db.from('inventory_receipt_drafts').select('id').eq('property_id', d.propertyId).eq('receipt_sha256', sha).in('status', ['scan_review', 'scan_waiting', 'scan_posted']).order('created_at', { ascending: true }).order('id', { ascending: true }).limit(1);
  if (first.error) console.warn('ocr_scan_race_check_failed', String(first.error.message).slice(0, 120));
  else if (first.data?.length && first.data[0].id !== row.id) {
    // The service role has no UPDATE on the drafts (L1 grants): cancel through the caller's own RPC (approve_payment, the same gate as scan).
    // The file goes only after the cancel succeeded; otherwise the draft keeps its receipt (the post refuses it as a duplicate anyway).
    // receipt_scan_cancel_v1 also purges scan drafts older than 30 days. That is intended housekeeping, not a part of this race path.
    const c = await d.callerRpc('receipt_scan_cancel_v1', { p_draft_id: row.id });
    // deno-lint-ignore no-explicit-any
    const cr = c.data as any;
    if (c.error || cr?.ok !== true) console.warn('ocr_scan_race_cancel_failed', String(c.error?.message ?? cr?.error ?? 'no_result').slice(0, 120));
    else await drop();
    return out(409, { ok: false, error: 'duplicate_receipt', draft_id: first.data[0].id });
  }

  const auto = autoSaveCheck(lines, x, cat, aliases);
  if (!auto.ok) return out(200, { ok: true, draft_id: row.id, auto_saved: false });
  const r = await d.callerRpc('receipt_scan_post_v1', {
    p_draft_id: row.id, p_lines: auto.lines, p_payment: { method: x.method, card_last4: x.card_last4, auto: true }, p_idempotency_key: `scan:auto:${row.id}`,
  });
  // deno-lint-ignore no-explicit-any
  const post = r.data as any;
  if (r.error || !post || post.ok !== true) { console.warn('ocr_scan_auto_failed', String(r.error?.message ?? post?.error ?? 'no_result').slice(0, 120)); return out(200, { ok: true, draft_id: row.id, auto_saved: false }); }
  return out(200, { ok: true, draft_id: row.id, auto_saved: true, post });
}
