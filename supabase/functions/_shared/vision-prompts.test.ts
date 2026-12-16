// Phase B M3 (lane BW2): the prompt registry moved texts, it must not change them. The hashes below were taken from the constants
// at base 3415c56 BEFORE the move (LF line endings), so a one-character edit to any prompt fails here.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { telegramReceiptPrompt, VISION_PROMPTS, type VisionPromptId } from './vision-prompts.ts';
import { GUEST_PROMPT } from '../telegram-expense/guest.ts';
import { READ_PROMPT } from '../staff-guest-details/logic.ts';
import { PASS1_PROMPT, PASS2_PROMPT } from '../guest-reply-draft/R_transcribe.ts';
import { PAYMENT_PROMPT } from './receipt-ocr.ts';
import { PROOF_PROMPT } from './cascade-core/staffpay.ts';
import { FACE_PROMPT } from '../id-face-locate/logic.ts';

async function sha(s: string): Promise<string> {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s.replace(/\r\n/g, '\n')));
  return Array.from(new Uint8Array(d), (b) => b.toString(16).padStart(2, '0')).join('');
}

const OLD = {
  GUEST_PROMPT: '7865cc0f0bcfc4ea3fc1024e26d0fadb2c0d6880952452b19685539c92e84ad9',
  READ_PROMPT: '8c7d82ae777511d295550d37034a993a5ca12de3c7b8a4fa7512c8dda98687b8',
  TRANSCRIBE_PROMPT: '77ad6aa46b64f93df0ee17b1098f3a55372f80691291ddeb6f9dc24ad7a895b8', // telegram-cassy/draft.ts
  PASS1_PROMPT: '77ad6aa46b64f93df0ee17b1098f3a55372f80691291ddeb6f9dc24ad7a895b8', // same string as TRANSCRIBE_PROMPT
  PASS2_PROMPT: 'c20c4e081753d873945c9e2343c24f7cd930fa86896fa924e883bf3a7a066f7d',
  PAYMENT_PROMPT: 'c78aff1e18aee834d19889cf6c76d0e3c1ba41fade06d7b590995b6fee97b3c2',
  EXTRACTION_PROMPT: 'c85efbe8116f685a58f97dde9e37f80be4a66d4faf3708d1538b918eef51d028', // ocr-receipt/index.ts
  PROOF_PROMPT: 'a6d41e5f777a51de11273d3a91aa35c63289a70e710c57ee1a122abfdcec32ad',
  FACE_PROMPT: 'e0ee5dee4fe71978f0d5a654d0e0a368b33f1f9b83cd5b4121ab31ffc6433cc7',
  // buildGeminiPrompt('supplies', ['supplies','loan']) and buildGeminiPrompt('', []): union text as categoryUnion() returns it
  BUILD_hint: '089376b9fffdc77d98eaeb037a3c7c6255876a28019fabee8cb5483305e831d4',
  BUILD_nohint: '2e136d2b6a8944a4e9a27eb911658458d3ae791e81be5029906d97bacbcd4f50',
};
const DEFAULT_UNION = '"supplies"|"utilities"|"cleaning"|"maintenance"|"repairs"|"platform_fees"|"other"';

Deno.test('registry texts hash to the old constants (no prompt text changed)', async () => {
  const P = VISION_PROMPTS;
  assertEquals(await sha(P.id.prompt as string), OLD.GUEST_PROMPT);
  assertEquals(await sha(P.guest_chat_details.prompt as string), OLD.READ_PROMPT);
  assertEquals(await sha(P.chat_transcript.prompt as string), OLD.TRANSCRIBE_PROMPT);
  assertEquals(await sha(P.chat_transcript.prompt as string), OLD.PASS1_PROMPT);
  assertEquals(await sha(P.chat_transcript.variants!.retry as string), OLD.PASS2_PROMPT);
  assertEquals(await sha(P.payment_proof.prompt as string), OLD.PAYMENT_PROMPT);
  assertEquals(await sha(P.expense_receipt.prompt as string), OLD.EXTRACTION_PROMPT);
  assertEquals(await sha(P.staff_pay_proof.prompt as string), OLD.PROOF_PROMPT);
  assertEquals(await sha(P.face_box.prompt as string), OLD.FACE_PROMPT);
  const b = P.expense_receipt.variants!.telegram as typeof telegramReceiptPrompt;
  assertEquals(await sha(b('supplies', '"supplies"|"loan"')), OLD.BUILD_hint);
  assertEquals(await sha(b('', DEFAULT_UNION)), OLD.BUILD_nohint);
});

Deno.test('old exported names are re-exports of the registry text', async () => {
  assertEquals(await sha(GUEST_PROMPT), OLD.GUEST_PROMPT);
  assertEquals(await sha(READ_PROMPT), OLD.READ_PROMPT);
  assertEquals(await sha(PASS1_PROMPT), OLD.PASS1_PROMPT);
  assertEquals(await sha(PASS2_PROMPT), OLD.PASS2_PROMPT);
  assertEquals(await sha(PAYMENT_PROMPT), OLD.PAYMENT_PROMPT);
  assertEquals(await sha(PROOF_PROMPT), OLD.PROOF_PROMPT);
  assertEquals(await sha(FACE_PROMPT), OLD.FACE_PROMPT);
});

