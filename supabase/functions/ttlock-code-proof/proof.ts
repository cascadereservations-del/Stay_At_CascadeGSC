// ttlock-code-proof (2026-12-24, ONE-TIME). Owner's yes 2026-12-24 14:59 ("Yes" to "Should I run the lock test on Dec 26?"):
// one test code is added through the gateway, tried by staff at the keypad, changed, then deleted (Dec 26, noon to 2 PM, unit empty).
// It proves this lock takes a 4-digit custom code added through the gateway before any door-code work is built.
// It NEVER unlocks: there is no unlock call in this file. Its only lock changes are add, change and delete of ITS OWN test code.
// The test code also expires by itself 2 hours after it is added, so a failed run leaves nothing behind for long.
// Caller: the one-time TTLOCK_TEST_TOKEN (32+ chars), set for the run and unset after. No secret, token or other code is ever returned.
import { crypto as stdCrypto } from 'jsr:@std/crypto@1';
import { encodeHex } from 'jsr:@std/encoding@1/hex';

export type Env = (k: string) => string | undefined;
export type Fetch = (input: string, init?: RequestInit) => Promise<Response>;
const REQUIRED = ['TTLOCK_CLIENT_ID', 'TTLOCK_CLIENT_SECRET', 'TTLOCK_USERNAME', 'TTLOCK_PASSWORD'] as const;
export const TEST_NAME = 'Cascade test code (delete)';
const WEAK = /^(\d)\1{3}$|^(0123|1234|2345|3456|4567|5678|6789|9876|8765|7654|6543|5432|4321|3210)$/;

