// ocr-receipt — receipt OCR for the Cascade Smart Finance Layer.
// v14 (25 Dec 2026): the model is told today's date and a misread year is put right (facts.ts). Mode supply reads the order and parcel number and the pack size, keeps the photo's
//   hash, and matches a line to what a person confirmed for the same text before (receipt_item_aliases). Mode scan no longer saves by itself when receipt_lookalike_v1 finds an
//   earlier entry like it. Needs migration 20270207000000_receipt_stock_memory first.
// v13 (D-479): mode scan {file_base64, mime_type} (jpg, png, webp, pdf; approve_payment): priced read, alias + score + one LLM suggestion call, draft scan_review, auto-save through receipt_scan_post_v1 with the caller's token. Logic in scan.ts. vision.ts sends a PDF to OpenRouter as a file part.
// v12 (s134, D-405): expense receipts. New modes: sign {ids} (signed 300 s links, only pairs expense_receipt_paths_v1 returns for the caller) and attach {file_base64, mime_type, read?}
//   (store + sha256 + upload proof row + optional read, no ledger row). extract and attach also store a PDF (<= 5 MB, %PDF-, never read). extract/attach answers gain sha256 and
//   stock_hint. supply accepts receipt_path (own, exact-shape, existing object) in place of image_base64 and never removes that object. sign and the PDF branches run before the vision-key check.
//   The handlers for the new modes live in logic.ts (dependencies injected, logic.test.ts runs them with fakes).
// v11 (s110): body mode:"supply" {image_base64, mime_type} for cleaners and laundry (capability report_supply; every other mode keeps approve_payment). Stores the photo,
//   reads it with the same line_items prompt, matches each line to the active inventory_items (match.ts) and inserts ONE inventory_receipt_drafts row;
//   returns {ok, draft_id} only (no prices: staff read the draft through inventory_receipt_draft_v1). A failed read inserts nothing (502 ocr_failed).
// v10 (s89): STAFF ONLY. verify_jwt is true but the public anon key passes it, so every request now needs a signed-in owner/admin/finance
//   (requireStaffAccess approve_payment); the anon key gets 401/403. New body mode:"extract" {image_base64, mime_type} stores the photo at
//   expense-receipts/<property>/<user>/<uuid>.<ext>, reads it and returns {receipt_path, amount, date, vendor, category, line_items,
//   confidence} WITHOUT creating a transaction (the Manage hub saves via admin_save_transaction_v1 receipt_image_path). The category is
//   mapped to the live expense_categories list, which is also what the model is told. The old create path (image_path / image_base64
//   without mode) is unchanged behind the same staff check. The vision call is the shared cascade-core/vision.ts, which logs llm_usage.
// v8 (2026-09-16): structured line_items ({description, qty, unit_cost}) for
//   the purchase-report Telegram shortcut (PLAN-telegram-ops-shortcuts-and-rag-chatbot.md).
//   Image-only per the plan's explicit scope cut; add PDF only if it turns out
//   to matter in practice.
// v7 (2026-09-13): provider-agnostic + rotated key names + current model.
//   Receipt OCR had been failing since the 2026-09-12 key rotation and nobody
//   noticed, because a failure returns 502 and inserts nothing — a broken OCR
//   looks exactly like nobody sending receipts. Three faults stacked:
//     - GEMINI_BOT_KEY / GEMINI_API_KEY were rotated into
//       CASCADE_GEMINI_BOT_KEY; the old secrets still exist and return
//       API_KEY_INVALID.
//     - gemini-2.5-flash is refused for new callers in favour of
//       gemini-3.6-flash.
//     - the Gemini account's prepayment credits are depleted anyway.
//   So this now takes the same shape as verify-meter-photo: VISION_PROVIDER
//   chooses gemini or openrouter, and the estate already holds both keys.
// v6: gemini-2.5-flash + GEMINI_BOT_KEY + retry-with-backoff
//
// Input (POST JSON):
//   { image_path?: string,        // object path inside the expense-receipts bucket
//     image_base64?: string,      // OR raw base64 (no data: prefix)
//     mime_type?: string,         // required if image_base64 is used (default image/jpeg)
//     source?: 'ocr'|'manual',    // default 'ocr'
//     logged_by?: string,
//     telegram_chat_id?: number|string,  // if set AND skip_telegram_notify is false, posts a review notice
//     skip_telegram_notify?: boolean,    // true = caller handles Telegram reply (e.g. with confirm buttons)
//     notes?: string }
//
// extracted.line_items is now { description: string, qty: number|null, unit_cost: number|null }[]
// instead of flat description strings — the shape a purchase confirm-card needs to
// match against inventory_items per-line. This function still only writes a single
// expense row to `transactions`; matching line items to inventory_items and writing
// inventory_purchases is the caller's job (telegram-cassy's purchase-report tool, not built yet).

