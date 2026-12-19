// entry-unlock adapters (2026-12-18): the one place that turns "unlock with this key" into a call to the lock. Two kinds, chosen by
// entry_settings.adapter, so the switch from the eKey links to the TTLock Open API is a settings change, not a rebuild.
//   link        one eKey link per key, held as the secret TTLOCK_UNLOCK_<KEY> (key names come from the secret names, never from code). Lloyd 2026-12-19:
//               "embed the link to the app in the form of a button". After the gate and the PIN, the link is handed to that one signed-in key holder's
//               phone (code link_page), which opens the eKey page at once; the person taps unlock there. This adapter makes NO network call itself.
//               The link is never logged, stored, or put in an alert; it travels only in that one press's answer. The owner-only page check is kept.
//   ttlock_api  TTLock Open API: POST {base}/oauth2/token, then POST {base}/v3/lock/unlock. Secrets by name: TTLOCK_CLIENT_ID, TTLOCK_CLIENT_SECRET,
//               TTLOCK_USERNAME, TTLOCK_PASSWORD, TTLOCK_LOCK_ID; TTLOCK_API_BASE (default https://euapi.ttlock.com). Untested against the real service.
// Nothing here logs, returns or echoes a link, a token or a password. A result carries a short code only.
import { crypto as stdCrypto } from 'jsr:@std/crypto@1';
import { encodeHex } from 'jsr:@std/encoding@1/hex';

export type KeyName = string;
export type AdapterKind = 'link' | 'ttlock_api';
export type UnlockResult = { opened: boolean; code: string; url?: string };
export type Env = (k: string) => string | undefined;
export type Fetch = (input: string, init?: RequestInit) => Promise<Response>;

export const KEY_RE = /^[a-z][a-z0-9_]{0,30}$/;
const KEY_SECRET_RE = /^TTLOCK_UNLOCK_([A-Z][A-Z0-9_]{0,30})$/;
/** The secret that holds a key's link: key "front_a" -> TTLOCK_UNLOCK_FRONT_A. */
export const keySecret = (key: KeyName): string => `TTLOCK_UNLOCK_${key.toUpperCase()}`;
/** Key names from the NAMES of the set secrets (never their values), sorted, e.g. ["front_a", "front_b"]. */
export function keyNamesFrom(secretNames: string[]): KeyName[] {
  const out = new Set<string>();
  for (const n of secretNames) { const m = KEY_SECRET_RE.exec(n); if (m) out.add(m[1].toLowerCase()); }
  return [...out].sort();
}
export const API_SECRETS = ['TTLOCK_CLIENT_ID', 'TTLOCK_CLIENT_SECRET', 'TTLOCK_USERNAME', 'TTLOCK_PASSWORD', 'TTLOCK_LOCK_ID'] as const;
const HOST = /^[a-z0-9.-]{1,60}$/;

/** Set / Not set and the host only (e.g. e.linkekey.com). Never the path, the query or the value. */
export function keyStatus(value: string | undefined): { set: boolean; host: string | null } {
  if (!value || !value.trim()) return { set: false, host: null };
  try {
    const h = new URL(value.trim()).hostname.toLowerCase();
    return { set: true, host: HOST.test(h) ? h : null };
  } catch { return { set: true, host: null }; }
}

export function secretsStatus(env: Env, keys: KeyName[]) {
  return {
    links: keys.map((key) => ({ key, ...keyStatus(env(keySecret(key))) })),
    api: { set: API_SECRETS.every((k) => !!env(k)?.trim()) },
  };
}

export interface Adapter { unlock(key: KeyName): Promise<UnlockResult>; ready(key: KeyName): boolean }

/** The key's link only when it is a plain https link on a normal host, else null. Never logged. */
export function linkUrlOf(value: string | undefined): string | null {
  if (!value || !value.trim()) return null;
  try {
    const u = new URL(value.trim());
    return u.protocol === 'https:' && HOST.test(u.hostname) && !u.username && !u.password ? u.toString() : null;
  } catch { return null; }
}

