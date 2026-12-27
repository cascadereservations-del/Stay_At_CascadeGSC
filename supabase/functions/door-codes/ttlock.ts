// door-codes: the TTLock Open API calls this function may make, and no others. Sign-in as ttlock-api-check (proven 24 Dec 2026); add, change and
// delete as ttlock-code-proof; the lock records read as both. It can only add, change and delete timed guest codes and read records.
// Read-only, before an add (lock_writes on) or for a code waiting in the app (adopt only, lock_writes off): the lock's passcode list, so digits already
// set on the lock by hand are kept, never added twice. The lock records are read for a Test (read-only).
// Read-only, on every run (owner, 24 Dec 16:32): the battery (lock list electricQuantity), the gateway (gateway list isOnline) and the last entry.
// door_lock_codes_20270206 (reads only): the passcode list (every page, at most 500; null when not read whole) for the database's copy of the lock list,
// and the records read once when a code is tied to its lock entry (its use history). The sign-in is reused from a cache while it has more than a day left.
// There is no open-the-door call here, and post() refuses any path outside PATHS, so none can be added by mistake.
import { crypto as stdCrypto } from 'jsr:@std/crypto@1';
import { encodeHex } from 'jsr:@std/encoding@1/hex';

export type Env = (k: string) => string | undefined;
export type Fetch = (input: string, init?: RequestInit) => Promise<Response>;
export const TTLOCK_SECRETS = ['TTLOCK_CLIENT_ID', 'TTLOCK_CLIENT_SECRET', 'TTLOCK_USERNAME', 'TTLOCK_PASSWORD'] as const;
export const PATHS = ['/oauth2/token', '/v3/lock/list', '/v3/gateway/list', '/v3/keyboardPwd/add', '/v3/keyboardPwd/change', '/v3/keyboardPwd/delete',
  '/v3/lockRecord/list', '/v3/lock/listKeyboardPwd'] as const;

export type LockAnswer = { ok: true; pwdId: number | null } | { ok: false; errcode: number | null; errmsg: string | null };
export type LockRecord = { type: number; success: boolean; code: string; lockDate: number };
/** One passcode on the lock (listKeyboardPwd): its id, digits, name, type (2 permanent, 3 timed, others) and window in ms (0 = none given). */
export type LockPasscode = { id: number; code: string; name: string; type: number; startMs: number; endMs: number };
/** What the lock list says of the lock: battery % (electricQuantity) and whether it is bound to a gateway (hasGateway). null = not given. */
export type LockInfo = { battery: number | null; hasGateway: boolean | null };
/** The last time the door was opened, and how (passcode, ic card, app...). Never the digits. */
/** uses (door_code_safeguards): the successful passcode entries in the same read (one call), newest first, for the codes' last use; never logged. Left out when none. */
export type LockEntry = { at: number; type: string; uses?: { code: string; at: number }[] };
/** TTLock record types that mean the door was opened, by what (TTLock's recordType list). Anything else (auto lock, door sensor...) is not an entry. */
export const ENTRY_TYPES: Readonly<Record<number, string>> = { 1: 'app', 4: 'passcode', 7: 'ic card', 8: 'fingerprint', 10: 'key', 12: 'gateway', 49: 'ic card', 55: 'remote' };
/** door_app_r2: one line for Door activity. code only for a successful keypad entry, so the database can name it; a wrong code's digits are never taken.
 *  The record list has no id field, so id is time + type + success. */
