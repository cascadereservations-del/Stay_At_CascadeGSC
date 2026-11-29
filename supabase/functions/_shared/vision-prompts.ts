// One registry for every image-reading prompt (Phase B, M3). Text moved here VERBATIM from the files named in each comment;
// the old exported names stay as re-exports in those files, so no importer changed. The sha256 test pins every text.
// This file imports nothing. The transport stays visionExtractText (_shared/cascade-core/vision.ts).
export type VisionPromptId = 'id' | 'chat_transcript' | 'guest_chat_details' | 'payment_proof' | 'expense_receipt' | 'staff_pay_proof' | 'face_box';
export type VisionPrompt = {
  id: VisionPromptId;
  /** llm_usage title per door. Every title is unique across the registry. */
  titles: Readonly<Record<string, string>>;
  /** Fixed text, or a builder for the two prompts that take arguments. */
  prompt: string | ((...args: never[]) => string);
  /** Named variants of the same job (a retry pass, a second caller's wording). */
  variants?: Readonly<Record<string, string | ((...args: never[]) => string)>>;
};

// telegram-expense/guest.ts GUEST_PROMPT
const ID_PROMPT = `You read ONE photo for a small guesthouse host in the Philippines. Return JSON only:
{"kind":"id"|"chat"|"other","name":string|null,"id_type":"passport"|"drivers_license"|"national_id"|"other"|null,"names":[string],"phone":string|null}
- kind "id": a passport, driver's licence, national ID or other government or professional ID card. Fill "name" with the holder's full name written as given names then surname (for example "Maria Santos Cruz"), and "id_type".
- kind "chat": a screenshot of a message conversation. Fill "names" with the full names of the people the guest says will stay or are staying (not the host), and "phone" with a Philippine mobile number the guest typed, exactly as written.
- kind "other": anything else, or not readable.
STRICT: never output an ID, passport, licence or card number, a birth date, an address, a signature or any other digits. The only digits you may output are the phone number of a chat. If you are unsure, use kind "other".`;

// staff-guest-details/logic.ts READ_PROMPT
const GUEST_CHAT_DETAILS_PROMPT = `You read guest details for a small guesthouse host in the Philippines. Return JSON only:
{"kind":"id"|"chat"|"other","name":string|null,"id_type":"passport"|"drivers_license"|"national_id"|"other"|null,"nationality":string|null,"names":[string],"phone":string|null,"email":string|null,"guests":number|null,"stay_preferences":string|null,"birthday":string|null,"tags":[string]}
- kind "id": a photo of a passport, driver's licence, national ID or other government or professional ID card. Fill "name" with the holder's full name as given names then surname, and "id_type". Leave "nationality" null for an ID. Never fill "stay_preferences", "birthday" or "tags" for an ID: leave them null and [].
- kind "chat": a conversation or a message the guest wrote. Fill "names" with the full names of the people who will stay (not the host), "phone" and "email" with what the guest typed, exactly as written, "guests" with the number of people staying when it is stated, and "nationality" only when it is stated.
  "stay_preferences": one or two short sentences with the preferences or requests the guest states for the stay (for example an allergy, a quiet room, a late arrival, a celebration), staying close to what the guest wrote; null when the guest states none.
  "birthday": a full date as YYYY-MM-DD, only when the guest states their own birth date including the year; a month and day without a year is null; never a stay date, a booking date or another person's birthday.
  "tags": up to 5 short lower-case labels of one to three words for facts the guest states about themselves or the group (such as "anniversary", "vegetarian", "traveling with a baby"); [] when none is stated.
- kind "other": anything else, or not readable.
STRICT: never invent. Fill "stay_preferences", "birthday" and "tags" only from words the guest actually wrote; when the text does not state it, use null or []. Never output an ID, passport, licence or card number, an address or a signature, and never read a birth date from an ID. The only digits you may output are a phone number the guest typed, the number of guests and a birth date the guest typed in a chat. If you are unsure, use null.`;

