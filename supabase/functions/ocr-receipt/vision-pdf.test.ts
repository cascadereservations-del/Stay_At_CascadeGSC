// deno test --no-check ocr-receipt/vision-pdf.test.ts  (from supabase/functions). D-479: the request body a PDF makes for each provider (fetch is mocked; no live call).
import { assertEquals } from 'jsr:@std/assert@1';

Deno.env.set('CASCADE_GEMINI_BOT_KEY', 'test-gemini');
Deno.env.set('CASCADE_OPENROUTER_BOT_KEY', 'test-openrouter');
Deno.env.delete('VISION_PROVIDER');
const orMod = await import('../_shared/cascade-core/vision.ts?or');
Deno.env.set('VISION_PROVIDER', 'gemini');
const gemMod = await import('../_shared/cascade-core/vision.ts?gem');
Deno.env.delete('VISION_PROVIDER');

const realFetch = globalThis.fetch;
async function capture(run: () => Promise<string>): Promise<{ url: string; body: any }> {
  let seen = { url: '', body: null as any };
  globalThis.fetch = ((input: string | URL | Request, init?: RequestInit) => {
    seen = { url: String(input), body: JSON.parse(String(init?.body)) };
    return Promise.resolve(new Response(JSON.stringify({ choices: [{ message: { content: '{}' } }], candidates: [{ content: { parts: [{ text: '{}' }] } }] }), { status: 200 }));
  }) as typeof fetch;
  try { await run(); } finally { globalThis.fetch = realFetch; }
  return seen;
}

Deno.test('OpenRouter: a PDF is a file part with a data URL, an image stays image_url', async () => {
  const pdf = await capture(() => orMod.visionExtractText('p', 'JVBERi0=', 'application/pdf'));
  assertEquals(pdf.url.includes('openrouter.ai'), true);
  assertEquals(pdf.body.messages[0].content[1], { type: 'file', file: { filename: 'receipt.pdf', file_data: 'data:application/pdf;base64,JVBERi0=' } });
  const img = await capture(() => orMod.visionExtractText('p', '/9j/', 'image/jpeg'));
  assertEquals(img.body.messages[0].content[1], { type: 'image_url', image_url: { url: 'data:image/jpeg;base64,/9j/' } });
});

Deno.test('Gemini: a PDF is inline_data with the PDF mime type', async () => {
  const r = await capture(() => gemMod.visionExtractText('p', 'JVBERi0=', 'application/pdf'));
  assertEquals(r.url.includes('generativelanguage'), true);
  assertEquals(r.body.contents[0].parts[1], { inline_data: { mime_type: 'application/pdf', data: 'JVBERi0=' } });
});