/** The link adapter: the key must be set; a press hands the eKey page link to the phone (code link_page). It never calls the link itself. */
export function linkAdapter(env: Env): Adapter {
  return {
    ready: (key) => KEY_RE.test(key) && keyStatus(env(keySecret(key))).set,
    unlock: (key) => {
      const url = KEY_RE.test(key) ? linkUrlOf(env(keySecret(key))) : null;
      return Promise.resolve(url ? { opened: false, code: 'link_page', url } : { opened: false, code: 'key_not_a_link' });
    },
  };
}

export async function md5Hex(s: string): Promise<string> {
  return encodeHex(await stdCrypto.subtle.digest('MD5', new TextEncoder().encode(s)));
}

/** TTLock Open API. One token per press (no cache across isolates), 10 s timeout each, errcode 0 is the only success. */
export function ttlockApiAdapter(env: Env, fetchFn: Fetch, nowMs: () => number): Adapter {
  const base = (env('TTLOCK_API_BASE') || 'https://euapi.ttlock.com').replace(/\/+$/, '');
  const form = (o: Record<string, string>) => new URLSearchParams(o).toString();
  const post = (path: string, body: string) => fetchFn(`${base}${path}`, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body, signal: AbortSignal.timeout(10_000),
  });
  return {
    ready: () => API_SECRETS.every((k) => !!env(k)?.trim()) && /^https:\/\//.test(base),
    async unlock() {
      const v = Object.fromEntries(API_SECRETS.map((k) => [k, env(k)?.trim() ?? ''])) as Record<(typeof API_SECRETS)[number], string>;
      if (API_SECRETS.some((k) => !v[k])) return { opened: false, code: 'api_not_set' };
      try {
        const t = await post('/oauth2/token', form({ client_id: v.TTLOCK_CLIENT_ID, client_secret: v.TTLOCK_CLIENT_SECRET, username: v.TTLOCK_USERNAME, password: await md5Hex(v.TTLOCK_PASSWORD) }));
        const tj = await t.json().catch(() => null) as { access_token?: string } | null;
        if (!t.ok || !tj?.access_token) return { opened: false, code: 'api_token_failed' };
        const u = await post('/v3/lock/unlock', form({ clientId: v.TTLOCK_CLIENT_ID, accessToken: tj.access_token, lockId: v.TTLOCK_LOCK_ID, date: String(nowMs()) }));
        const uj = await u.json().catch(() => null) as { errcode?: number } | null;
        if (u.ok && uj && uj.errcode === 0) return { opened: true, code: 'opened' };
        // The gateway's own errcode is a number; it is passed on only as a bounded code, never with its message text.
        const n = typeof uj?.errcode === 'number' && Number.isInteger(uj.errcode) && Math.abs(uj.errcode) < 1_000_000 ? uj.errcode : null;
        return { opened: false, code: n === null ? 'api_unlock_failed' : `api_err_${n < 0 ? 'm' : ''}${Math.abs(n)}` };
      } catch { return { opened: false, code: 'api_unreachable' }; }
    },
  };
}

export function pickAdapter(kind: AdapterKind, env: Env, fetchFn: Fetch, nowMs: () => number): Adapter {
  return kind === 'ttlock_api' ? ttlockApiAdapter(env, fetchFn, nowMs) : linkAdapter(env);
}

// ---- owner-only page check -------------------------------------------------------------------------------------------------------------
// Opens the eKey page with a plain GET (it shows a button; opening it does not unlock) and up to 4 same-host scripts, and returns only their
// shape: the title, script paths and short snippets around the word "unlock". Every part of the link's own path and query, every run of 12+
// letters or digits (tokens, ids) and every run of 4+ digits (codes), is masked before anything leaves this function. Never the URL itself.
export type PageShape = { host: string | null; status: number; title: string; scripts: string[]; hints: string[] };

export function maskText(s: string, secretParts: string[]): string {
  let out = s;
  for (const p of secretParts) if (p.length >= 4) out = out.split(p).join('•••');
  return out.replace(/[A-Za-z0-9_\-+=]{12,}/g, '•••').replace(/[0-9]{4,}/g, '•••').replace(/https?:\/\/[^\s"'<>]+/g, (m) => {
    try { return `${new URL(m).hostname}/•••`; } catch { return '•••'; }
  });
}

