// ttlock-code-list (2026-12-24, ONE-TIME, READ-ONLY). Lists every passcode on every lock of the TTLock account, so the owner can compare
// what is really on the door with the booking list. It signs in, lists the locks, reads EVERY page of each lock's passcode list, and
// counts the IC cards. It can only call the read paths in READ_PATHS: no add, change, delete, unlock or lock path exists in this file,
// and ttPost refuses any other path before fetch is called.
// Caller check: POST with "Authorization: Bearer <TTLOCK_TEST_TOKEN>", a random one-time secret (32+ chars) set for this run only.
// The passcodes go back to the caller in the response only. Logs carry counts and error codes only: never digits, names or the body.
// Deploy, call once from the laptop chat, then delete it and unset TTLOCK_TEST_TOKEN (CODE-LIST-RUN.md).
import { crypto as stdCrypto } from 'jsr:@std/crypto@1';
import { encodeHex } from 'jsr:@std/encoding@1/hex';

export type Env = (k: string) => string | undefined;
export type Fetch = (input: string, init?: RequestInit) => Promise<Response>;
type Obj = Record<string, unknown>;

export const READ_PATHS: ReadonlySet<string> = new Set([
  '/oauth2/token',
  '/v3/lock/list',
  '/v3/lock/listKeyboardPwd',
  '/v3/identityCard/list',
]);
const REQUIRED = ['TTLOCK_CLIENT_ID', 'TTLOCK_CLIENT_SECRET', 'TTLOCK_USERNAME', 'TTLOCK_PASSWORD'] as const;
export const PAGE_SIZE = 100;
export const MAX_PAGES = 50;
const TYPE_NAMES: Record<number, string> = {
  1: 'one-time', 2: 'permanent', 3: 'period', 4: 'delete', 5: 'weekend cyclic', 6: 'daily cyclic', 7: 'workday cyclic',
  8: 'monday cyclic', 9: 'tuesday cyclic', 10: 'wednesday cyclic', 11: 'thursday cyclic', 12: 'friday cyclic', 13: 'saturday cyclic', 14: 'sunday cyclic',
};

export async function md5Hex(s: string): Promise<string> {
  return encodeHex(await stdCrypto.subtle.digest('MD5', new TextEncoder().encode(s)));
}
// Constant-time: both sides are hashed to 32 bytes first, so neither the length nor the first differing byte shows in the timing.
export async function sameSecret(a: string, b: string): Promise<boolean> {
  if (!a || !b) return false;
  const h = async (s: string) => new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s)));
  const [x, y] = await Promise.all([h(a), h(b)]);
  let d = 0;
  for (let i = 0; i < x.length; i++) d |= x[i] ^ y[i];
  return d === 0;
}
// TTLock error text: printable only, runs of 4+ digits masked (a code or an id can sit in an error message).
export const mask = (x: unknown, n = 160): string | null =>
  typeof x === 'string' ? x.replace(/[^\p{L}\p{N} .,:;'()_-]/gu, '').replace(/\d{4,}/g, '****').slice(0, n) : null;
// Asia/Manila is UTC+8 all year (no daylight saving).
export function manila(ms: unknown): string | null {
  if (typeof ms !== 'number' || !Number.isFinite(ms) || ms <= 0) return null;
  const d = new Date(ms + 8 * 3600_000);
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getUTCFullYear()}-${p(d.getUTCMonth() + 1)}-${p(d.getUTCDate())} ${p(d.getUTCHours())}:${p(d.getUTCMinutes())}`;
}
const json = (d: unknown, status = 200) =>
  new Response(JSON.stringify(d, null, 2), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
const num = (x: unknown) => (typeof x === 'number' && Number.isFinite(x) ? x : null);
const err = (j: Obj | null) => ({ errcode: num(j?.errcode), errmsg: mask(j?.errmsg ?? j?.description ?? j?.error_description ?? j?.error) });

export class NotReadOnly extends Error {}
export function ttPost(fetchFn: Fetch, base: string) {
  return async (path: string, o: Record<string, string>): Promise<{ status: number; j: Obj | null }> => {
    if (!READ_PATHS.has(path)) throw new NotReadOnly('path not allowed');
    const r = await fetchFn(`${base}${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams(o).toString(),
      signal: AbortSignal.timeout(15_000),
    });
    return { status: r.status, j: (await r.json().catch(() => null)) as Obj | null };
  };
}

export function shapeCode(x: Obj) {
  const type = num(x.keyboardPwdType);
  const start = num(x.startDate);
  const end = num(x.endDate);
  const noEnd = type === 2 || !end;
  const pwd = typeof x.keyboardPwd === 'string' ? x.keyboardPwd : typeof x.keyboardPwd === 'number' ? String(x.keyboardPwd) : null;
  return {
    keyboardPwdName: typeof x.keyboardPwdName === 'string' ? x.keyboardPwdName.slice(0, 80) : null,
    keyboardPwd: pwd,
    keyboardPwdType: type,
    typeName: type === null ? null : (TYPE_NAMES[type] ?? `type ${type}`),
    startDate: start,
    startManila: manila(start),
    endDate: end,
    endManila: noEnd ? 'no end' : manila(end),
    noEnd,
    isCustom: x.isCustom === 1 ? true : x.isCustom === 0 ? false : null,
    status: num(x.status),
    senderUsername: typeof x.senderUsername === 'string' ? x.senderUsername.slice(0, 80) : null,
  };
}

