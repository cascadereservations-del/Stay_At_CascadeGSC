// report-problem v1 (r6 set B, Staff 3.10.0, board R6MProblem, owner approval 2026-12-22 "Build both").
// The Staff app's Report a problem: "What is wrong?", "Blocks the next guest" and an optional photo. The problem is saved by
// staff_problem_report_v1 under the caller's own token (the database checks who may report and keeps it as an open work order, which
// Needs you already lists through tasks_list_v1), then posted to the team Telegram group (TELEGRAM_CHAT_ID, the OPS group, as
// submit-cleaning posts its reports). A failed post never loses the problem: it is saved first, and the answer says posted: false.
// A repeat of the same key is saved once and posted once. Pure: every outside call comes through Deps.

export const CORS_H = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status, headers: { ...CORS_H, 'Content-Type': 'application/json' } });

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export type Body = { propertyId: string; text: string; blocks: boolean; photoPath: string | null; key: string };
export type Saved = {
  ok: boolean; reason?: string; id?: string; created?: boolean; title?: string; blocks_arrival?: boolean; reporter?: string | null;
  photo_path?: string | null; next_guest?: string | null; next_checkin?: string | null;
};
export type Deps = {
  /** staff_problem_report_v1 with the caller's own token */
  save: (token: string, b: Body) => Promise<{ data: Saved | null; error: { message: string } | null }>;
  /** a short-lived link to the photo in cleaning-photos, null when it cannot be signed */
  sign: (path: string) => Promise<string | null>;
  /** one Telegram Bot API call to the team group; null when the bot or the group is not set */
  post: ((method: string, body: Record<string, unknown>) => Promise<{ ok: boolean; reason?: string }>) | null;
};

/** The app's body, or null. text 3 to 1000 characters; key 16 to 120 of [A-Za-z0-9_-]; photoPath optional. */
export function parseBody(raw: unknown): Body | null {
  if (!raw || typeof raw !== 'object') return null;
  const o = raw as Record<string, unknown>;
  const text = typeof o.text === 'string' ? o.text.trim() : '';
  const key = typeof o.key === 'string' ? o.key : '';
  const pid = typeof o.propertyId === 'string' ? o.propertyId : '';
  const photo = typeof o.photoPath === 'string' && o.photoPath.trim() ? o.photoPath.trim() : null;
  if (!UUID.test(pid) || text.length < 3 || text.length > 1000 || !/^[A-Za-z0-9_-]{16,120}$/.test(key)) return null;
  if (photo !== null && (photo.length > 300 || photo.includes('..'))) return null;
  return { propertyId: pid, text, blocks: o.blocks === true, photoPath: photo, key };
}

const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const dm = (d?: string | null) => {
  if (!d || !/^\d{4}-\d{2}-\d{2}/.test(d)) return '';
  const x = new Date(d.slice(0, 10) + 'T00:00:00Z');
  return `${x.getUTCDate()} ${MON[x.getUTCMonth()]}`;
};

/** The team group post: the same first lines the app used to copy ("Problem: ...", "Blocks the next guest"), then who and the next guest. Plain text. */
export function teamText(text: string, s: Saved): string {
  const next = dm(s.next_checkin);
  return [
    `Problem: ${text}`,
    s.blocks_arrival ? 'Blocks the next guest' : '',
    s.reporter ? `Reported by ${s.reporter} in the Staff app` : 'Reported in the Staff app',
    next ? `Next guest: ${s.next_guest || 'arrival'} on ${next}` : '',
    'It is on Needs you. Close it on Tasks when it is fixed.',
  ].filter(Boolean).join('\n');
}

const REFUSED = new Set(['bad_text', 'bad_key', 'bad_photo_path']);

export async function handle(req: Request, deps: Deps): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS_H });
  if (req.method !== 'POST') return json({ ok: false, error: 'method_not_allowed' }, 405);
  const m = /^Bearer\s+(\S+)$/i.exec(req.headers.get('authorization') ?? '');
  if (!m) return json({ ok: false, error: 'authentication_required' }, 401);
  let raw: unknown = null;
  try { raw = await req.json(); } catch { /* not JSON */ }
  const b = parseBody(raw);
  if (!b) return json({ ok: false, error: 'bad_request' }, 400);

  const { data, error } = await deps.save(m[1], b);
  if (error || !data) {
    console.warn('staff_problem_report_v1 failed:', String(error?.message ?? 'no answer').slice(0, 200));
    return json({ ok: false, error: 'unavailable' }, 503); // the app then offers the team group, as before
  }
  if (data.ok !== true) {
    const r = String(data.reason ?? '');
    if (r === 'not_authorized') return json({ ok: false, error: 'not_authorized' }, 403);
    return json({ ok: false, error: REFUSED.has(r) ? r : 'bad_request' }, 400);
  }
  if (!data.created) return json({ ok: true, id: data.id, created: false, posted: false }); // sent before: saved and posted once

  let posted = false;
  if (deps.post) {
    const text = teamText(b.text, data);
    const url = data.photo_path ? await deps.sign(data.photo_path).catch(() => null) : null;
    const chat = { disable_web_page_preview: true };
    if (url) {
      const caption = text.length > 1024 ? text.slice(0, 1023) + '…' : text;
      posted = (await deps.post('sendPhoto', { photo: url, caption })).ok;
      if (posted && text.length > 1024) await deps.post('sendMessage', { text, ...chat });
    }
    if (!posted) posted = (await deps.post('sendMessage', { text, ...chat })).ok;
  }
  return json({ ok: true, id: data.id, created: true, posted });
}
