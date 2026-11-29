// R_transcribe (s82 lane R): the screenshot reader for guest-reply-draft. Same providers, order and timeouts as
// telegram-cassy transcribeChat (visionExtractText: OpenRouter then Gemini, usage logged); what is new is the SECOND-PASS prompt
// and the `malformed` flag, so the caller can tell "the model returned broken JSON" from "there is no message in the picture".
import { VISION_PROMPTS } from '../_shared/vision-prompts.ts';
import { hasVisionKey, parseModelJson, visionExtractText } from '../_shared/cascade-core/vision.ts';
import type { Line, Transcript } from '../telegram-cassy/draft.ts';

export type ReadResult = Transcript & { malformed?: boolean };

/** Pass 1: identical in meaning to telegram-cassy's TRANSCRIBE_PROMPT. */
export const PASS1_PROMPT = VISION_PROMPTS.chat_transcript.prompt as string; // text lives in _shared/vision-prompts.ts
/** Pass 2, only when pass 1 found no guest message. */
export const PASS2_PROMPT = VISION_PROMPTS.chat_transcript.variants!.retry as string;

const GUEST_SIDE = new Set(['guest', 'other', 'them', 'left', 'customer']);
const HOST_SIDE = new Set(['host', 'me', 'you', 'right', 'page', 'cascade', 'concierge', 'bot', 'assistant']);

export async function readChat(bytes: Uint8Array, mime: string, pass: 1 | 2 = 1): Promise<ReadResult> {
  if (!hasVisionKey()) throw new Error('no vision key');
  const raw = await visionExtractText(pass === 2 ? PASS2_PROMPT : PASS1_PROMPT, bytes, mime, pass === 2 ? 'Cascade Guest Reader 2' : 'Cascade Guest Reader');
  const t = parseModelJson<Partial<Transcript> | null>(raw, null);
  if (!t || typeof t !== 'object' || Array.isArray(t)) return { guest_name: null, platform: 'other', messages: [], malformed: true };
  const messages: Line[] = [];
  for (const m of Array.isArray(t.messages) ? t.messages : []) {
    const side = String((m as { from?: unknown })?.from ?? '').toLowerCase().trim();
    const text = String((m as { text?: unknown })?.text ?? '').trim();
    if (!text) continue;
    if (GUEST_SIDE.has(side)) messages.push({ from: 'guest', text });
    else if (HOST_SIDE.has(side)) messages.push({ from: 'host', text });
  }
  return { guest_name: typeof t.guest_name === 'string' && t.guest_name.trim() ? t.guest_name.trim() : null, platform: t.platform === 'airbnb' || t.platform === 'messenger' ? t.platform : 'other', messages };
}
