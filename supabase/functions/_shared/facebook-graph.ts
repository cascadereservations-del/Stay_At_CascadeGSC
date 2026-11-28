// Page conversations reads for the Staff proof and Facebook-enrich functions (record booking phase 2). Read-only Graph calls with the
// Page token (an Edge secret, never logged, never in a URL we print). The User Profile API answers 400 for real guests (2026-09-13,
// messenger-concierge/index.ts), so the full name comes from the conversation participants. Logs elsewhere: HTTP status codes only.
export const GRAPH = 'https://graph.facebook.com/v21.0';
export const PAGE_ID = '699640026568720'; // Cascades Hideaway
type F = typeof fetch;
export const PSID_RE = /^\d{5,30}$/;

export type NameRead = { name: string | null; status: number | null };
/** The guest's full name from the Page conversation (participants). `status` is the HTTP status (null = no response); never the name in a log. */
export async function participantName(psid: string, token: string, f: F = fetch): Promise<NameRead> {
  if (!PSID_RE.test(psid) || !token) return { name: null, status: null };
  const r = await f(`${GRAPH}/${PAGE_ID}/conversations?platform=messenger&user_id=${psid}&fields=participants&access_token=${encodeURIComponent(token)}`, { signal: AbortSignal.timeout(8_000) }).catch(() => null);
  if (!r) return { name: null, status: null };
  if (!r.ok) return { name: null, status: r.status };
  const j = await r.json().catch(() => ({})) as { data?: Array<{ participants?: { data?: Array<{ id?: string; name?: string }> } }> };
  const p = j.data?.[0]?.participants?.data?.find((x) => String(x.id) === psid);
  const name = (p?.name ?? '').replace(/\s+/g, ' ').trim().slice(0, 80);
  return { name: name || null, status: r.status };
}

export type ChatImage = { id: string; url: string; at: string; preview?: string };
/** The guest's own images in the thread, newest first (the Page's and host's are skipped). `id` is `<message id>.<n>`; the URL is Meta's. */
export async function guestImages(psid: string, token: string, f: F = fetch, since?: string): Promise<{ ok: boolean; status: number | null; images: ChatImage[] }> {
  if (!PSID_RE.test(psid) || !token) return { ok: false, status: null, images: [] };
  const fields = 'messages.limit(100){id,created_time,from,attachments{image_data}}';
  const r = await f(`${GRAPH}/${PAGE_ID}/conversations?platform=messenger&user_id=${psid}&fields=${encodeURIComponent(fields)}&access_token=${encodeURIComponent(token)}`, { signal: AbortSignal.timeout(15_000) }).catch(() => null);
  if (!r) return { ok: false, status: null, images: [] };
  const j = await r.json().catch(() => ({})) as { error?: unknown; data?: Array<{ messages?: { data?: Array<{ id?: string; created_time?: string; from?: { id?: string }; attachments?: { data?: Array<{ image_data?: { url?: string; preview_url?: string } }> } }> } }> };
  if (!r.ok || j.error) return { ok: false, status: r.status, images: [] };
  const images: ChatImage[] = [];
  for (const m of j.data?.[0]?.messages?.data ?? []) {
    if (String(m.from?.id ?? '') !== psid || !m.id || !m.created_time) continue;
    if (since && m.created_time < since) continue;
    (m.attachments?.data ?? []).forEach((a, i) => {
      const u = a?.image_data?.url, pv = a?.image_data?.preview_url;
      if (typeof u === 'string' && imageHostOk(u)) images.push({ id: `${m.id}.${i}`, url: u, at: m.created_time!, ...(typeof pv === 'string' && imageHostOk(pv) ? { preview: pv } : {}) });
    });
  }
  images.sort((a, b) => b.at.localeCompare(a.at));
  return { ok: true, status: r.status, images };
}

/** Meta's own CDN hosts only (defence in depth: the URL always comes from a Graph answer, never from a caller). */
export function imageHostOk(u: string): boolean {
  try {
    const x = new URL(u);
    return x.protocol === 'https:' && /(^|\.)(fbcdn\.net|fbsbx\.com|facebook\.com|messenger\.com)$/i.test(x.hostname);
  } catch { return false; }
}

export async function downloadImage(url: string, f: F = fetch, maxBytes = 10 * 1024 * 1024): Promise<{ bytes: Uint8Array; mime: string } | null> {
  if (!imageHostOk(url)) return null;
  const r = await f(url, { signal: AbortSignal.timeout(20_000), redirect: 'error' }).catch(() => null);
  if (!r?.ok) return null;
  const len = Number(r.headers.get('content-length') ?? 0);
  if (len > maxBytes) return null;
  const bytes = new Uint8Array(await r.arrayBuffer().catch(() => new ArrayBuffer(0)));
  if (!bytes.byteLength || bytes.byteLength > maxBytes) return null;
  return { bytes, mime: (r.headers.get('content-type') ?? '').split(';')[0].trim().toLowerCase() };
}

export const THUMB_MAX_BYTES = 60 * 1024;
function b64(bytes: Uint8Array): string {
  let bin = '';
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}
/** A small `data:image/...;base64` preview per image, from Meta's own preview_url only (Meta CDN hosts, no redirects, at most 60 KB each; a
 *  bigger or failed one is simply left out). The Meta URL itself never leaves the server. Counts only are logged by the caller. */
export async function withThumbs(images: ChatImage[], max = 12, f: F = fetch): Promise<Array<{ id: string; at: string; thumb?: string }>> {
  return await Promise.all(images.slice(0, max).map(async (i) => {
    const out: { id: string; at: string; thumb?: string } = { id: i.id, at: i.at };
    if (!i.preview) return out;
    const got = await downloadImage(i.preview, f, THUMB_MAX_BYTES).catch(() => null);
    if (got && /^image\/(?:jpeg|png|webp)$/.test(got.mime)) out.thumb = `data:${got.mime};base64,${b64(got.bytes)}`;
    return out;
  }));
}