export type DoorRec = { id: string; at_ms: number; action: 'open' | 'close' | 'failed'; method: string; code?: string; name?: string };
const OPEN_BY: Readonly<Record<number, string>> = { 1: 'app', 3: 'gateway', 4: 'passcode', 7: 'card', 8: 'fingerprint', 9: 'other', 10: 'key', 12: 'gateway', 32: 'inside', 46: 'key', 49: 'card', 55: 'remote' };
const CLOSE_BY: Readonly<Record<number, string>> = { 11: 'app', 33: 'fingerprint', 34: 'passcode', 35: 'card', 36: 'key', 37: 'remote', 45: 'auto', 47: 'key' };
export function doorRec(x: Record<string, unknown>): DoorRec | null {
  const type = typeof x.recordType === 'number' ? x.recordType : -1, at = typeof x.lockDate === 'number' ? x.lockDate : 0, ok = x.success === 1;
  if (at <= 0) return null;
  const base = { id: `${at}-${type}-${ok ? 1 : 0}`, at_ms: at };
  if (type === 48 || (type === 4 && !ok)) return { ...base, action: 'failed', method: 'passcode' };
  if (!ok) return null;
  if (CLOSE_BY[type]) return { ...base, action: 'close', method: CLOSE_BY[type] };
  if (!OPEN_BY[type]) return null; // door sensor, tamper and the like
  const code = String(x.keyboardPwd ?? '');
  return { ...base, action: 'open', method: OPEN_BY[type], ...(type === 4 && /^[0-9]{4,9}$/.test(code) ? { code } : {}) };
}
export interface TTLock {
  add(code: string, name: string, startMs: number, endMs: number): Promise<LockAnswer>;
  change(pwdId: number, name: string, startMs: number, endMs: number): Promise<LockAnswer>;
  remove(pwdId: number): Promise<LockAnswer>;
  /** Records since sinceMs (a minute of slack each side), newest pages first, at most 300. null = the read failed. */
  records(sinceMs: number): Promise<LockRecord[] | null>;
  /** Every passcode on the lock (at most 500), read-only. null = the read failed. */
  passcodes(): Promise<LockPasscode[] | null>;
  /** From the lock list read at sign-in. */
  info: LockInfo;
  /** true / false from the gateway list (any gateway online); false when the lock has no gateway; null when it cannot be told. */
  gatewayOnline(): Promise<boolean | null>;
  /** The newest successful entry of the last 24 hours, or null (none, or the read failed). seen: filled with the Door activity lines of the same read. */
  lastEntry(seen?: DoorRec[]): Promise<LockEntry | null>;
}
/** cached: this run reused the saved sign-in (no /oauth2/token call). */
export type Connected = { ok: true; lock: TTLock; cached?: boolean } | { ok: false; step: 'secrets' | 'sign_in' | 'lock'; errcode: number | null; errmsg: string | null };
/** door_lock_codes_20270206: the TTLock sign-in cache (door_lock_token_v1 / _put_v1). get: a token with more than a day left, or null; put(null) clears.
 *  The token is never logged or returned. Absent = sign in every run, as before. */
export type TokenCache = { get: () => Promise<string | null>; put: (token: string | null, expiresAtMs: number | null) => Promise<void> };