export function secretPartsOf(url: URL): string[] {
  const parts = [...url.pathname.split('/'), ...url.search.replace(/^\?/, '').split(/[&=]/), url.hash.replace(/^#/, '')]
    .map((p) => { try { return decodeURIComponent(p); } catch { return p; } });
  return [...new Set(parts.filter((p) => p.length >= 4))].sort((a, b) => b.length - a.length);
}

export function shapeOf(html: string, scripts: { path: string; text: string }[], secretParts: string[]): Omit<PageShape, 'host' | 'status'> {
  const title = maskText((/<title[^>]*>([^<]{0,120})/i.exec(html)?.[1] ?? '').trim(), secretParts).slice(0, 80);
  const hints: string[] = [];
  // Mask the whole text first, then cut the snippets, so a cut can never leave part of a secret behind.
  for (const raw of [html, ...scripts.map((s) => s.text)]) {
    const src = maskText(raw.replace(/\s+/g, ' '), secretParts);
    const re = /unlock/gi;
    let m: RegExpExecArray | null;
    while ((m = re.exec(src)) && hints.length < 12) hints.push(src.slice(Math.max(0, m.index - 60), m.index + 60));
  }
  return { title, scripts: scripts.map((s) => maskText(s.path, secretParts).slice(0, 80)), hints };
}

export async function inspectLinkPage(value: string | undefined, fetchFn: Fetch): Promise<PageShape | { error: string }> {
  if (!value?.trim()) return { error: 'key_not_set' };
  let url: URL;
  try { url = new URL(value.trim()); } catch { return { error: 'key_not_a_link' }; }
  if (url.protocol !== 'https:') return { error: 'key_not_https' };
  const host = HOST.test(url.hostname) ? url.hostname : null;
  const parts = secretPartsOf(url);
  try {
    const r = await fetchFn(url.toString(), { method: 'GET', redirect: 'manual', signal: AbortSignal.timeout(10_000) });
    const html = (await r.text()).slice(0, 200_000);
    const srcs = [...html.matchAll(/<script[^>]+src=["']([^"']+)["']/gi)].map((m) => m[1]).slice(0, 8);
    const scripts: { path: string; text: string }[] = [];
    for (const s of srcs) {
      if (scripts.length >= 4) break;
      let su: URL;
      try { su = new URL(s, url); } catch { continue; }
      if (su.hostname !== url.hostname || su.protocol !== 'https:') { scripts.push({ path: `${su.hostname}${su.pathname}`, text: '' }); continue; }
      const sr = await fetchFn(su.toString(), { method: 'GET', redirect: 'manual', signal: AbortSignal.timeout(10_000) }).catch(() => null);
      scripts.push({ path: su.pathname, text: sr && sr.ok ? (await sr.text()).slice(0, 400_000) : '' });
    }
    return { host, status: r.status, ...shapeOf(html, scripts, parts) };
  } catch { return { error: 'page_unreachable' }; }
}

// ---- may the eKey page be shown inside the Staff app? (Lloyd 2026-12-19: "everything happens in the app") -----------------------------
// Only the host's ROOT page is asked (a HEAD, no key path, no query), never the key link itself. The answer is read from its framing headers:
// X-Frame-Options of any kind, or a CSP frame-ancestors that does not let the Staff app's origin in, means "no". Any doubt means "no", and the
// phone then opens the page in the browser as before.
export const STAFF_ORIGIN = 'https://cascadereservations-del.github.io';

export function frameAllowed(h: Headers, origin = STAFF_ORIGIN): boolean {
  if ((h.get('x-frame-options') ?? '').trim()) return false;
  const csp = h.get('content-security-policy') ?? '';
  const fa = csp.split(';').map((d) => d.trim()).find((d) => /^frame-ancestors(\s|$)/i.test(d));
  if (!fa) return true;
  const srcs = fa.split(/\s+/).slice(1).map((x) => x.toLowerCase());
  return srcs.some((x) => x === '*' || x === 'https:' || x === origin || x === `${origin}/`);
}

export async function pageFrameable(link: string, fetchFn: Fetch): Promise<boolean> {
  let host: string;
  try { const u = new URL(link); if (u.protocol !== 'https:' || !HOST.test(u.hostname)) return false; host = u.hostname; } catch { return false; }
  try {
    const r = await fetchFn(`https://${host}/`, { method: 'HEAD', redirect: 'manual', signal: AbortSignal.timeout(4_000) });
    return r.status < 500 && frameAllowed(r.headers);
  } catch { return false; }
}