export async function handle(req: Request, env: Env, fetchFn: Fetch, nowMs: () => number): Promise<Response> {
  if (req.method !== 'POST') return json({ ok: false, error: 'post_only' }, 405);
  const bearer = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '').trim();
  if (!bearer) return json({ ok: false, error: 'no_token' }, 401);
  const once = env('TTLOCK_TEST_TOKEN')?.trim() ?? '';
  if (once.length < 32 || !(await sameSecret(bearer, once))) return json({ ok: false, error: 'not_allowed' }, 403);
  const missing = REQUIRED.filter((k) => !env(k)?.trim());
  if (missing.length) return json({ ok: false, step: 'secrets', missing });
  const v = (k: string) => env(k)!.trim();
  const base = (env('TTLOCK_API_BASE') || 'https://euapi.ttlock.com').trim().replace(/\/+$/, '');
  const post = ttPost(fetchFn, base);
  const out: Obj = { ok: false, read_only: true, unlock_called: false, api: base.replace(/^https:\/\//, ''), read_at_manila: manila(nowMs()) };
  try {
    const t = await post('/oauth2/token', { client_id: v('TTLOCK_CLIENT_ID'), client_secret: v('TTLOCK_CLIENT_SECRET'), username: v('TTLOCK_USERNAME'), password: await md5Hex(v('TTLOCK_PASSWORD')) });
    const token = typeof t.j?.access_token === 'string' ? t.j.access_token : '';
    if (!token) {
      const e = err(t.j);
      console.log(`ttlock-code-list: sign_in failed http=${t.status} errcode=${e.errcode}`);
      return json({ ...out, step: 'sign_in', http: t.status, ...e });
    }
    const cid = v('TTLOCK_CLIENT_ID');
    const l = await post('/v3/lock/list', { clientId: cid, accessToken: token, pageNo: '1', pageSize: '100', date: String(nowMs()) });
    const locks = Array.isArray(l.j?.list) ? (l.j!.list as Obj[]) : null;
    if (!locks) {
      const e = err(l.j);
      console.log(`ttlock-code-list: lock_list failed http=${l.status} errcode=${e.errcode}`);
      return json({ ...out, step: 'lock_list', http: l.status, ...e });
    }
    const result: Obj[] = [];
    for (const lock of locks) {
      const lockId = String(lock.lockId ?? '');
      const passcodes: ReturnType<typeof shapeCode>[] = [];
      let total: number | null = null;
      let pagesRead = 0;
      let pageError: Obj | null = null;
      let done = false;
      for (let pageNo = 1; pageNo <= MAX_PAGES; pageNo++) {
        const p = await post('/v3/lock/listKeyboardPwd', { clientId: cid, accessToken: token, lockId, pageNo: String(pageNo), pageSize: String(PAGE_SIZE), date: String(nowMs()) });
        const list = Array.isArray(p.j?.list) ? (p.j!.list as Obj[]) : null;
        if (!list) { pageError = { page: pageNo, http: p.status, ...err(p.j) }; break; }
        pagesRead++;
        total = num(p.j?.total) ?? total;
        passcodes.push(...list.map(shapeCode));
        const pages = num(p.j?.pages);
        if (list.length === 0) { done = true; break; }
        if (pages !== null && pageNo >= pages) { done = true; break; }
        if (pages === null && total !== null && passcodes.length >= total) { done = true; break; }
        if (pages === null && total === null && list.length < PAGE_SIZE) { done = true; break; }
      }
      let icCount: number | null = null;
      const ic = await post('/v3/identityCard/list', { clientId: cid, accessToken: token, lockId, pageNo: '1', pageSize: '20', date: String(nowMs()) });
      if (Array.isArray(ic.j?.list)) icCount = num(ic.j?.total) ?? (ic.j!.list as unknown[]).length;
      passcodes.sort((a, b) => (a.startDate ?? 0) - (b.startDate ?? 0));
      const entry: Obj = {
        lockAlias: typeof lock.lockAlias === 'string' ? lock.lockAlias.slice(0, 60) : null,
        passcodes,
        total: total ?? passcodes.length,
        pages_read: pagesRead,
        all_pages_read: done && !pageError,
        ic_card_count: icCount,
      };
      if (pageError) entry.error = pageError;
      console.log(`ttlock-code-list: lock ${result.length + 1}: codes=${passcodes.length} total=${total ?? 'n/a'} pages=${pagesRead} ic=${icCount ?? 'n/a'}${pageError ? ` page_errcode=${pageError.errcode}` : ''}`);
      result.push(entry);
    }
    out.locks = result;
    out.ok = result.every((x) => !x.error);
    return json(out);
  } catch (e) {
    const name = e instanceof Error ? mask(e.name, 40) : 'failed';
    console.log(`ttlock-code-list: stopped error=${name}`);
    return json({ ...out, error: name });
  }
}
