// social-draft / logic.ts (s137, social posts Phase A): the pure rules. No network, no Supabase import, so the tests run without either.
// index.ts / deps.ts bring the database, the photo library, the model call and the Web Push in through DraftDeps.
// Order of events (runDraft):
//   1. this week's Monday (Manila) and its kind: ISO week % 3 = 0 tip, 1 feature, 2 guest_love (the same rule as social_kind_v1 in the database).
//   2. a row for this week already: {ok:true, skipped:'exists'} (the job may run twice).
//   3. the photo library (library.json): a photo whose kinds hold this week's kind, least recently used, never one of the last 3 used.
//   4. the caption: one model call (15 s), post-checked; a refused or failed caption falls back to the fixed template of the kind, so a draft always lands.
//   5. hashtags: the four house tags plus two of the kind's list (rotated by the ISO week).
//   6. insert the draft (publish_at = Wednesday 18:00 Manila of that week). A unique clash means another run made it: skipped.
//   7. one Web Push "New post to approve" to the owner and admin phones (claimed once per post). A push failure never undoes the draft.
// Nothing here publishes anything: social-publish only takes posts an owner or admin approved.

export type Kind = 'tip' | 'feature' | 'guest_love';
export const KINDS: readonly Kind[] = ['tip', 'feature', 'guest_love'];
export const KIND_LABEL: Record<Kind, string> = { tip: 'Stay tip', feature: 'Room feature', guest_love: 'Guest love' };
export const MODEL_TIMEOUT_MS = 15_000;
export const MANILA_OFFSET_MS = 8 * 3600_000; // Asia/Manila is UTC+8 all year (no daylight saving)
export const HOUSE_PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
export const DEFAULT_LIBRARY_URL = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/assets/images/social/library.json';
export const NOT_RECENT = 3;
export const MAX_CAPTION = 600; // the table allows 2200; a weekly caption of 2 to 4 short sentences never needs more

const DAY_MS = 86_400_000;
const ymd = (ms: number) => new Date(ms).toISOString().slice(0, 10);
const utcMidnight = (d: string) => Date.parse(`${d}T00:00:00Z`);

/** The Monday (YYYY-MM-DD) of the Manila week that holds `nowMs`. */
export function weekStartManila(nowMs: number): string {
  const local = nowMs + MANILA_OFFSET_MS;
  const day = new Date(local).getUTCDay(); // 0 Sunday .. 6 Saturday, of the Manila wall clock
  return ymd(local - ((day + 6) % 7) * DAY_MS);
}

/** ISO 8601 week number of a date (YYYY-MM-DD), as Postgres extract(week from date). */
export function isoWeek(date: string): number {
  const t = utcMidnight(date);
  const dow = (new Date(t).getUTCDay() + 6) % 7; // Monday 0
  const thursday = t + (3 - dow) * DAY_MS;
  const jan1 = Date.UTC(new Date(thursday).getUTCFullYear(), 0, 1);
  return 1 + Math.floor((thursday - jan1) / (7 * DAY_MS));
}

export const kindFor = (weekStart: string): Kind => KINDS[isoWeek(weekStart) % 3];

/** Wednesday 18:00 Manila of the week that starts on `weekStart` (a Monday), as an ISO timestamp (10:00 UTC). */
export const publishAtFor = (weekStart: string): string => new Date(utcMidnight(weekStart) + 2 * DAY_MS + 10 * 3600_000).toISOString();

// ---- photo library ----------------------------------------------------------------------------------------------------------------------------------------------------
export type Photo = { key: string; file: string; alt: string; kinds: Kind[]; image_url: string };
export type Library = { base: string; photos: Photo[] };

