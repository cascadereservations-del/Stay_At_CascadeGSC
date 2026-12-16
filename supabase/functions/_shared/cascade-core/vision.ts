// cascade-core vision (session 27, booking PRD task 2 — the OCR merge). One image-to-JSON call
// shared by ocr-receipt, telegram-expense and upload-booking-receipt. Same env contract as before
// (D-090, D-222): VISION_PROVIDER first (default openrouter), the other provider when it refuses (Gemini only if VISION_GEMINI_FALLBACK=1; after an OpenRouter 402 never, it throws credit_exhausted:); VISION_MODEL
// overrides the model for either; keys CASCADE_GEMINI_BOT_KEY / CASCADE_OPENROUTER_BOT_KEY only - the two model keys
// this project uses (01-FACTS). Returns the raw model text; callers parse — their JSON shapes differ.
import { recordUsage } from './usage.ts';
const env = (k: string) => Deno.env.get(k) ?? '';
export const VISION_PROVIDER = (env('VISION_PROVIDER') || 'openrouter').toLowerCase(); // D-222: OpenRouter primary
// D-204.3: CASCADE_GEMINI_BOT_KEY only. The bare GEMINI_BOT_KEY / GEMINI_API_KEY no longer authenticate and the bare
// GEMINI_BOT_KEY belongs to another project (providers.ts), so a fallback could only drain it or fail late.
const GEMINI_KEY = env('CASCADE_GEMINI_BOT_KEY');
const OPENROUTER_KEY = env('CASCADE_OPENROUTER_BOT_KEY');
const GEMINI_MODEL = env('VISION_MODEL') || 'gemini-3.6-flash';
const OPENROUTER_MODEL = env('VISION_MODEL') || 'google/gemini-3.6-flash';
const JSON_H = { 'Content-Type': 'application/json' };

export const hasVisionKey = () => !!GEMINI_KEY || !!OPENROUTER_KEY;

export function bytesToBase64(bytes: Uint8Array): string {
  let bin = '';
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}

// Retry on 429 / 503 with linear backoff (the shape ocr-receipt v6 had).
export async function visionFetch(url: string, init: RequestInit, tries = 3): Promise<Response> {
  for (let i = 0; i < tries; i++) {
    const res = await fetch(url, init);
    if (res.ok || (res.status !== 429 && res.status !== 503)) return res;
    if (i < tries - 1) await new Promise((r) => setTimeout(r, 800 * (i + 1)));
  }
  return fetch(url, init);
}

/** Send one image + prompt; returns the model's text (expected JSON). VISION_PROVIDER (default openrouter, D-222) is
 *  tried first; the other provider is the fallback when the first has no key or refuses - the order providers.ts uses
 *  for text. */
// 2026-09-24 (BRIEF-ai-quality-framework): image reads sent no X-Title and logged no llm_usage, so their cost was invisible.
export async function visionExtractText(prompt: string, image: Uint8Array | string, mime: string, title = 'Cascade Reader'): Promise<string> {
  const b64 = typeof image === 'string' ? image : bytesToBase64(image);
  const orFirst = VISION_PROVIDER === 'openrouter';
  const [first, second] = orFirst ? [viaOpenRouter, viaGemini] : [viaGemini, viaOpenRouter];
  const [firstKey, secondKey] = orFirst ? [OPENROUTER_KEY, GEMINI_KEY] : [GEMINI_KEY, OPENROUTER_KEY];
  // s115 (API-COST-AUDIT rec 3, 5): Gemini answered 402 on 203/203 calls in 60 days, so it is opt-in (VISION_GEMINI_FALLBACK=1) and a 402 never tries the other provider.
  const secondOk = !orFirst || env('VISION_GEMINI_FALLBACK') === '1';
  const is402 = (e: unknown) => /(?:openrouter|gemini)_402\b/.test(String(e));
  const credit = (e: unknown) => new Error(`credit_exhausted: ${String(e instanceof Error ? e.message : e).slice(0, 200)}`);
  const callSecond = async () => { try { return await second(prompt, b64, mime, title); } catch (e2) { throw is402(e2) ? credit(e2) : e2; } };
  if (!firstKey) { if (!secondOk) throw new Error('CASCADE_OPENROUTER_BOT_KEY not set'); return await callSecond(); }
  try {
    return await first(prompt, b64, mime, title);
  } catch (e) {
    // A 402 from OpenRouter stops here (the fallback would be the Gemini that answers 402); a Gemini-primary 402 still tries OpenRouter.
    if (orFirst && is402(e)) throw credit(e);
    if (!secondKey || !secondOk) throw is402(e) ? credit(e) : e;
    console.warn('vision_fallback', JSON.stringify({ to: orFirst ? 'gemini' : 'openrouter', error: String(e).slice(0, 200) }));
    return await callSecond();
  }
}