export async function md5Hex(s: string): Promise<string> {
  return encodeHex(await stdCrypto.subtle.digest('MD5', new TextEncoder().encode(s)));
}
/** TTLock's own words, cut short, without anything that could be a code (4 or more digits in a row). */
export const cleanMsg = (x: unknown): string | null =>
  typeof x === 'string' ? x.replace(/[^\p{L}\p{N} .,:;'()_-]/gu, '').replace(/\d{4,}/g, '#').slice(0, 120) || null : null;

export async function connectTTLock(env: Env, fetchFn: Fetch, nowMs: () => number, cache?: TokenCache): Promise<Connected> {
  const missing = TTLOCK_SECRETS.filter((k) => !env(k)?.trim());
  if (missing.length) return { ok: false, step: 'secrets', errcode: null, errmsg: `missing ${missing.join(', ')}` };
  const v = (k: string) => env(k)!.trim();
  const base = (env('TTLOCK_API_BASE') || 'https://euapi.ttlock.com').trim().replace(/\/+$/, '');
  const post = async (path: (typeof PATHS)[number], o: Record<string, string>) => {
    if (!(PATHS as readonly string[]).includes(path)) throw new Error('path_not_allowed');
    const r = await fetchFn(`${base}${path}`, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams(o).toString(), signal: AbortSignal.timeout(20_000) });
    return await r.json().catch(() => null) as Record<string, unknown> | null;
  };
  const err = (j: Record<string, unknown> | null) => ({ errcode: typeof j?.errcode === 'number' ? j.errcode : null, errmsg: cleanMsg(j?.errmsg ?? j?.description ?? j?.error_description ?? j?.error) });
  const okCall = (j: Record<string, unknown> | null) => !!j && (j.errcode === undefined || j.errcode === 0);
  const answer = (j: Record<string, unknown> | null): LockAnswer => okCall(j)
    ? { ok: true, pwdId: typeof j?.keyboardPwdId === 'number' ? j.keyboardPwdId : null }
    : { ok: false, ...err(j) };
  const guarded = async (f: () => Promise<LockAnswer>): Promise<LockAnswer> => {
    try { return await f(); } catch (e) { return { ok: false, errcode: null, errmsg: cleanMsg(e instanceof Error ? e.name : 'failed') }; }
  };

  const clientId = v('TTLOCK_CLIENT_ID');
  // door_lock_codes_20270206: a saved sign-in is reused until a day before it expires (one call less every run); a lock list refused with it signs in again
  const signIn = async (): Promise<{ token: string } | { fail: Connected }> => {
    let t: Record<string, unknown> | null;
    try {
      t = await post('/oauth2/token', { client_id: v('TTLOCK_CLIENT_ID'), client_secret: v('TTLOCK_CLIENT_SECRET'), username: v('TTLOCK_USERNAME'), password: await md5Hex(v('TTLOCK_PASSWORD')) });
    } catch (e) { return { fail: { ok: false, step: 'sign_in', errcode: null, errmsg: cleanMsg(e instanceof Error ? e.name : 'failed') } }; }
    const tok = typeof t?.access_token === 'string' ? t.access_token : '';
    if (!tok) return { fail: { ok: false, step: 'sign_in', ...err(t) } };
    const secs = typeof t?.expires_in === 'number' && t.expires_in > 0 ? t.expires_in : null;
    if (cache) await cache.put(tok, secs ? nowMs() + secs * 1000 : null).catch(() => {});
    return { token: tok };
  };
  type ListAnswer = { j: Record<string, unknown> | null } | { e: unknown };
  const listLocks = async (tok: string): Promise<ListAnswer> => {
    try { return { j: await post('/v3/lock/list', { clientId, accessToken: tok, pageNo: '1', pageSize: '20', date: String(nowMs()) }) }; }
    catch (e) { return { e }; }
  };
  const good = (a: ListAnswer | null): a is { j: Record<string, unknown> | null } => !!a && 'j' in a && okCall(a.j) && Array.isArray(a.j?.list);
  let cached = false;
  let token: string | null = cache ? await cache.get().catch(() => null) : null;
  let got: ListAnswer | null = token ? await listLocks(token) : null;
  if (token && good(got)) cached = true;
  else {
    if (token && cache) await cache.put(null, null).catch(() => {});
    const s = await signIn();
    if ('fail' in s) return s.fail;
    token = s.token;
    got = await listLocks(token);
  }
  if (!got || 'e' in got) { const e = got && 'e' in got ? got.e : null; return { ok: false, step: 'lock', errcode: null, errmsg: cleanMsg(e instanceof Error ? e.name : 'failed') }; }
  const l = got.j;
  const list = Array.isArray(l?.list) ? l!.list as Record<string, unknown>[] : [];
  const set = env('TTLOCK_LOCK_ID')?.trim();
  const pick = set ? list.find((x) => String(x.lockId) === set) : list.length === 1 ? list[0] : undefined;
  if (!pick) return { ok: false, step: 'lock', errcode: err(l).errcode, errmsg: list.length ? 'more than one lock: set TTLOCK_LOCK_ID' : 'no lock found' };
  const b = { clientId, accessToken: token!, lockId: String(pick.lockId) };
  const eq = pick.electricQuantity;
  const info: LockInfo = {
    battery: typeof eq === 'number' && Number.isInteger(eq) && eq >= 0 && eq <= 100 ? eq : null,
    hasGateway: pick.hasGateway === 1 ? true : pick.hasGateway === 0 ? false : null,
  };

  return {
    ok: true,
    cached,
    lock: {
      add: (code, name, startMs, endMs) => guarded(async () => answer(await post('/v3/keyboardPwd/add', {
        ...b, keyboardPwd: code, keyboardPwdName: name, startDate: String(startMs), endDate: String(endMs), addType: '2', date: String(nowMs()) }))),
      change: (pwdId, name, startMs, endMs) => guarded(async () => answer(await post('/v3/keyboardPwd/change', {
        ...b, keyboardPwdId: String(pwdId), keyboardPwdName: name, startDate: String(startMs), endDate: String(endMs), changeType: '2', date: String(nowMs()) }))),
      remove: (pwdId) => guarded(async () => answer(await post('/v3/keyboardPwd/delete', { ...b, keyboardPwdId: String(pwdId), deleteType: '2', date: String(nowMs()) }))),
      records: async (sinceMs) => {
        try {
          const out: LockRecord[] = [];
          for (let page = 1; page <= 3; page++) {
            const r = await post('/v3/lockRecord/list', { ...b, startDate: String(sinceMs - 60_000), endDate: String(nowMs() + 60_000), pageNo: String(page), pageSize: '100', date: String(nowMs()) });
            if (!Array.isArray(r?.list)) return null;
            for (const x of r!.list as Record<string, unknown>[]) {
              out.push({ type: typeof x.recordType === 'number' ? x.recordType : -1, success: x.success === 1, code: String(x.keyboardPwd ?? ''), lockDate: typeof x.lockDate === 'number' ? x.lockDate : 0 });
            }
            if ((r!.list as unknown[]).length < 100) break;
          }
          return out;
        } catch { return null; }
      },
      // review fix: whole or nothing. The first page's pages and total say how much there is; every page up to pages is read; the list counts as read only
      // when it holds exactly total entries, each with a numeric id. Anything else (no pages or total, more than 5 pages or 500 entries, an empty page
      // before the last, an entry without a numeric id, a count that does not match) is a failed read (null): nothing is decided from it.
      passcodes: async () => {
        try {
          const out: LockPasscode[] = [];
          let pages = 0, total = -1;
          for (let page = 1; page <= 5; page++) {
            const r = await post('/v3/lock/listKeyboardPwd', { ...b, pageNo: String(page), pageSize: '100', orderBy: '1', date: String(nowMs()) });
            if (!Array.isArray(r?.list)) return null;
            if (page === 1) {
              if (typeof r!.pages !== 'number' || typeof r!.total !== 'number' || !Number.isInteger(r!.pages) || !Number.isInteger(r!.total)) return null;
              pages = r!.pages as number; total = r!.total as number;
              if (total < 0 || total > 500 || pages > 5 || (total > 0 && pages < 1)) return null;
            }
            const list = r!.list as Record<string, unknown>[];
            if (!list.length && out.length < total) return null; // an empty page while entries are still owed
            for (const x of list) {
              if (typeof x.keyboardPwdId !== 'number' || !Number.isInteger(x.keyboardPwdId) || x.keyboardPwdId <= 0) return null;
              out.push({ id: x.keyboardPwdId, code: String(x.keyboardPwd ?? ''), name: typeof x.keyboardPwdName === 'string' ? x.keyboardPwdName : '',
                type: typeof x.keyboardPwdType === 'number' ? x.keyboardPwdType : -1,
                startMs: typeof x.startDate === 'number' ? x.startDate : 0, endMs: typeof x.endDate === 'number' ? x.endDate : 0 });
            }
            if (page >= pages) break;
          }
          return out.length === total ? out : null;
        } catch { return null; }
      },
      info,
      gatewayOnline: async () => {
        if (info.hasGateway === false) return false;
        try {
          const r = await post('/v3/gateway/list', { clientId, accessToken: token, pageNo: '1', pageSize: '20', date: String(nowMs()) });
          const list = Array.isArray(r?.list) ? r!.list as Record<string, unknown>[] : null;
          return list && list.length ? list.some((g) => g.isOnline === 1) : null;
        } catch { return null; }
      },
      lastEntry: async (seen) => {
        try {
          const r = await post('/v3/lockRecord/list', { ...b, startDate: String(nowMs() - 86_400_000), endDate: String(nowMs() + 60_000), pageNo: '1', pageSize: '100', date: String(nowMs()) });
          if (!Array.isArray(r?.list)) return null;
          let best: LockEntry | null = null;
          const uses: { code: string; at: number }[] = [];
          for (const x of r!.list as Record<string, unknown>[]) {
            const type = typeof x.recordType === 'number' ? ENTRY_TYPES[x.recordType] : undefined;
            const at = typeof x.lockDate === 'number' ? x.lockDate : 0;
            if (type && x.success === 1 && at > 0 && (!best || at > best.at)) best = { at, type };
            const line = seen ? doorRec(x) : null;
            if (line) seen!.push(line);
            if (x.recordType === 4 && x.success === 1 && at > 0 && /^[0-9]{4,9}$/.test(String(x.keyboardPwd ?? ''))) uses.push({ code: String(x.keyboardPwd), at });
          }
          if (best && uses.length) best.uses = uses.sort((a, b) => b.at - a.at);
          return best;
        } catch { return null; }
      },
    },
  };
}