/** library.json -> the photos with an https image_url each; null when the file is not the expected shape. Photos with a bad key, file or kind are dropped. */
export function parseLibrary(raw: unknown): Library | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const r = raw as Record<string, unknown>;
  if (typeof r.base !== 'string' || !r.base.startsWith('https://') || !Array.isArray(r.photos)) return null;
  const photos: Photo[] = [];
  for (const p of r.photos as unknown[]) {
    if (!p || typeof p !== 'object') continue;
    const o = p as Record<string, unknown>;
    if (typeof o.key !== 'string' || !/^[a-z0-9-]{1,80}$/.test(o.key)) continue;
    if (typeof o.file !== 'string' || !/^[A-Za-z0-9_./-]{1,200}$/.test(o.file) || o.file.includes('..') || o.file.startsWith('/')) continue;
    if (!Array.isArray(o.kinds)) continue;
    const kinds = (o.kinds as unknown[]).filter((k): k is Kind => KINDS.includes(k as Kind));
    if (!kinds.length) continue;
    let url: string;
    try { url = new URL(o.file, r.base).href; } catch { continue; }
    if (!url.startsWith('https://') || url.length > 500) continue;
    photos.push({ key: o.key, file: o.file, alt: typeof o.alt === 'string' ? o.alt.slice(0, 120) : '', kinds, image_url: url });
  }
  return photos.length ? { base: r.base, photos } : null;
}

export type UsedPhoto = { photo_key: string; week_start: string };

/** A photo of this kind: never one of the last NOT_RECENT used (any kind), then the least recently used (never used first, library order on a tie). null = none left. */
export function pickPhoto(lib: Library, kind: Kind, used: UsedPhoto[]): Photo | null {
  const byNewest = [...used].sort((a, b) => (a.week_start < b.week_start ? 1 : a.week_start > b.week_start ? -1 : 0));
  const recent = new Set(byNewest.slice(0, NOT_RECENT).map((u) => u.photo_key));
  const lastUse = new Map<string, string>();
  for (const u of byNewest) if (!lastUse.has(u.photo_key)) lastUse.set(u.photo_key, u.week_start);
  const pool = lib.photos.map((p, i) => ({ p, i })).filter(({ p }) => p.kinds.includes(kind) && !recent.has(p.key));
  if (!pool.length) return null;
  pool.sort((a, b) => {
    const la = lastUse.get(a.p.key) ?? '', lb = lastUse.get(b.p.key) ?? '';
    return la < lb ? -1 : la > lb ? 1 : a.i - b.i;
  });
  return pool[0].p;
}

// ---- caption ----------------------------------------------------------------------------------------------------------------------------------------------------------
export const SYSTEM_PROMPT = `You write the weekly Instagram and Facebook caption for Cascade Hideaway, a one-unit boutique stay in General Santos City, Philippines.

Return ONLY one JSON object, no other text: {"caption": string}

Voice: warm, polished boutique hospitality ("Hotel Comfort. Home Warmth."). First person plural ("we", "our"). Plain English. 2 to 4 short sentences. At most one exclamation mark. At most two emoji. No em dashes and no en dashes. End with one soft invitation, such as "Book through the link in bio." or "Message us to plan your stay."

Never write: a price, a rate, a discount or a promo; a date, a month, a time or any number or digit; a phone number, an address, a link, a website, an @ handle or a hashtag (hashtags are added separately); a door code or any code; a guest's name; a quote from a review.
For a "Guest love" post, thank our guests in general only. Never name, quote or describe one guest or one stay.`;

export const KIND_BRIEF: Record<Kind, string> = {
  tip: 'Stay tip: one small, practical tip that makes a stay at Cascade or a visit to General Santos nicer.',
  feature: 'Room feature: show one comfort of the unit, the one in the photo.',
  guest_love: 'Guest love: thank our guests in general for choosing us and caring for our home.',
};

export const buildQuestion = (kind: Kind, photo: Photo): string =>
  `Post kind: ${KIND_LABEL[kind]}.\n${KIND_BRIEF[kind]}\nThe photo shows: ${photo.alt || photo.key.replace(/-/g, ' ')}.\nWrite the caption.`;