// D-479: a PDF goes to OpenRouter as a `file` content part (docs: openrouter.ai/docs/guides/overview/multimodal/pdfs); an image stays an image_url part. Gemini's inline_data takes the PDF mime unchanged.
export const openRouterFilePart = (b64: string, mime: string) => mime === 'application/pdf'
  ? { type: 'file', file: { filename: 'receipt.pdf', file_data: `data:application/pdf;base64,${b64}` } }
  : { type: 'image_url', image_url: { url: `data:${mime};base64,${b64}` } };

async function viaOpenRouter(prompt: string, b64: string, mime: string, title = 'Cascade Reader'): Promise<string> {
  if (!OPENROUTER_KEY) throw new Error('CASCADE_OPENROUTER_BOT_KEY not set');
  const row = { provider: 'openrouter' as const, model: OPENROUTER_MODEL, title, tier: 'vision' };
  const res = await visionFetch('https://openrouter.ai/api/v1/chat/completions', {
    method: 'POST', headers: { ...JSON_H, Authorization: `Bearer ${OPENROUTER_KEY}`, 'X-Title': title },
    body: JSON.stringify({ model: OPENROUTER_MODEL, temperature: 0, response_format: { type: 'json_object' },
      messages: [{ role: 'user', content: [{ type: 'text', text: prompt }, openRouterFilePart(b64, mime)] }] }),
    signal: AbortSignal.timeout(55_000),
  }).catch((e) => { recordUsage({ ...row, ok: false, error: `openrouter_${e?.name ?? 'fetch_error'}` }); throw e; });
  const raw = await res.json().catch((e) => { recordUsage({ ...row, ok: false, error: `openrouter_${res.status}_unreadable` }); throw e; });
  if (!res.ok) { recordUsage({ ...row, ok: false, error: `openrouter_${res.status}` }); throw new Error(`openrouter_${res.status}: ${JSON.stringify(raw).slice(0, 300)}`); }
  const u = raw?.usage; recordUsage({ ...row, model: raw?.model ?? OPENROUTER_MODEL, input: u?.prompt_tokens, output: u?.completion_tokens, cost_usd: u?.cost });
  return raw?.choices?.[0]?.message?.content ?? '';
}

async function viaGemini(prompt: string, b64: string, mime: string, title = 'Cascade Reader'): Promise<string> {
  if (!GEMINI_KEY) throw new Error('CASCADE_GEMINI_BOT_KEY not set');
  const row = { provider: 'gemini' as const, model: GEMINI_MODEL, title, tier: 'vision' };
  const res = await visionFetch(`https://generativelanguage.googleapis.com/v1beta/models/${GEMINI_MODEL}:generateContent?key=${GEMINI_KEY}`, {
    method: 'POST', headers: JSON_H,
    body: JSON.stringify({ contents: [{ parts: [{ text: prompt }, { inline_data: { mime_type: mime, data: b64 } }] }], generationConfig: { temperature: 0, response_mime_type: 'application/json' } }),
    signal: AbortSignal.timeout(55_000),
  }).catch((e) => { recordUsage({ ...row, ok: false, error: `gemini_${e?.name ?? 'fetch_error'}` }); throw e; });
  const raw = await res.json().catch((e) => { recordUsage({ ...row, ok: false, error: `gemini_${res.status}_unreadable` }); throw e; });
  if (!res.ok) { recordUsage({ ...row, ok: false, error: `gemini_${res.status}` }); throw new Error(`gemini_${res.status}: ${JSON.stringify(raw).slice(0, 300)}`); }
  const u = raw?.usageMetadata; recordUsage({ ...row, input: u?.promptTokenCount, output: u?.candidatesTokenCount });
  // deno-lint-ignore no-explicit-any
  return raw?.candidates?.[0]?.content?.parts?.map((p: any) => p.text).join('') ?? '';
}

/** Lenient JSON parse of a model reply (strips a ```json fence); returns fallback when unparsable. */
export function parseModelJson<T>(text: string, fallback: T): T {
  try { return JSON.parse(String(text).replace(/^```json\s*|\s*```$/g, '').trim()) as T; } catch { return fallback; }
}