// guest-reply-draft/R_transcribe.ts SHAPE, PASS1_PROMPT, PASS2_PROMPT. telegram-cassy/draft.ts TRANSCRIBE_PROMPT is the same string as pass 1.
const SHAPE = `Return ONLY JSON: {"guest_name": string|null, "platform": "messenger"|"airbnb"|"other", "messages": [{"from": "guest"|"host", "text": string}]}.`;
const CHAT_TRANSCRIPT_PROMPT = `This is a screenshot of a chat between a guest and Cascade Hideaway (a small Airbnb in General Santos City). ${SHAPE} messages = every visible message, oldest first, verbatim (Tagalog/Bisaya/English as written); "host" is the Cascade side (right-hand or blue bubbles, the Page, the host or the concierge). platform "airbnb" when the Airbnb app or site is shown. If it is not a chat, return {"guest_name": null, "platform": "other", "messages": []}.`;
const CHAT_TRANSCRIPT_RETRY_PROMPT = `This is a screenshot of a chat between a guest and Cascade Hideaway (a small Airbnb in General Santos City). The first read found no guest message, so read it again, more carefully. ${SHAPE}
How to read the bubbles: the GUEST's bubbles are usually on the LEFT and grey or white (with the guest's small profile picture or name beside them); the HOST's bubbles (Cascade, the Page, the concierge) are usually on the RIGHT and coloured (blue, purple or green). A chat header or a name at the top is the guest's name.
List EVERY message you can see, oldest first, verbatim (Tagalog/Bisaya/English as written), even a message that is partly cut off at the top or bottom edge, a very short one ("Hi", "po?", an emoji) or one inside a quoted reply. Text that belongs to the app (dates, "Seen", "Delivered", typing dots, buttons, ads) is not a message. A single guest bubble is enough: if you can see even one message from the guest, return it. Only when the picture is clearly not a chat at all, return {"guest_name": null, "platform": "other", "messages": []}.`;

// _shared/receipt-ocr.ts PAYMENT_PROMPT
const PAYMENT_PROOF_PROMPT = `You are reading a Philippine payment proof (GCash, Maya, bank transfer, InstaPay/PESONet screenshot or a deposit slip) that a guest sent to pay for a stay. Return ONLY a JSON object with exactly these keys:
{"amount": number|null, "currency": "PHP", "reference": string|null, "date": "YYYY-MM-DD"|null, "sender_name": string|null, "channel": string|null, "confidence": number}
Rules: amount = the amount sent, as a plain number without symbols. reference = the transaction or reference number exactly as printed, else null. channel e.g. "GCash", "Maya", "BPI", "BDO". confidence 0-1 that amount and reference are right. If the image is not a payment proof, set amount null and confidence below 0.2. Never invent a reference you cannot see.`;

// ocr-receipt/index.ts EXTRACTION_PROMPT
const EXPENSE_RECEIPT_PROMPT = `You are a receipt data extractor for a Philippine boutique Airbnb's expense ledger.
Read this receipt image and return ONLY a JSON object (no markdown, no prose) with exactly these keys:
{
  "amount": number | null,        // the TOTAL amount paid, in pesos, as a plain number (no currency symbol)
  "currency": string,             // "PHP" unless clearly otherwise
  "date": string | null,          // purchase date as "YYYY-MM-DD", or null if unreadable
  "vendor": string | null,        // store/merchant name, or null
  "category_hint": string,        // ONE of: supplies, utilities, cleaning, maintenance, repairs, platform_fees, other
  "line_items": [                 // one entry per distinct item legible on the receipt, else []
    {
      "description": string,      // item name/description as printed
      "qty": number | null,       // quantity purchased, or null if not legible/not printed
      "unit_cost": number | null  // price per unit in pesos, or null if not legible/not printed
    }
  ],
  "confidence": number            // 0.0-1.0, your overall confidence the amount+vendor are correct
}
Rules: Filipino receipts are often thermal/faded/handwritten. If the total is unclear, set amount to your best single guess and lower confidence. If you cannot read the receipt at all, set amount null and confidence below 0.2. Never invent a vendor you cannot see. For line_items, never invent a description you cannot see; leave qty/unit_cost null rather than guessing when illegible.`;