async function md5Hex(s: string) { return encodeHex(await stdCrypto.subtle.digest('MD5', new TextEncoder().encode(s))); }
function sameText(a: string, b: string) { if (!a || !b || a.length !== b.length) return false; let d = 0; for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i); return d === 0; }
const clean = (x: unknown, n = 120) => typeof x === 'string' ? x.replace(/[^\p{L}\p{N} .,:;'()_-]/gu, '').slice(0, n) : null;
const json = (d: unknown, status = 200) => new Response(JSON.stringify(d, null, 2), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
export function testCode(rand: () => number): string {
  for (;;) { const c = String(Math.floor(rand() * 10000)).padStart(4, '0'); if (!WEAK.test(c)) return c; }
}

export async function handle(req: Request, env: Env, fetchFn: Fetch, nowMs: () => number, rand: () => number = Math.random): Promise<Response> {
  if (req.method !== 'POST') return json({ ok: false, error: 'post_only' }, 405);
  const bearer = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
  const once = env('TTLOCK_TEST_TOKEN')?.trim() ?? '';
  if (!(once.length >= 32 && sameText(bearer, once))) return json({ ok: false, error: 'not_allowed' }, 403);
  const missing = REQUIRED.filter((k) => !env(k)?.trim());
  if (missing.length) return json({ ok: false, step: 'secrets', missing });
  const body = await req.json().catch(() => ({})) as Record<string, unknown>;
  const action = String(body.action ?? '');
  if (!['add', 'check', 'change', 'delete', 'types'].includes(action)) return json({ ok: false, error: 'action must be add, check, change, delete or types' }, 400);
  const v = (k: string) => env(k)!.trim();
  const base = (env('TTLOCK_API_BASE') || 'https://euapi.ttlock.com').trim().replace(/\/+$/, '');
  const post = async (path: string, o: Record<string, string>) => {
    const r = await fetchFn(`${base}${path}`, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams(o).toString(), signal: AbortSignal.timeout(20_000) });
    return { status: r.status, j: await r.json().catch(() => null) as Record<string, unknown> | null };
  };
  const err = (j: Record<string, unknown> | null) => ({ errcode: typeof j?.errcode === 'number' ? j.errcode : null, errmsg: clean(j?.errmsg ?? j?.description ?? j?.error) });
  const okCall = (j: Record<string, unknown> | null) => !!j && (j.errcode === undefined || j.errcode === 0);
  try {
    const t = await post('/oauth2/token', { client_id: v('TTLOCK_CLIENT_ID'), client_secret: v('TTLOCK_CLIENT_SECRET'), username: v('TTLOCK_USERNAME'), password: await md5Hex(v('TTLOCK_PASSWORD')) });
    const token = typeof t.j?.access_token === 'string' ? t.j.access_token : '';
    if (!token) return json({ ok: false, step: 'sign_in', http: t.status, ...err(t.j) });
    const cid = v('TTLOCK_CLIENT_ID');
    const l = await post('/v3/lock/list', { clientId: cid, accessToken: token, pageNo: '1', pageSize: '20', date: String(nowMs()) });
    const list = Array.isArray(l.j?.list) ? l.j!.list as Record<string, unknown>[] : [];
    const set = env('TTLOCK_LOCK_ID')?.trim();
    const lock = set ? list.find((x) => String(x.lockId) === set) : list.length === 1 ? list[0] : undefined;
    if (!lock) return json({ ok: false, step: 'lock', reason: list.length ? 'more than one lock: set TTLOCK_LOCK_ID' : 'no lock found', ...err(l.j) });
    const lockId = String(lock.lockId);
    const base3 = { clientId: cid, accessToken: token, lockId };
    const now = nowMs();
    const id = String(body.keyboardPwdId ?? '');
    if ((action === 'change' || action === 'delete') && !/^\d+$/.test(id)) return json({ ok: false, error: 'keyboardPwdId from the add step is needed' }, 400);

    if (action === 'add') {
      const code = testCode(rand);
      const start = now - 60_000, end = now + 2 * 3600_000;
      const r = await post('/v3/keyboardPwd/add', { ...base3, keyboardPwd: code, keyboardPwdName: TEST_NAME, startDate: String(start), endDate: String(end), addType: '2', date: String(now) });
      if (!okCall(r.j) || r.j?.keyboardPwdId === undefined) return json({ ok: false, step: 'add', http: r.status, ...err(r.j) });
      // The test code is returned once, for the owner to pass to the staff member. It is not a guest or staff code and it expires in 2 hours.
      return json({ ok: true, step: 'add', test_code: code, keyboardPwdId: r.j.keyboardPwdId, valid_from: new Date(start).toISOString(), valid_to: new Date(end).toISOString(), added_at: now });
    }
    if (action === 'check') {
      const code = String(body.test_code ?? ''), since = Number(body.since ?? 0);
      if (!/^\d{4}$/.test(code) || !Number.isFinite(since) || since <= 0) return json({ ok: false, error: 'test_code and since (added_at) are needed' }, 400);
      const r = await post('/v3/lockRecord/list', { ...base3, startDate: String(since - 60_000), endDate: String(now + 60_000), pageNo: '1', pageSize: '100', date: String(now) });
      if (!Array.isArray(r.j?.list)) return json({ ok: false, step: 'check', http: r.status, ...err(r.j) });
      const hits = (r.j!.list as Record<string, unknown>[]).filter((x) => x.recordType === 4 && String(x.keyboardPwd ?? '') === code)
        .map((x) => ({ success: x.success === 1, at: typeof x.lockDate === 'number' ? new Date(x.lockDate).toISOString() : null, upload_delay_s: typeof x.lockDate === 'number' && typeof x.serverDate === 'number' ? Math.round((x.serverDate - x.lockDate) / 1000) : null }));
      return json({ ok: true, step: 'check', used: hits.length > 0, entries: hits });
    }
    if (action === 'change') {
      const end = now + 30 * 60_000;
      const r = await post('/v3/keyboardPwd/change', { ...base3, keyboardPwdId: id, startDate: String(now - 60_000), endDate: String(end), changeType: '2', date: String(now) });
      return json(okCall(r.j) ? { ok: true, step: 'change', new_valid_to: new Date(end).toISOString() } : { ok: false, step: 'change', http: r.status, ...err(r.j) });
    }
    if (action === 'delete') {
      const r = await post('/v3/keyboardPwd/delete', { ...base3, keyboardPwdId: id, deleteType: '2', date: String(now) });
      return json(okCall(r.j) ? { ok: true, step: 'delete' } : { ok: false, step: 'delete', http: r.status, ...err(r.j) });
    }
    // types: read-only count of record types across all records, and how late records reach TTLock (serverDate - lockDate).
    const counts: Record<string, number> = {}; const delays: number[] = []; let page = 1, total = 0;
    for (; page <= 20; page++) {
      const r = await post('/v3/lockRecord/list', { ...base3, startDate: '0', endDate: '0', pageNo: String(page), pageSize: '100', date: String(nowMs()) });
      const recs = Array.isArray(r.j?.list) ? r.j!.list as Record<string, unknown>[] : null;
      if (!recs) return json({ ok: false, step: 'types', page, http: r.status, ...err(r.j) });
      for (const x of recs) { const k = String(x.recordType); counts[k] = (counts[k] ?? 0) + 1; if (typeof x.lockDate === 'number' && typeof x.serverDate === 'number') delays.push(Math.round((x.serverDate - x.lockDate) / 1000)); }
      total += recs.length; if (recs.length < 100) break;
    }
    delays.sort((a, b) => a - b);
    const pct = (p: number) => delays.length ? delays[Math.min(delays.length - 1, Math.floor(p * delays.length))] : null;
    return json({ ok: true, step: 'types', records: total, record_types: counts, upload_delay_s: { median: pct(0.5), p90: pct(0.9), max: delays.length ? delays[delays.length - 1] : null } });
  } catch (e) {
    return json({ ok: false, error: e instanceof Error ? clean(e.name) : 'failed' });
  }
}