import { VISION_PROMPTS } from '../_shared/vision-prompts.ts';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { requireStaffAccess, staffAuthResponse, type StaffIdentity } from '../_shared/staff-auth.ts';
import { attachHandler, buildPrompt, decodeFile, decodeImage, formatLineItemsForNotes, gateAction, clamp01, isPdfMime, loadSlugs, mapCategory, normalizeLineItems, NO_HINT, receiptPath, signHandler, stockHintFor, storeUpload, supplyByPath, supplyLimit, supplyRow, shapeExtraction, validDate, type Deps } from './logic.ts';
// v9 (session 27): the vision call lives in cascade-core/vision.ts, shared with telegram-expense and
// upload-booking-receipt (booking PRD task 2). Same env contract; this file only parses.
import { scanHandler, SCAN_PROMPT } from './scan.ts';
import { SUPPLY_KEYS, withToday } from './facts.ts';
import { chatJson } from '../_shared/cascade-core/providers.ts';
import { VISION_PROVIDER as PROVIDER, hasVisionKey, bytesToBase64, visionExtractText } from '../_shared/cascade-core/vision.ts';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const ANON_KEY     = Deno.env.get('SUPABASE_ANON_KEY') ?? '';
const TG_TOKEN     = Deno.env.get('TELEGRAM_BOT_TOKEN') ?? '';

const PROPERTY_ID     = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
const RECEIPTS_BUCKET = 'expense-receipts';

const JSON_HEADERS = { 'Content-Type': 'application/json' };
const CORS = {
  'Access-Control-Allow-Origin': '*',
  // s90: supabase-js functions.invoke adds x-client-info (and newer builds the x-supabase-client-* headers); without them the browser drops the POST after the preflight
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-supabase-client-platform, x-supabase-client-platform-version, x-supabase-client-runtime, x-supabase-client-runtime-version, x-supabase-api-version',
  ...JSON_HEADERS,
};
function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), { status, headers: CORS });
}

async function tgSend(chatId: number | string, text: string): Promise<void> {
  if (!TG_TOKEN) return;
  await fetch(`https://api.telegram.org/bot${TG_TOKEN}/sendMessage`, {
    method: 'POST', headers: JSON_HEADERS,
    body: JSON.stringify({ chat_id: chatId, text, parse_mode: 'Markdown' }),
    signal: AbortSignal.timeout(15_000),
  }).catch(() => {});
}

const EXTRACTION_PROMPT = VISION_PROMPTS.expense_receipt.prompt as string; // text lives in _shared/vision-prompts.ts
const SUPPLY_PROMPT = EXTRACTION_PROMPT + SUPPLY_KEYS;

function parseExtraction(textOut: string): any {
  try {
    return JSON.parse(String(textOut).replace(/^```json\s*|\s*```$/g, '').trim());
  } catch {
    return { amount: null, currency: 'PHP', date: null, vendor: null,
             category_hint: 'other', line_items: [], confidence: 0 };
  }
}

async function extractReceipt(b64: string, mime: string, prompt = EXTRACTION_PROMPT): Promise<{ parsed: any; raw: string }> {
  const raw = await visionExtractText(withToday(prompt), b64, mime, 'Cascade Finance OCR');
  return { parsed: parseExtraction(raw), raw };
}