// telegram-expense/index.ts buildGeminiPrompt. `union` is categoryUnion(slugs) from telegram-expense/expense-write.ts, passed in so this file imports nothing.
export function telegramReceiptPrompt(categoryHint: string, union: string): string {
  const h = categoryHint ? `The user already classified this as "${categoryHint}" — use that as category_hint unless clearly wrong.` : 'Infer category_hint from the items.';
  return `You are a receipt data extractor for a Philippine boutique Airbnb expense ledger.\nReturn ONLY a JSON object with these exact keys:\n{"amount":number|null,"currency":"PHP","date":"YYYY-MM-DD"|null,"vendor":string|null,"category_hint":${union},"line_items":[{"name":string,"qty":number,"unit_price":number}],"confidence":number}\n${h}\nRules: amount=total paid. qty=units bought (default 1), unit_price=price per unit. If unreadable set amount null and confidence<0.2. Never invent a vendor.`;
}

// _shared/cascade-core/staffpay.ts PROOF_PROMPT
const STAFF_PAY_PROOF_PROMPT = `You are reading a Philippine bank or e-wallet transfer confirmation (GCash, BPI, OwnBank, MariBank, Maya, InstaPay). Return ONLY a JSON object:
{"amount": number|null, "reference": string|null, "date": "YYYY-MM-DD"|null, "recipient_name": string|null, "status": "success"|"pending"|"failed"|null, "confidence": number}
Rules: amount = the amount transferred, not the fee or the balance. reference = the transaction or reference number exactly as printed. status = what the screen says. If this is not a finished transfer (a confirm screen before sending, a QR code, a balance screen), set amount null. Never invent a reference you cannot see.`;

// id-face-locate/logic.ts FACE_PROMPT
const FACE_BOX_PROMPT =
  'Find the largest human face in this photo. Reply with ONLY this JSON and nothing else: {"face":[ymin,xmin,ymax,xmax]} ' +
    'with each number an integer from 0 to 1000 (fractions of the image height and width), or {"face":null} when no face is visible. ' +
    'Do not read, mention or describe any name, number, text or other detail.';

export const VISION_PROMPTS: Readonly<Record<VisionPromptId, VisionPrompt>> = {
  id: { id: 'id', titles: { messenger: 'Cascade Messenger ID', telegram: 'Cascade Guest Intake' }, prompt: ID_PROMPT },
  guest_chat_details: { id: 'guest_chat_details', titles: { staff: 'Cascade Guest Details' }, prompt: GUEST_CHAT_DETAILS_PROMPT },
  chat_transcript: {
    id: 'chat_transcript',
    titles: { staff: 'Cascade Guest Reader', staff_retry: 'Cascade Guest Reader 2', telegram: 'Cascade Guest Reader TG' },
    prompt: CHAT_TRANSCRIPT_PROMPT,
    variants: { retry: CHAT_TRANSCRIPT_RETRY_PROMPT },
  },
  payment_proof: { id: 'payment_proof', titles: { site: 'Cascade Guest Receipt', staff: 'Cascade Staff Proof' }, prompt: PAYMENT_PROOF_PROMPT },
  expense_receipt: {
    id: 'expense_receipt',
    titles: { app: 'Cascade Finance OCR', telegram: 'Cascade Finance OCR TG' },
    prompt: EXPENSE_RECEIPT_PROMPT,
    variants: { telegram: telegramReceiptPrompt },
  },
  staff_pay_proof: { id: 'staff_pay_proof', titles: { telegram: 'Cascade Staff Pay Proof' }, prompt: STAFF_PAY_PROOF_PROMPT },
  face_box: { id: 'face_box', titles: { cron: 'Cascade ID face box' }, prompt: FACE_BOX_PROMPT },
};