Deno.test('every entry has its own id and no title appears twice', () => {
  const seen = new Map<string, string>();
  for (const [id, p] of Object.entries(VISION_PROMPTS)) {
    assertEquals(p.id, id as VisionPromptId);
    for (const [door, t] of Object.entries(p.titles)) {
      assert(!seen.has(t), `title "${t}" is used by ${seen.get(t)} and ${id}.${door}`);
      seen.set(t, `${id}.${door}`);
    }
  }
  assertEquals(seen.size, 12);
});

// Titles of image reads that are NOT part of the guest-flow registry (plan 2.1: left alone). Anything else must be registered.
const OUT_OF_REGISTRY = new Set(['Cascade Ops Reader', 'Cascade Count Sheet', 'Cascade Power Watch', 'Cascade Receipt Scan']);

async function* walk(dir: URL): AsyncGenerator<URL> {
  for await (const e of Deno.readDir(dir)) {
    if (e.name === 'node_modules') continue;
    const u = new URL(e.name + (e.isDirectory ? '/' : ''), dir);
    if (e.isDirectory) yield* walk(u);
    else if (e.name.endsWith('.ts') && !e.name.endsWith('.test.ts')) yield u;
  }
}

/** The text of argument `index` of every `name(...)` call in `src` (balanced parentheses, top-level commas, strings skipped). */
function callArgs(src: string, name: string, index: number): string[] {
  const out: string[] = [];
  let at = 0;
  while ((at = src.indexOf(name + '(', at)) >= 0) {
    const before = src.slice(Math.max(0, at - 9), at);
    at += name.length + 1;
    if (/function\s$/.test(before) || /[\w$.]$/.test(src.slice(Math.max(0, at - name.length - 2), at - name.length - 1))) continue; // a definition or x.name(
    let depth = 1, i = at, arg = 0, start = at;
    const args: string[] = [];
    for (; i < src.length && depth > 0; i++) {
      const c = src[i];
      if (c === "'" || c === '"' || c === '`') { const q = c; for (i++; i < src.length && src[i] !== q; i++) if (src[i] === '\\') i++; continue; }
      if (c === '(' || c === '[' || c === '{') depth++;
      else if (c === ')' || c === ']' || c === '}') { depth--; if (depth === 0) args.push(src.slice(start, i)); }
      else if (c === ',' && depth === 1) { args.push(src.slice(start, i)); start = i + 1; arg++; }
    }
    if (args[index]?.trim()) out.push(args[index].trim()); // a trailing comma leaves an empty last segment: not an argument
  }
  return out;
}

Deno.test('every literal title passed to visionExtractText / readReceipt is in the registry (or the named out-of-registry list)', async () => {
  const registry = new Set(Object.values(VISION_PROMPTS).flatMap((p) => Object.values(p.titles)));
  const root = new URL('../', import.meta.url);
  const found: { file: string; title: string }[] = [];
  for await (const u of walk(root)) {
    const src = await Deno.readTextFile(u);
    if (!src.includes('visionExtractText(') && !src.includes('readReceipt(')) continue;
    const args = [...callArgs(src, 'visionExtractText', 3), ...callArgs(src, 'readReceipt', 2)];
    for (const a of args) {
      let lits = [...a.matchAll(/'([^']*)'|"([^"]*)"/g)].map((m) => m[1] ?? m[2]);
      if (!lits.length && /^[A-Za-z_$][\w$]*$/.test(a)) { // a named constant in the same file
        const m = new RegExp(`const\\s+${a.replace(/\$/g, '\\$')}\\s*=\\s*'([^']*)'`).exec(src);
        if (m) lits = [m[1]];
      }
      for (const t of lits) found.push({ file: u.pathname.split('/functions/')[1] ?? u.pathname, title: t });
    }
  }
  assert(found.length >= 12, `scan found only ${found.length} titled calls: ${JSON.stringify(found)}`);
  const stray = found.filter((f) => !registry.has(f.title) && !OUT_OF_REGISTRY.has(f.title));
  assertEquals(stray, [], 'titles missing from VISION_PROMPTS');
  // The two titles that drive an hourly cap keep their text (plan 2.1 rule 3).
  assertEquals(VISION_PROMPTS.guest_chat_details.titles.staff, 'Cascade Guest Details');
  assertEquals(VISION_PROMPTS.payment_proof.titles.staff, 'Cascade Staff Proof');
  // Every registry title is used by some call, so a renamed call site cannot leave a dead registry title behind.
  const used = new Set(found.map((f) => f.title));
  const dead = [...registry].filter((t) => !used.has(t));
  assertEquals(dead, [], 'registry titles no call site uses');
});

Deno.test('every visionExtractText call passes a title (no silent fall-back to the default title)', async () => {
  const root = new URL('../', import.meta.url);
  const missing: string[] = [];
  for await (const u of walk(root)) {
    const src = await Deno.readTextFile(u);
    if (!src.includes('visionExtractText(')) continue;
    const calls = callArgs(src, 'visionExtractText', 0).length, titled = callArgs(src, 'visionExtractText', 3).length;
    if (calls !== titled) missing.push(`${u.pathname.split('/functions/')[1] ?? u.pathname}: ${calls - titled} call(s) without a title`);
  }
  assertEquals(missing, []);
});
