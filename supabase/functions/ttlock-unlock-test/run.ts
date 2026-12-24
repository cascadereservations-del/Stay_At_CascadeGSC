// ttlock-unlock-test (2026-12-24, ONE-TIME). Owner 2026-12-24 15:08: "for now lets do a quick unlock and lock test connection to make sure
// the api is working". One run: check nobody is staying, arriving or leaving today; read the lock state; ONE remote unlock; wait; ONE remote
// lock (always tried after the unlock call, even if the unlock answer was an error, in case it opened anyway); read the state and the
// newest records. No retries. Adds no code. Caller: the one-time TTLOCK_TEST_TOKEN. Returns no secret, token or code. Delete after.
import { crypto as stdCrypto } from 'jsr:@std/crypto@1';
import { encodeHex } from 'jsr:@std/encoding@1/hex';

export type Env = (k: string) => string | undefined;
export type Fetch = (input: string, init?: RequestInit) => Promise<Response>;
export type Sleep = (ms: number) => Promise<void>;
const REQUIRED = ['TTLOCK_CLIENT_ID', 'TTLOCK_CLIENT_SECRET', 'TTLOCK_USERNAME', 'TTLOCK_PASSWORD', 'SUPABASE_URL', 'SUPABASE_SERVICE_ROLE_KEY'] as const;
const STATE: Record<number, string> = { 0: 'locked', 1: 'unlocked', 2: 'unknown' };
const TYPES: Record<number, string> = { 1: 'app', 3: 'gateway', 4: 'passcode', 7: 'ic card', 10: 'key', 12: 'gateway', 30: 'door closed', 31: 'door open', 32: 'open from inside', 37: 'remote', 45: 'auto lock', 47: 'lock' };