// s134: the real dependencies of the logic.ts handlers. `callerToken` is only for mode sign: the caller's own token goes to expense_receipt_paths_v1, the service role only signs what it returned.
// deno-lint-ignore no-explicit-any
function buildDeps(db: any, callerToken?: string): Deps {
  const caller = callerToken && ANON_KEY
    ? createClient(SUPABASE_URL, ANON_KEY, { global: { headers: { Authorization: `Bearer ${callerToken}` } }, auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } })
    : null;
  return {
    db, propertyId: PROPERTY_ID, newId: () => crypto.randomUUID(), toB64: bytesToBase64,
    read: hasVisionKey() ? async (b64, mime, slugs) => (await extractReceipt(b64, mime, slugs ? buildPrompt(EXTRACTION_PROMPT, slugs) : SUPPLY_PROMPT)).parsed : null,
    callerRpc: async (fn, args) => {
      if (!caller) return { data: null, error: { message: 'caller_client_unavailable' } };
      try { const r = await caller.rpc(fn, args); return { data: r.data, error: r.error }; }
      catch (e) { return { data: null, error: { message: String(e).slice(0, 100) } }; }
    },
    signUrl: async (bucket, path, seconds) => { // the link is returned to the caller and never logged
      const r = await db.storage.from(bucket).createSignedUrl(path, seconds);
      return r.error || !r.data?.signedUrl ? null : String(r.data.signedUrl);
    },
  };
}

// s89 mode "extract": keep the photo in expense-receipts and read it, but create NO transaction. The Manage hub pre-fills its form from this
// and saves through admin_save_transaction_v1 (receipt_image_path). A failed read still returns the stored path so the receipt can be attached by hand.
// deno-lint-ignore no-explicit-any
async function extractMode(body: any, who: StaffIdentity): Promise<Response> {
  const img = decodeFile(body.image_base64 ?? body.file_base64, body.mime_type); // s134: a PDF is stored too (never read); the old no-mode path below still answers 415 for one
  if (!img.ok) return json({ ok: false, error: img.error }, img.status);
  const db = createClient(SUPABASE_URL, SERVICE_ROLE);
  const st = await storeUpload(img, who, buildDeps(db));
  if (!st.ok) return json(st.out.body, st.out.status);
  const path = st.path;
  // best effort here (the Add sheet keeps working if the proof row fails); hash_recorded tells the app whether the file can be attached to a saved expense
  const proof = { sha256: st.sha256, mime: img.mime, hash_recorded: st.hashOk };
  if (img.pdf) return json({ ok: true, receipt_path: path, amount: null, date: null, vendor: null, category: null, line_items: [], confidence: 0, raw: null, unread: 'pdf', stock_hint: NO_HINT, ...proof });
  const slugs = await loadSlugs(db, PROPERTY_ID);
  try {
    const r = await extractReceipt(bytesToBase64(img.bytes), img.mime, buildPrompt(EXTRACTION_PROMPT, slugs));
    const x = shapeExtraction(r.parsed, new Set(slugs));
    return json({ ok: true, receipt_path: path, amount: x.amount, date: x.date, ...(x.date_read ? { date_read: x.date_read } : {}), vendor: x.vendor, category: x.category, line_items: x.line_items, confidence: x.confidence, raw: r.parsed, stock_hint: await stockHintFor(db, PROPERTY_ID, x.line_items), ...proof });
  } catch (e) {
    console.warn('ocr_extract_failed', String(e).slice(0, 300));
    return json({ ok: false, error: 'ocr_failed', receipt_path: path, sha256: st.sha256, hash_recorded: st.hashOk }, 502);
  }
}

