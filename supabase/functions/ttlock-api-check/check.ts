// ttlock-api-check (2026-12-24, ONE-TIME, owner ask: "run the test that you can use and activate the ttlock api before going any live").
// Read-only proof that the TTLock Open API accepts the owner's four secrets. It signs in, lists the account's locks, and reads the newest
// lock records. It NEVER unlocks, never adds or changes anything on the lock. Only a caller holding the project's service role key can run it.
// The answer carries no secret, token, username or passcode: TTLock's own error number and text, lock name, battery, gateway, and record
// types with time and success. Deploy, call once from the laptop release chat, then delete it (supabase functions delete ttlock-api-check).
import { crypto as stdCrypto } from 'jsr:@std/crypto@1';
import { encodeHex } from 'jsr:@std/encoding@1/hex';

export type Env = (k: string) => string | undefined;
export type Fetch = (input: string, init?: RequestInit) => Promise<Response>;
const REQUIRED = ['TTLOCK_CLIENT_ID', 'TTLOCK_CLIENT_SECRET', 'TTLOCK_USERNAME', 'TTLOCK_PASSWORD'] as const;
const TYPES: Record<number, string> = { 1: 'app', 3: 'gateway', 4: 'passcode', 7: 'ic card', 8: 'fingerprint', 12: 'gateway', 37: 'remote', 45: 'auto lock', 46: 'lock button', 47: 'lock by key', 48: 'wrong passcode' };

export async function md5Hex(s: string): Promise<string> {
  return encodeHex(await stdCrypto.subtle.digest('MD5', new TextEncoder().encode(s)));
}
function sameText(a: string, b: string): boolean {
  if (!a || !b || a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
const clean = (x: unknown, n = 120) => typeof x === 'string' ? x.replace(/[^\p{L}\p{N} .,:;'()_-]/gu, '').slice(0, n) : null;
const json = (d: unknown, status = 200) => new Response(JSON.stringify(d, null, 2), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });

export async function handle(req: Request, env: Env, fetchFn: Fetch, nowMs: () => number): Promise<Response> {
  if (req.method !== 'POST') return json({ ok: false, error: 'post_only' }, 405);
  const bearer = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
  // Run 1 (Dec 24) got 403: the CLI's service role key and the function's own SUPABASE_SERVICE_ROLE_KEY differ (likely new vs legacy key).
  // So the laptop also sets a one-time random TTLOCK_TEST_TOKEN (32+ chars) for this run and unsets it after.
  const once = env('TTLOCK_TEST_TOKEN')?.trim() ?? '';
  const allowed = sameText(bearer, env('SUPABASE_SERVICE_ROLE_KEY') ?? '') || (once.length >= 32 && sameText(bearer, once));
  if (!allowed) return json({ ok: false, error: 'not_allowed' }, 403);
  const missing = REQUIRED.filter((k) => !env(k)?.trim());
  if (missing.length) return json({ ok: false, step: 'secrets', missing });
  const v = (k: string) => env(k)!.trim();
  const base = (env('TTLOCK_API_BASE') || 'https://euapi.ttlock.com').trim().replace(/\/+$/, '');
  const post = async (path: string, o: Record<string, string>) => {
    const r = await fetchFn(`${base}${path}`, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams(o).toString(), signal: AbortSignal.timeout(15_000) });
    return { status: r.status, j: await r.json().catch(() => null) as Record<string, unknown> | null };
  };
  const err = (j: Record<string, unknown> | null) => ({ errcode: typeof j?.errcode === 'number' ? j.errcode : null, errmsg: clean(j?.errmsg ?? j?.description ?? j?.error_description ?? j?.error) });
  const out: Record<string, unknown> = { ok: false, api: base.replace(/^https:\/\//, ''), unlock_called: false };
  try {
    const t = await post('/oauth2/token', { client_id: v('TTLOCK_CLIENT_ID'), client_secret: v('TTLOCK_CLIENT_SECRET'), username: v('TTLOCK_USERNAME'), password: await md5Hex(v('TTLOCK_PASSWORD')) });
    const token = typeof t.j?.access_token === 'string' ? t.j.access_token : '';
    out.sign_in = token ? { ok: true } : { ok: false, http: t.status, ...err(t.j) };
    if (!token) return json(out);
    const l = await post('/v3/lock/list', { clientId: v('TTLOCK_CLIENT_ID'), accessToken: token, pageNo: '1', pageSize: '20', date: String(nowMs()) });
    const list = Array.isArray(l.j?.list) ? l.j!.list as Record<string, unknown>[] : null;
    if (!list) { out.locks = { ok: false, http: l.status, ...err(l.j) }; return json(out); }
    out.locks = list.map((x) => ({ lock_id: x.lockId, name: clean(x.lockAlias, 40), battery: Number.isInteger(x.electricQuantity) ? x.electricQuantity : null, gateway: x.hasGateway === 1 ? true : x.hasGateway === 0 ? false : null }));
    const set = env('TTLOCK_LOCK_ID')?.trim();
    const pick = set ? list.find((x) => String(x.lockId) === set) : list.length === 1 ? list[0] : undefined;
    if (!pick) { out.records = { ok: false, reason: list.length ? 'more than one lock: set TTLOCK_LOCK_ID' : 'no lock on this account' }; return json(out); }
    const r = await post('/v3/lockRecord/list', { clientId: v('TTLOCK_CLIENT_ID'), accessToken: token, lockId: String(pick.lockId), startDate: '0', endDate: '0', pageNo: '1', pageSize: '10', date: String(nowMs()) });
    const recs = Array.isArray(r.j?.list) ? r.j!.list as Record<string, unknown>[] : null;
    out.records = recs ? { ok: true, total: typeof r.j?.total === 'number' ? r.j.total : recs.length, newest: recs.slice(0, 10).map((x) => ({
      type: typeof x.recordType === 'number' ? (TYPES[x.recordType] ?? `type ${x.recordType}`) : null,
      success: x.success === 1 ? true : x.success === 0 ? false : null,
      at: typeof x.lockDate === 'number' ? new Date(x.lockDate).toISOString() : null,
    })) } : { ok: false, http: r.status, ...err(r.j) };
    out.ok = true;
    return json(out);
  } catch (e) {
    out.error = e instanceof Error ? clean(e.name) : 'failed';
    return json(out);
  }
}