async function md5Hex(s: string) { return encodeHex(await stdCrypto.subtle.digest('MD5', new TextEncoder().encode(s))); }
function sameText(a: string, b: string) { if (!a || !b || a.length !== b.length) return false; let d = 0; for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i); return d === 0; }
const clean = (x: unknown, n = 120) => typeof x === 'string' ? x.replace(/[^\p{L}\p{N} .,:;'()_-]/gu, '').slice(0, n) : null;
const json = (d: unknown, status = 200) => new Response(JSON.stringify(d, null, 2), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
export const manilaDay = (ms: number) => new Date(ms + 8 * 3600_000).toISOString().slice(0, 10);

export async function handle(req: Request, env: Env, fetchFn: Fetch, nowMs: () => number, sleep: Sleep): Promise<Response> {
  if (req.method !== 'POST') return json({ ok: false, error: 'post_only' }, 405);
  const bearer = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
  const once = env('TTLOCK_TEST_TOKEN')?.trim() ?? '';
  if (!(once.length >= 32 && sameText(bearer, once))) return json({ ok: false, error: 'not_allowed' }, 403);
  const missing = REQUIRED.filter((k) => !env(k)?.trim());
  if (missing.length) return json({ ok: false, step: 'secrets', missing });
  const v = (k: string) => env(k)!.trim();
  const base = (env('TTLOCK_API_BASE') || 'https://euapi.ttlock.com').trim().replace(/\/+$/, '');
  const post = async (path: string, o: Record<string, string>) => {
    const r = await fetchFn(`${base}${path}`, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams(o).toString(), signal: AbortSignal.timeout(25_000) });
    return { status: r.status, j: await r.json().catch(() => null) as Record<string, unknown> | null };
  };
  const err = (j: Record<string, unknown> | null) => ({ errcode: typeof j?.errcode === 'number' ? j.errcode : null, errmsg: clean(j?.errmsg ?? j?.description ?? j?.error) });
  const okCall = (j: Record<string, unknown> | null) => !!j && (j.errcode === undefined || j.errcode === 0);
  const out: Record<string, unknown> = { ok: false, unlock_called: false, lock_called: false };
  const start = nowMs();
  // 1. Nobody staying, arriving or leaving today (Manila), from the Cascade database.
  try {
    const today = manilaDay(start);
    const u = `${v('SUPABASE_URL').replace(/\/+$/, '')}/rest/v1/calendar_events?select=checkin_date,checkout_date,source&status=eq.confirmed&checkin_date=lte.${today}&checkout_date=gte.${today}`;
    const r = await fetchFn(u, { headers: { apikey: v('SUPABASE_SERVICE_ROLE_KEY'), Authorization: `Bearer ${v('SUPABASE_SERVICE_ROLE_KEY')}` }, signal: AbortSignal.timeout(15_000) });
    const rows = await r.json().catch(() => null);
    if (!r.ok || !Array.isArray(rows)) { out.step = 'bookings'; out.reason = `could not read bookings (http ${r.status})`; return json(out); }
    out.today = today; out.stays_touching_today = rows.length;
    // Owner 2026-12-24 15:13: "there is a guest checkin but no guest currently stayig as they went out best tyo use and settle this now quickly".
    // body {"allow_stay": true} lets this one run go ahead with a stay on the calendar; the stays are still reported.
    const allow = await req.clone().json().then((b: Record<string, unknown>) => b?.allow_stay === true).catch(() => false);
    if (rows.length && allow) out.stays_allowed_by_owner = rows.map((x: Record<string, unknown>) => ({ in: x.checkin_date, out: x.checkout_date, source: x.source }));
    if (rows.length && !allow) { out.step = 'bookings'; out.reason = 'a stay touches today (staying, arriving or leaving): nothing was sent to the lock'; out.stays = rows.map((x: Record<string, unknown>) => ({ in: x.checkin_date, out: x.checkout_date, source: x.source })); return json(out); }
  } catch (e) { out.step = 'bookings'; out.reason = e instanceof Error ? clean(e.name) : 'failed'; return json(out); }

  const t = await post('/oauth2/token', { client_id: v('TTLOCK_CLIENT_ID'), client_secret: v('TTLOCK_CLIENT_SECRET'), username: v('TTLOCK_USERNAME'), password: await md5Hex(v('TTLOCK_PASSWORD')) });
  const token = typeof t.j?.access_token === 'string' ? t.j.access_token : '';
  if (!token) { out.step = 'sign_in'; Object.assign(out, err(t.j)); return json(out); }
  const cid = v('TTLOCK_CLIENT_ID');
  const l = await post('/v3/lock/list', { clientId: cid, accessToken: token, pageNo: '1', pageSize: '20', date: String(nowMs()) });
  const list = Array.isArray(l.j?.list) ? l.j!.list as Record<string, unknown>[] : [];
  const set = env('TTLOCK_LOCK_ID')?.trim();
  const lock = set ? list.find((x) => String(x.lockId) === set) : list.length === 1 ? list[0] : undefined;
  if (!lock) { out.step = 'lock'; out.reason = list.length ? 'more than one lock' : 'no lock found'; return json(out); }
  const b3 = () => ({ clientId: cid, accessToken: token, lockId: String(lock.lockId), date: String(nowMs()) });
  // A failed state read never stops the run: the lock command must still go after the unlock.
  const state = async () => { try { const s = await post('/v3/lock/queryOpenState', b3()); return typeof s.j?.state === 'number' ? (STATE[s.j.state] ?? `state ${s.j.state}`) : `not read (${err(s.j).errcode ?? s.status}: ${err(s.j).errmsg ?? ''})`; } catch (e) { return `not read (${e instanceof Error ? clean(e.name) : 'failed'})`; } };

  out.state_before = await state();
  // 2. ONE unlock.
  out.unlock_called = true;
  try { const u = await post('/v3/lock/unlock', b3()); out.unlock = okCall(u.j) ? { ok: true } : { ok: false, http: u.status, ...err(u.j) }; }
  catch (e) { out.unlock = { ok: false, error: e instanceof Error ? clean(e.name) : 'failed' }; }
  await sleep(8_000);
  out.state_after_unlock = await state();
  // 3. ONE lock, always tried after the unlock call.
  out.lock_called = true;
  try { const k = await post('/v3/lock/lock', b3()); out.lock = okCall(k.j) ? { ok: true } : { ok: false, http: k.status, ...err(k.j) }; }
  catch (e) { out.lock = { ok: false, error: e instanceof Error ? clean(e.name) : 'failed' }; }
  await sleep(6_000);
  out.state_end = await state();
  // 4. Newest records since the start (type, success, time only).
  try {
    const r = await post('/v3/lockRecord/list', { ...b3(), startDate: String(start - 120_000), endDate: String(nowMs() + 60_000), pageNo: '1', pageSize: '20' });
    out.records = Array.isArray(r.j?.list) ? (r.j!.list as Record<string, unknown>[]).map((x) => ({ type: typeof x.recordType === 'number' ? (TYPES[x.recordType] ?? `type ${x.recordType}`) : null, success: x.success === 1, at: typeof x.lockDate === 'number' ? new Date(x.lockDate).toISOString() : null })) : { ok: false, ...err(r.j) };
  } catch { out.records = 'not read'; }
  out.ok = (out.unlock as { ok: boolean }).ok === true && out.state_end === 'locked';
  out.check_the_door = out.state_end !== 'locked';
  return json(out);
}