// s110 mode "supply": a cleaner or laundry staff photographs a supply receipt; the lines are matched to stock and held as a draft the app reviews.
// Prices stay server-side in the draft (D-330); the response is the draft id and nothing else.
// deno-lint-ignore no-explicit-any
async function supplyMode(body: any, who: StaffIdentity): Promise<Response> {
  // s134: a receipt_path (and no image_base64) continues a scan made in Expenses; the object is never removed on that path.
  if (!body.image_base64 && body.receipt_path !== undefined) {
    const o = await supplyByPath(body, who, buildDeps(createClient(SUPABASE_URL, SERVICE_ROLE)));
    return json(o.body, o.status);
  }
  const img = decodeImage(body.image_base64, body.mime_type);
  if (!img.ok) return json({ ok: false, error: img.error }, img.status);
  const db = createClient(SUPABASE_URL, SERVICE_ROLE);
  // At most SUPPLY_DAILY_LIMIT drafts per user per Manila day (one vision read each); a failed read inserts nothing, so it is not counted.
  const lim = await supplyLimit(db, who.userId);
  if (lim) return json(lim.body, lim.status);
  const path = receiptPath(PROPERTY_ID, who.userId, img.ext, crypto.randomUUID());
  const up = await db.storage.from(RECEIPTS_BUCKET).upload(path, img.bytes, { contentType: img.mime, upsert: false });
  if (up.error) { console.warn('ocr_supply_upload_failed', up.error.message); return json({ ok: false, error: 'upload_failed' }, 500); }
  let ins: Record<string, unknown> | null;
  try {
    ins = await supplyRow(db, PROPERTY_ID, who.userId, path, img.bytes, (await extractReceipt(bytesToBase64(img.bytes), img.mime, SUPPLY_PROMPT)).parsed); // D-330: no price in the text a cleaner can read; unit_cost stays in its own field
  } catch (e) {
    console.warn('ocr_supply_failed', String(e).slice(0, 300));
    await db.storage.from(RECEIPTS_BUCKET).remove([path]).catch(() => {}); // nothing refers to the photo
    return json({ ok: false, error: 'ocr_failed' }, 502);
  }
  if (!ins) return json({ ok: false, error: 'load_failed' }, 500);
  const { data: row, error } = await db.from('inventory_receipt_drafts').insert(ins).select('id').single();
  if (error || !row) {
    console.warn('ocr_supply_insert_failed', String(error?.message).slice(0, 200));
    await db.storage.from(RECEIPTS_BUCKET).remove([path]).catch(() => {}); // no draft refers to the photo
    return json({ ok: false, error: 'insert_failed' }, 500);
  }
  return json({ ok: true, draft_id: row.id });
}