/** The fixed caption of each kind: used when the model fails or its caption is refused. Each passes checkCaption (tested). */
export const TEMPLATE: Record<Kind, string> = {
  tip: 'A small stay tip from us: open the curtains early and let the morning light settle in with your coffee. Little rituals make a short stay feel like a proper rest. Message us to plan your next visit.',
  feature: 'Crisp linens, soft light and a space that feels like yours from the moment you arrive. We keep every corner ready so you can simply settle in. Book through the link in bio.',
  guest_love: 'Thank you to every guest who made our home part of their trip. Your kind words remind us why we care for every detail. We would love to welcome you back, so message us anytime.',
};

const BANNED = [
  'price', 'prices', 'priced', 'pricing', 'discount', 'discounts', 'promo', 'promos', 'promotion', 'sale', 'deal', 'deals', 'cheap', 'cheapest', 'peso', 'pesos', 'php',
  'rate', 'rates', 'coupon', 'voucher', 'code', 'codes', 'password', 'pin', 'address', 'street', 'phone', 'call', 'whatsapp', 'viber', 'gcash', 'review', 'reviews', 'stars',
  'january', 'february', 'march', 'april', 'june', 'july', 'august', 'september', 'october', 'november', 'december',
  'jan', 'feb', 'mar', 'apr', 'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec',
];
const BANNED_RE = new RegExp(`\\b(${BANNED.join('|')})\\b`, 'i');
const URL_RE = /(https?:|www\.|\b[a-z0-9-]+\.(com|ph|net|org|io|co|me|app|link|ly)\b)/i;
const EMOJI_RE = /\p{Extended_Pictographic}/gu;

export type CaptionCheck = { ok: true; caption: string } | { ok: false; reason: string };