Deno.serve(withObservability({ functionName: 'ocr-receipt', route: 'finance' }, async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405);
  // The body is read first only to learn the mode, so the gate can differ per mode; a body that is not JSON is judged by the strict gate.
  // deno-lint-ignore no-explicit-any
  let body: any = null;
  try { body = await req.json(); } catch { /* answered below, after the gate */ }
  // s89: staff only. verify_jwt lets the public anon key through, so check the signed-in user for this property: report_supply for mode supply, approve_payment (owner/admin/finance) for the rest.
  let who: StaffIdentity;
  try { who = await requireStaffAccess(req, gateAction(body), PROPERTY_ID); }
  catch (e) { const r = staffAuthResponse(e, CORS); if (r) return r; throw e; }
  // s134 (R9): sign, attach and a PDF extract never call the vision model, so they run before the key check and work with no key configured.
  if (body && typeof body === 'object') {
    if (body.mode === 'sign') { const o = await signHandler(body, buildDeps(createClient(SUPABASE_URL, SERVICE_ROLE), who.accessToken)); return json(o.body, o.status); }
    if (body.mode === 'attach') { const o = await attachHandler(body, who, buildDeps(createClient(SUPABASE_URL, SERVICE_ROLE))); return json(o.body, o.status); }
    if (body.mode === 'extract' && isPdfMime(body.mime_type)) return await extractMode(body, who);
  }
  if (!hasVisionKey()) {
    return json({ error: `no API key for VISION_PROVIDER=${PROVIDER}` }, 500);
  }
  if (body === null || typeof body !== 'object') return json({ error: 'invalid_json' }, 400);

  if (body.mode === 'extract') return await extractMode(body, who);
  if (body.mode === 'supply') return await supplyMode(body, who);
  if (body.mode === 'scan') {
    const db = createClient(SUPABASE_URL, SERVICE_ROLE);
    const base = buildDeps(db, who.accessToken);
    const o = await scanHandler(body, who, {
      db, propertyId: PROPERTY_ID, newId: base.newId, toB64: bytesToBase64,
      read: async (b64, mime) => parseExtraction(await visionExtractText(withToday(SCAN_PROMPT), b64, mime, 'Cascade Receipt Scan')),
      chat: (system, question, maxTokens) => chatJson({ system, history: [], question, title: 'Cascade Receipt Match', temperature: 0, maxTokens, timeoutMs: 40_000 }),
      callerRpc: base.callerRpc,
    });
    return json(o.body, o.status);
  }

  const imagePath: string | null = body.image_path ? String(body.image_path) : null;
  const imageB64In: string | null = body.image_base64 ? String(body.image_base64) : null;
  const source = body.source === 'manual' ? 'manual' : 'ocr';
  const loggedBy = body.logged_by ? String(body.logged_by) : null;
  const tgChat = body.telegram_chat_id ?? null;
  const skipTgNotify = body.skip_telegram_notify === true;
  const extraNotes = body.notes ? String(body.notes).trim() : null;

  const db = createClient(SUPABASE_URL, SERVICE_ROLE);

  let b64: string;
  let mime = String(body.mime_type ?? 'image/jpeg');
  try {
    if (imageB64In) {
      b64 = imageB64In;
    } else if (imagePath) {
      const { data: blob, error } = await db.storage.from(RECEIPTS_BUCKET).download(imagePath);
      if (error || !blob) return json({ error: 'image_download_failed', detail: error?.message }, 404);
      mime = blob.type || mime;
      b64 = bytesToBase64(new Uint8Array(await blob.arrayBuffer()));
    } else {
      return json({ error: 'image_path_or_image_base64_required' }, 400);
    }
  } catch (e) {
    return json({ error: 'image_load_error', detail: String(e) }, 500);
  }

  if (mime === 'application/pdf') {
    return json({ error: 'pdf_not_supported_inline', hint: 'Send a photo of the receipt instead.' }, 415);
  }

  let extracted: any;
  try {
    const r = await extractReceipt(b64, mime);
    extracted = r.parsed;
  } catch (e) {
    const credit = String(e).includes('credit_exhausted'); // s115: calm line, not raw provider JSON
    if (tgChat && !skipTgNotify) await tgSend(tgChat, credit ? '⚠️ Receipt reading is paused for now. Please enter this one by hand.' : `⚠️ Receipt OCR failed: ${String(e).slice(0, 150)}`);
    return json({ error: 'ocr_failed', detail: credit ? 'credit_exhausted' : String(e) }, 502);
  }

  const { data: cats } = await db.from('expense_categories')
    .select('slug').eq('property_id', PROPERTY_ID).eq('is_active', true);
  const validSlugs = new Set((cats ?? []).map((c: any) => c.slug));

  const amount = Number(extracted.amount);
  const grossAmount = isFinite(amount) && amount > 0 ? amount : 0;
  const category = mapCategory(extracted.category_hint, validSlugs);
  const confidence = clamp01(extracted.confidence);
  const txnDate = validDate(extracted.date);
  const vendor = extracted.vendor ? String(extracted.vendor).slice(0, 200) : null;
  const lineItems = normalizeLineItems(extracted.line_items);

  const notesParts = [extraNotes, formatLineItemsForNotes(lineItems)].filter(Boolean);

  const insertRow: Record<string, unknown> = {
    property_id: PROPERTY_ID,
    txn_type: 'expense',
    category,
    status: 'pending_review',
    source,
    gross_amount: grossAmount,
    payee_name: vendor,
    receipt_image_path: imagePath,
    ocr_confidence: confidence,
    ocr_raw: { ...extracted, line_items: lineItems },
    logged_by: loggedBy,
    notes: notesParts.length ? notesParts.join(' | ') : null,
  };
  if (txnDate) insertRow.transaction_date = txnDate;

  const { data: row, error: insErr } = await db.from('transactions')
    .insert(insertRow).select('id').single();
  if (insErr || !row) return json({ error: 'insert_failed', detail: insErr?.message }, 500);

  const refCode = row.id.slice(0, 8).toUpperCase();

  if (tgChat && !skipTgNotify) {
    const pct = Math.round(confidence * 100);
    const flag = confidence < 0.6 ? '⚠️ low confidence — please verify' : '';
    await tgSend(tgChat, [
      `🧾 *Receipt read — pending review*`,
      `₱${grossAmount.toLocaleString()} · ${category}`,
      ...(vendor ? [`🏷️ ${vendor}`] : []),
      ...(txnDate ? [`📅 ${txnDate}`] : []),
      `🎯 Confidence: ${pct}% ${flag}`.trim(),
      `🔖 Ref: ${refCode}`,
      ``,
      `_Confirm or correct it in the finance dashboard._`,
    ].join('\n'));
  }

  return json({
    ok: true,
    transaction_id: row.id,
    ref: refCode,
    status: 'pending_review',
    ocr_confidence: confidence,
    extracted: { amount: grossAmount, category, vendor, date: txnDate, line_items: lineItems },
  });
}));