/** The post-check: a caption the Cascade voice allows, or the reason it is refused (a short code, never the text). */
export function checkCaption(raw: unknown): CaptionCheck {
  if (typeof raw !== 'string') return { ok: false, reason: 'not_text' };
  const c = raw.replace(/[\u0000-\u0009\u000b-\u001f\u007f]+/g, ' ').replace(/[ \t]+/g, ' ').replace(/\n{3,}/g, '\n\n').trim();
  if (!c) return { ok: false, reason: 'empty' };
  if (c.length > MAX_CAPTION) return { ok: false, reason: 'too_long' };
  if (/\p{Nd}/u.test(c)) return { ok: false, reason: 'digit' };
  if (URL_RE.test(c)) return { ok: false, reason: 'url' };
  if (c.includes('@')) return { ok: false, reason: 'at_sign' };
  if (c.includes('#')) return { ok: false, reason: 'hashtag' };
  if (/[\u2013\u2014\u2015]/.test(c)) return { ok: false, reason: 'dash' };
  if (/["\u201c\u201d\u201e\u00ab\u00bb]/.test(c)) return { ok: false, reason: 'quote' };
  if (/[\u20b1$\u20ac\u00a3]/.test(c)) return { ok: false, reason: 'currency' };
  if (BANNED_RE.test(c)) return { ok: false, reason: 'banned_word' };
  if ((c.match(/!/g) ?? []).length > 1) return { ok: false, reason: 'exclamations' };
  if ((c.match(EMOJI_RE) ?? []).length > 2) return { ok: false, reason: 'emoji' };
  return { ok: true, caption: c };
}

/** The model's JSON reply -> its caption text, or null. */
export function parseCaption(raw: string): string | null {
  let o: unknown;
  try { o = JSON.parse(String(raw ?? '').replace(/^\s*```(?:json)?\s*|\s*```\s*$/g, '').trim()); } catch { return null; }
  if (!o || typeof o !== 'object' || Array.isArray(o)) return null;
  const c = (o as Record<string, unknown>).caption;
  return typeof c === 'string' ? c : null;
}

export type CaptionResult = { caption: string; source: 'model' | 'template'; reason: string | null; model: string | null };

export async function makeCaption(kind: Kind, photo: Photo, callModel: DraftDeps['callModel']): Promise<CaptionResult> {
  let reason: string, model: string | null = null;
  try {
    const r = await callModel(SYSTEM_PROMPT, buildQuestion(kind, photo), MODEL_TIMEOUT_MS);
    model = r.model;
    const text = parseCaption(r.text);
    if (text === null) reason = 'bad_json';
    else {
      const chk = checkCaption(text);
      if (chk.ok) return { caption: chk.caption, source: 'model', reason: null, model };
      reason = chk.reason;
    }
  } catch (e) {
    reason = `model_${String((e as Error)?.message ?? 'error').replace(/[^a-z0-9_]/gi, '').slice(0, 40) || 'error'}`;
  }
  return { caption: TEMPLATE[kind], source: 'template', reason, model };
}

// ---- hashtags ---------------------------------------------------------------------------------------------------------------------------------------------------------
export const BASE_TAGS = ['#CascadeHideaway', '#GeneralSantos', '#GenSan', '#StaycationPH'];
export const KIND_TAGS: Record<Kind, string[]> = {
  tip: ['#StayTips', '#TravelTips', '#GenSanTravel', '#MindanaoTravel'],
  feature: ['#BoutiqueStay', '#CozyStay', '#AirbnbPH', '#HomeAwayFromHome'],
  guest_love: ['#GuestLove', '#ThankYou', '#HappyGuests', '#HomeAwayFromHome'],
};
export const TAG_RE = /^#[A-Za-z0-9_]{1,40}$/;

/** The four house tags, then two of the kind's list, rotated by the ISO week so weeks of one kind differ. */
export function buildHashtags(kind: Kind, weekStart: string): string[] {
  const list = KIND_TAGS[kind], w = isoWeek(weekStart), start = Math.floor(w / 3) % list.length;
  const extra = [list[start], list[(start + 1) % list.length]];
  return [...new Set([...BASE_TAGS, ...extra])];
}

// ---- push -------------------------------------------------------------------------------------------------------------------------------------------------------------
export type Sub = { id: string; endpoint: string; p256dh: string; auth: string };
export type Message = { title: string; body: string; url: string; tag: string };
export type PushResult = { ok: boolean; status: number; gone: boolean; transient: boolean };
export const PUSH_MESSAGE: Message = { title: 'Cascade', body: 'New post to approve', url: './#posts', tag: 'social' };
export const claimKey = (postId: string) => `social:${postId}`;

// ---- the run ----------------------------------------------------------------------------------------------------------------------------------------------------------
export type NewPost = {
  property_id: string; week_start: string; kind: Kind; photo_key: string; image_url: string; caption: string; hashtags: string[]; publish_at: string;
};

export type DraftDeps = {
  nowMs: () => number;
  /** true = a row for this property and week exists; null = the read failed. */
  weekExists: (weekStart: string) => Promise<boolean | null>;
  /** The library file as JSON, or null when it could not be fetched. */
  library: () => Promise<unknown | null>;
  /** The photos used so far, newest week first (at most 30); null = the read failed. */
  usedPhotos: () => Promise<UsedPhoto[] | null>;
  callModel: (system: string, question: string, timeoutMs: number) => Promise<{ text: string; model: string }>;
  /** The new row's id, 'exists' on a unique clash, null on any other failure. */
  insert: (p: NewPost) => Promise<string | 'exists' | null>;
  recipients: () => Promise<Sub[] | null>;
  claim: (key: string) => Promise<boolean | null>;
  /** null when the VAPID secrets are not set: nothing is sent. */
  push: ((s: Sub, m: Message) => Promise<PushResult>) | null;
  deleteSub: (id: string) => Promise<void>;
  touchSub: (id: string) => Promise<void>;
  log: (m: string) => void;
};

export type PushOutcome = { status: string; sent: number; gone: number; failed: number };
export type DraftOutcome =
  | { ok: true; skipped: 'exists'; week_start: string }
  | { ok: true; created: { id: string; week_start: string; kind: Kind; photo_key: string; caption_source: 'model' | 'template'; caption_reason: string | null }; push: PushOutcome }
  | { ok: false; reason: string };

export async function sendNewPostPush(postId: string, d: DraftDeps): Promise<PushOutcome> {
  const out: PushOutcome = { status: '', sent: 0, gone: 0, failed: 0 };
  if (!d.push) return { ...out, status: 'push_not_configured' };
  const subs = await d.recipients();
  if (subs === null) return { ...out, status: 'rpc_failed' };
  if (!subs.length) return { ...out, status: 'no_recipients' };
  const c = await d.claim(claimKey(postId));
  if (c === null) return { ...out, status: 'rpc_failed' };
  if (!c) return { ...out, status: 'already_sent' };
  for (const s of subs) {
    try {
      let p = await d.push(s, PUSH_MESSAGE);
      if (!p.ok && p.transient) p = await d.push(s, PUSH_MESSAGE); // one retry, never more
      if (p.ok) { out.sent++; await d.touchSub(s.id); }
      else if (p.gone) { out.gone++; await d.deleteSub(s.id); }
      else out.failed++;
    } catch {
      out.failed++;
    }
  }
  out.status = out.sent ? 'sent' : 'failed';
  return out;
}

export async function runDraft(d: DraftDeps): Promise<DraftOutcome> {
  const week = weekStartManila(d.nowMs()), kind = kindFor(week);
  const exists = await d.weekExists(week);
  if (exists === null) return { ok: false, reason: 'rpc_failed' };
  if (exists) return { ok: true, skipped: 'exists', week_start: week };
  const lib = parseLibrary(await d.library());
  if (!lib) return { ok: false, reason: 'library_failed' };
  const used = await d.usedPhotos();
  if (used === null) return { ok: false, reason: 'rpc_failed' };
  const photo = pickPhoto(lib, kind, used);
  if (!photo) return { ok: false, reason: 'no_photo' };
  const cap = await makeCaption(kind, photo, d.callModel);
  if (cap.source === 'template') d.log(`social-draft caption template (${cap.reason})`);
  const id = await d.insert({
    property_id: HOUSE_PROPERTY_ID, week_start: week, kind, photo_key: photo.key, image_url: photo.image_url, caption: cap.caption,
    hashtags: buildHashtags(kind, week), publish_at: publishAtFor(week),
  });
  if (id === 'exists') return { ok: true, skipped: 'exists', week_start: week };
  if (id === null) return { ok: false, reason: 'insert_failed' };
  const push = await sendNewPostPush(id, d);
  d.log(`social-draft ${id} created ${kind} ${photo.key} caption=${cap.source} push=${push.status}`);
  return { ok: true, created: { id, week_start: week, kind, photo_key: photo.key, caption_source: cap.source, caption_reason: cap.reason }, push };
}

// ---- the request ------------------------------------------------------------------------------------------------------------------------------------------------------
export const CORS_H = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, x-client-info, content-type, x-cascade-cron-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
export const reply = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status, headers: { ...CORS_H, 'Content-Type': 'application/json' } });

/** Preflight, method, caller (the cron secret or the service-role bearer, both constant-time), then runDraft. The body is not read. */
export async function handle(req: Request, o: { authorized: (req: Request) => boolean; deps: DraftDeps }): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_H });
  if (req.method !== 'POST') return reply({ ok: false, reason: 'method_not_allowed' }, 405);
  if (!o.authorized(req)) return reply({ ok: false, reason: 'unauthorized' }, 401);
  await req.body?.cancel().catch(() => {});
  const out = await runDraft(o.deps);
  return reply(out, out.ok ? 200 : 502);
}
