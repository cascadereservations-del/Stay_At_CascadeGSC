// ttlock-code-apply (2026-12-24, ONE-TIME). Makes a short, named list of passcode changes on ONE door lock, asked for by the owner:
// adds period codes first, then deletes the old ones, reading the list back after every write, and stops at the first thing that
// does not match. The digits and names come in the request body at call time only; none are in this file or its tests.
// Allowed TTLock paths (PATHS): sign-in, lock list, passcode list, passcode add (gateway, period type only) and passcode delete
// (gateway only). No unlock, lock, change, clear, IC card or any other path exists here, and ttPost refuses anything else before fetch.
// Caller check: POST with "Authorization: Bearer <TTLOCK_TEST_TOKEN>", a random one-time secret (32+ chars) set for this run only.
// The response may carry names and yes/no matches, never digits. Logs carry step names, counts and error codes only.
// Deploy, call (dry run, then real), then delete it and unset TTLOCK_TEST_TOKEN (scripts/release/ttlock-code-apply/RUN.md).
import { crypto as stdCrypto } from 'jsr:@std/crypto@1';
import { encodeHex } from 'jsr:@std/encoding@1/hex';

export type Env = (k: string) => string | undefined;
export type Fetch = (input: string, init?: RequestInit) => Promise<Response>;
type Obj = Record<string, unknown>;

export const PATHS: ReadonlySet<string> = new Set([
  '/oauth2/token',
  '/v3/lock/list',
  '/v3/lock/listKeyboardPwd',
  '/v3/keyboardPwd/add',
  '/v3/keyboardPwd/delete',
]);
const REQUIRED = ['TTLOCK_CLIENT_ID', 'TTLOCK_CLIENT_SECRET', 'TTLOCK_USERNAME', 'TTLOCK_PASSWORD'] as const;
export const PAGE_SIZE = 100;
export const MAX_PAGES = 50;
export const MAX_CHANGES = 10;
// Supabase answers 504 after ~150 s without a response: no new write starts after this budget.
export const TIME_BUDGET_MS = 100_000;
export const READBACK_TRIES = 3;
export const READBACK_WAIT_MS = 2_000;
const READ_TIMEOUT_MS = 15_000;
const WRITE_TIMEOUT_MS = 25_000;

export async function md5Hex(s: string): Promise<string> {
  return encodeHex(await stdCrypto.subtle.digest('MD5', new TextEncoder().encode(s)));
}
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
// 'YYYY-MM-DD HH:mm' Manila -> epoch ms. Round trip through manila() rejects impossible dates (Feb 30, 24:00, ...).
export function manilaToMs(s: unknown): number | null {
  if (typeof s !== 'string') return null;
  const m = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/.exec(s);
  if (!m) return null;
  const ms = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]) - 8 * 3600_000;
  return manila(ms) === s ? ms : null;
}
export const sameMinute = (a: number | null, b: number | null) => a !== null && b !== null && Math.floor(a / 60_000) === Math.floor(b / 60_000);
const json = (d: unknown, status = 200) =>
  new Response(JSON.stringify(d, null, 2), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
const num = (x: unknown) => (typeof x === 'number' && Number.isFinite(x) ? x : null);
const err = (j: Obj | null) => ({ errcode: num(j?.errcode), errmsg: mask(j?.errmsg ?? j?.description ?? j?.error_description ?? j?.error) });
const key = (s: string) => s.trim().toLowerCase();
const DIGITS = /^\d{4,9}$/;

export class NotAllowed extends Error {}
// The only door to TTLock. Refuses any path outside PATHS, an add that is not gateway + period, a delete that is not gateway.
export function ttPost(fetchFn: Fetch, base: string) {
  return async (path: string, o: Record<string, string>): Promise<{ status: number; j: Obj | null }> => {
    if (!PATHS.has(path)) throw new NotAllowed('path not allowed');
    if (path === '/v3/keyboardPwd/add' && (o.addType !== '2' || o.keyboardPwdType !== '3')) throw new NotAllowed('add must be gateway + period');
    if (path === '/v3/keyboardPwd/delete' && o.deleteType !== '2') throw new NotAllowed('delete must be gateway');
    const write = path.startsWith('/v3/keyboardPwd/');
    const r = await fetchFn(`${base}${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams(o).toString(),
      signal: AbortSignal.timeout(write ? WRITE_TIMEOUT_MS : READ_TIMEOUT_MS),
    });
    return { status: r.status, j: (await r.json().catch(() => null)) as Obj | null };
  };
}

export type Row = { id: number; name: string; digits: string; type: number | null; start: number | null; end: number | null };
const toRow = (x: Obj): Row | null => {
  const id = num(x.keyboardPwdId);
  const digits = typeof x.keyboardPwd === 'string' ? x.keyboardPwd : typeof x.keyboardPwd === 'number' ? String(x.keyboardPwd) : null;
  if (id === null || digits === null) return null;
  return { id, name: typeof x.keyboardPwdName === 'string' ? x.keyboardPwdName : '', digits, type: num(x.keyboardPwdType), start: num(x.startDate), end: num(x.endDate) };
};

type Del = { name: string; digits: string };
type Add = { name: string; digits: string; start_manila: string; end_manila: string; startMs: number; endMs: number };
export type Plan = { dry_run: boolean; lock_alias: string; keep: string[]; deletes: Del[]; adds: Add[] };

// Body check. Error texts name the field and index only, never the digits.
export function parseBody(b: unknown, nowMs: number): { plan: Plan } | { errors: string[] } {
  const e: string[] = [];
  const o = (b && typeof b === 'object' && !Array.isArray(b) ? b : {}) as Obj;
  if (typeof o.dry_run !== 'boolean') e.push('dry_run must be true or false');
  const alias = typeof o.lock_alias === 'string' ? o.lock_alias.trim() : '';
  if (!alias || alias.length > 60) e.push('lock_alias missing');
  const str = (x: unknown, n = 80) => (typeof x === 'string' && x.trim() && x.trim().length <= n ? x.trim() : null);
  const keepIn = Array.isArray(o.keep) ? o.keep : null;
  const delIn = Array.isArray(o.deletes) ? o.deletes : null;
  const addIn = Array.isArray(o.adds) ? o.adds : null;
  if (!keepIn || !delIn || !addIn) e.push('keep, deletes and adds must be lists');
  const keep: string[] = [];
  (keepIn ?? []).forEach((k, i) => { const s = str(k); if (s) keep.push(s); else e.push(`keep[${i}] name missing`); });
  const deletes: Del[] = [];
  (delIn ?? []).forEach((d, i) => {
    const x = (d ?? {}) as Obj;
    const name = str(x.name);
    const digits = typeof x.digits === 'string' ? x.digits.trim() : '';
    if (!name) e.push(`deletes[${i}] name missing`);
    if (!DIGITS.test(digits)) e.push(`deletes[${i}] digits must be 4 to 9 digits`);
    if (name && DIGITS.test(digits)) deletes.push({ name, digits });
  });
  const adds: Add[] = [];
  (addIn ?? []).forEach((a, i) => {
    const x = (a ?? {}) as Obj;
    const name = str(x.name);
    const digits = typeof x.digits === 'string' ? x.digits.trim() : '';
    const startMs = manilaToMs(x.start_manila);
    const endMs = manilaToMs(x.end_manila);
    if (!name) e.push(`adds[${i}] name missing`);
    if (!DIGITS.test(digits)) e.push(`adds[${i}] digits must be 4 to 9 digits`);
    if (startMs === null) e.push(`adds[${i}] start_manila must be YYYY-MM-DD HH:mm`);
    if (endMs === null) e.push(`adds[${i}] end_manila must be YYYY-MM-DD HH:mm`);
    if (startMs !== null && endMs !== null) {
      // TTLock sets custom period codes to the hour: a time off the hour would come back different.
      if (startMs % 3_600_000 !== 0 || endMs % 3_600_000 !== 0) e.push(`adds[${i}] start and end must be on the hour (HH:00)`);
      if (endMs <= startMs) e.push(`adds[${i}] end must be after start`);
      if (endMs <= nowMs) e.push(`adds[${i}] end is already past`);
    }
    if (name && DIGITS.test(digits) && startMs !== null && endMs !== null) {
      adds.push({ name, digits, start_manila: String(x.start_manila), end_manila: String(x.end_manila), startMs, endMs });
    }
  });
  if (deletes.length + adds.length === 0 && !e.length) e.push('nothing to do');
  if (deletes.length + adds.length > MAX_CHANGES) e.push(`at most ${MAX_CHANGES} changes`);
  if (keep.length > 20) e.push('at most 20 keep names');
  const dup = (xs: string[]) => xs.some((x, i) => xs.indexOf(x) !== i);
  if (dup(adds.map((a) => key(a.name)))) e.push('two adds share a name');
  if (dup(adds.map((a) => a.digits))) e.push('two adds share digits');
  if (dup(deletes.map((d) => key(d.name) + '|' + d.digits))) e.push('a delete is listed twice');
  const keepK = new Set(keep.map(key));
  deletes.forEach((d) => { if (keepK.has(key(d.name))) e.push(`delete "${d.name}" is also in keep`); });
  adds.forEach((a) => { if (keepK.has(key(a.name))) e.push(`add "${a.name}" is also in keep`); });
  if (e.length) return { errors: e };
  return { plan: { dry_run: o.dry_run as boolean, lock_alias: alias, keep, deletes, adds } };
}

export type Deps = { sleep: (ms: number) => Promise<void> };
const realDeps: Deps = { sleep: (ms) => new Promise((r) => setTimeout(r, ms)) };

export async function handle(req: Request, env: Env, fetchFn: Fetch, nowMs: () => number, deps: Deps = realDeps): Promise<Response> {
  if (req.method !== 'POST') return json({ ok: false, error: 'post_only' }, 405);
  const bearer = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '').trim();
  if (!bearer) return json({ ok: false, error: 'no_token' }, 401);
  const once = env('TTLOCK_TEST_TOKEN')?.trim() ?? '';
  if (once.length < 32 || !(await sameSecret(bearer, once))) return json({ ok: false, error: 'not_allowed' }, 403);
  const missing = REQUIRED.filter((k) => !env(k)?.trim());
  if (missing.length) return json({ ok: false, step: 'secrets', missing });
  const parsed = parseBody(await req.json().catch(() => null), nowMs());
  if ('errors' in parsed) {
    console.log(`ttlock-code-apply: body refused errors=${parsed.errors.length}`);
    return json({ ok: false, step: 'body', errors: parsed.errors }, 400);
  }
  const plan = parsed.plan;
  const t0 = nowMs();
  const v = (k: string) => env(k)!.trim();
  const base = (env('TTLOCK_API_BASE') || 'https://euapi.ttlock.com').trim().replace(/\/+$/, '');
  const post = ttPost(fetchFn, base);
  const steps: Obj[] = [];
  let writes = 0;
  const out: Obj = { ok: false, dry_run: plan.dry_run, unlock_called: false, api: base.replace(/^https:\/\//, ''), started_manila: manila(t0), lock_alias: plan.lock_alias, steps };
  const log = (s: Obj) => {
    steps.push({ n: steps.length + 1, ...s });
    console.log(`ttlock-code-apply: step ${steps.length} ${String(s.step)} ok=${s.ok}${s.errcode != null ? ` errcode=${s.errcode}` : ''}${s.count != null ? ` count=${s.count}` : ''}`);
  };
  const stop = (at: string, extra: Obj = {}) => json({ ...out, ...extra, stopped_at: at, writes_made: writes });
  try {
    const t = await post('/oauth2/token', { client_id: v('TTLOCK_CLIENT_ID'), client_secret: v('TTLOCK_CLIENT_SECRET'), username: v('TTLOCK_USERNAME'), password: await md5Hex(v('TTLOCK_PASSWORD')) });
    const token = typeof t.j?.access_token === 'string' ? t.j.access_token : '';
    if (!token) { log({ step: 'sign_in', ok: false, http: t.status, ...err(t.j) }); return stop('sign_in'); }
    log({ step: 'sign_in', ok: true });
    const cid = v('TTLOCK_CLIENT_ID');
    const auth = () => ({ clientId: cid, accessToken: token, date: String(nowMs()) });

    // 1. The lock, by alias: exactly one.
    const l = await post('/v3/lock/list', { ...auth(), pageNo: '1', pageSize: '100' });
    const locks = Array.isArray(l.j?.list) ? (l.j!.list as Obj[]) : null;
    if (!locks) { log({ step: 'lock_list', ok: false, http: l.status, ...err(l.j) }); return stop('lock_list'); }
    const hits = locks.filter((x) => typeof x.lockAlias === 'string' && key(x.lockAlias) === key(plan.lock_alias));
    if (hits.length !== 1) { log({ step: 'find_lock', ok: false, note: `${hits.length} locks match the alias (need exactly 1)`, count: hits.length }); return stop('find_lock'); }
    const lockId = String(hits[0].lockId ?? '');
    if (!lockId) { log({ step: 'find_lock', ok: false, note: 'lock has no id' }); return stop('find_lock'); }
    log({ step: 'find_lock', ok: true });

    const readAll = async (): Promise<{ rows: Row[] } | { error: Obj }> => {
      const rows: Row[] = [];
      for (let pageNo = 1; pageNo <= MAX_PAGES; pageNo++) {
        const p = await post('/v3/lock/listKeyboardPwd', { ...auth(), lockId, pageNo: String(pageNo), pageSize: String(PAGE_SIZE) });
        const list = Array.isArray(p.j?.list) ? (p.j!.list as Obj[]) : null;
        if (!list) return { error: { page: pageNo, http: p.status, ...err(p.j) } };
        for (const x of list) { const r = toRow(x); if (!r) return { error: { page: pageNo, note: 'a passcode row has no id or digits' } }; rows.push(r); }
        const pages = num(p.j?.pages);
        const total = num(p.j?.total);
        if (list.length === 0) return { rows };
        if (pages !== null && pageNo >= pages) return { rows };
        if (pages === null && total !== null && rows.length >= total) return { rows };
        if (pages === null && total === null && list.length < PAGE_SIZE) return { rows };
      }
      return { error: { note: `more than ${MAX_PAGES} pages` } };
    };
    // Reads until check() passes, up to READBACK_TRIES (the server list can lag a write by a moment).
    const readUntil = async (check: (rows: Row[]) => string | null): Promise<{ rows: Row[]; fail: string | null } | { error: Obj }> => {
      let last: { rows: Row[]; fail: string | null } | null = null;
      for (let i = 0; i < READBACK_TRIES; i++) {
        if (i > 0) await deps.sleep(READBACK_WAIT_MS);
        const r = await readAll();
        if ('error' in r) return r;
        last = { rows: r.rows, fail: check(r.rows) };
        if (!last.fail) return last;
      }
      return last!;
    };

    const a = await readAll();
    if ('error' in a) { log({ step: 'read_before', ok: false, ...a.error }); return stop('read_before'); }
    const A = a.rows;
    log({ step: 'read_before', ok: true, count: A.length });

    // 2. Preconditions (all checked, all reported; no write if any fails).
    const pre: Obj[] = [];
    const delMatch: (Row | null)[] = plan.deletes.map((d) => {
      const m = A.filter((r) => key(r.name) === key(d.name) && r.digits === d.digits);
      pre.push({ check: 'delete_matches_one', name: d.name, ok: m.length === 1, found: m.length });
      return m.length === 1 ? m[0] : null;
    });
    const delRows = delMatch.filter((r): r is Row => r !== null);
    for (const k of plan.keep) {
      const n = A.filter((r) => key(r.name) === key(k)).length;
      pre.push({ check: 'keep_present', name: k, ok: n > 0, found: n });
    }
    for (const x of plan.adds) {
      pre.push({ check: 'add_digits_free', name: x.name, ok: !A.some((r) => r.digits === x.digits) });
      pre.push({ check: 'add_name_free', name: x.name, ok: !A.some((r) => key(r.name) === key(x.name)) });
    }
    if (new Set(delRows.map((r) => r.id)).size !== delRows.length) pre.push({ check: 'deletes_distinct_rows', ok: false });
    const preOk = pre.every((p) => p.ok);
    log({ step: 'preconditions', ok: preOk, count: pre.filter((p) => !p.ok).length });
    const keepK = new Set(plan.keep.map(key));
    const keepA = A.filter((r) => keepK.has(key(r.name)));
    out.preconditions = pre;
    out.plan = {
      deletes: plan.deletes.map((d, i) => {
        const r = delMatch[i];
        return { name: d.name, matched: !!r, start_manila: r ? manila(r.start) : null, end_manila: r ? (r.end ? manila(r.end) : 'no end') : null };
      }),
      adds: plan.adds.map((x) => ({ name: x.name, start_manila: x.start_manila, end_manila: x.end_manila })),
      keep: plan.keep.map((k) => ({ name: k, rows: keepA.filter((r) => key(r.name) === key(k)).length })),
      count_before: A.length,
      count_expected_after: A.length - plan.deletes.length + plan.adds.length,
    };
    if (!preOk) return stop('preconditions');

    // 3. Dry run ends here, before any write.
    if (plan.dry_run) { out.ok = true; return json({ ...out, writes_made: 0, note: 'dry run: preconditions ok, nothing changed' }); }

    let cur = A;
    const ids = (rows: Row[]) => new Set(rows.map((r) => r.id));
    const sameSet = (x: Set<number>, y: Set<number>) => x.size === y.size && [...x].every((i) => y.has(i));
    const added: { add: Add; id: number }[] = [];

    // 4 + 5. Adds one by one (the first one alone, then the rest), each read back before the next.
    for (const [i, x] of plan.adds.entries()) {
      if (nowMs() - t0 > TIME_BUDGET_MS) { log({ step: 'time_budget', ok: false, note: 'stopped before the next write' }); return stop('time_budget'); }
      const stepName = i === 0 ? 'add_first' : 'add';
      writes++;
      let res: { status: number; j: Obj | null } | null = null;
      let thrown: string | null = null;
      try {
        res = await post('/v3/keyboardPwd/add', { ...auth(), lockId, keyboardPwd: x.digits, keyboardPwdName: x.name, keyboardPwdType: '3', startDate: String(x.startMs), endDate: String(x.endMs), addType: '2' });
      } catch (e) { thrown = e instanceof Error ? mask(e.name, 40) : 'failed'; }
      const newId = num(res?.j?.keyboardPwdId);
      const ec = num(res?.j?.errcode);
      const before = ids(cur);
      const check = (rows: Row[]): string | null => {
        const fresh = rows.filter((r) => !before.has(r.id));
        if (fresh.length !== 1) return `${fresh.length} new rows (need exactly 1)`;
        const r = fresh[0];
        if (newId !== null && r.id !== newId) return 'new row id differs from the add answer';
        if (key(r.name) !== key(x.name)) return 'name differs';
        if (r.digits !== x.digits) return 'digits differ';
        if (!sameMinute(r.start, x.startMs)) return `start differs (${manila(r.start)})`;
        if (!sameMinute(r.end, x.endMs)) return `end differs (${manila(r.end)})`;
        if (!sameSet(new Set(rows.filter((q) => q.id !== r.id).map((q) => q.id)), before)) return 'other rows changed';
        return null;
      };
      if (thrown || !res || (ec !== null && ec !== 0) || newId === null) {
        // The add may or may not have reached the lock: one read tells the caller which.
        const after = await readAll();
        const on = 'rows' in after ? after.rows.some((r) => !before.has(r.id) && r.digits === x.digits) : null;
        log({ step: stepName, name: x.name, ok: false, http: res?.status ?? null, ...(res ? err(res.j) : {}), error: thrown, on_lock_after_error: on });
        return stop(stepName);
      }
      const rb = await readUntil(check);
      if ('error' in rb) { log({ step: `${stepName}_read_back`, name: x.name, ok: false, ...rb.error }); return stop(`${stepName}_read_back`); }
      if (rb.fail) { log({ step: `${stepName}_read_back`, name: x.name, ok: false, note: rb.fail }); return stop(`${stepName}_read_back`); }
      cur = rb.rows;
      const row = cur.find((r) => !before.has(r.id))!;
      added.push({ add: x, id: row.id });
      log({ step: stepName, name: x.name, ok: true, count: cur.length, start_manila: manila(row.start), end_manila: manila(row.end) });
    }

    // 6. Deletes one by one, each read back (gone, nothing else changed).
    for (const [i, d] of plan.deletes.entries()) {
      if (nowMs() - t0 > TIME_BUDGET_MS) { log({ step: 'time_budget', ok: false, note: 'stopped before the next write' }); return stop('time_budget'); }
      const row = delMatch[i]!;
      const before = ids(cur);
      if (!before.has(row.id)) { log({ step: 'delete', name: d.name, ok: false, note: 'row no longer on the list' }); return stop('delete'); }
      writes++;
      let res: { status: number; j: Obj | null } | null = null;
      let thrown: string | null = null;
      try {
        res = await post('/v3/keyboardPwd/delete', { ...auth(), lockId, keyboardPwdId: String(row.id), deleteType: '2' });
      } catch (e) { thrown = e instanceof Error ? mask(e.name, 40) : 'failed'; }
      const ec = num(res?.j?.errcode);
      const expect = new Set([...before].filter((x) => x !== row.id));
      const check = (rows: Row[]): string | null => (sameSet(ids(rows), expect) ? null : ids(rows).has(row.id) ? 'still on the list' : 'other rows changed');
      if (thrown || !res || ec !== 0) {
        const after = await readAll();
        const gone = 'rows' in after ? !after.rows.some((r) => r.id === row.id) : null;
        log({ step: 'delete', name: d.name, ok: false, http: res?.status ?? null, ...(res ? err(res.j) : {}), error: thrown, gone_after_error: gone });
        return stop('delete');
      }
      const rb = await readUntil(check);
      if ('error' in rb) { log({ step: 'delete_read_back', name: d.name, ok: false, ...rb.error }); return stop('delete_read_back'); }
      if (rb.fail) { log({ step: 'delete_read_back', name: d.name, ok: false, note: rb.fail }); return stop('delete_read_back'); }
      cur = rb.rows;
      log({ step: 'delete', name: d.name, ok: true, count: cur.length });
    }

    // 7. Final read (snapshot B) and the whole-list check.
    const b = await readAll();
    if ('error' in b) { log({ step: 'read_after', ok: false, ...b.error }); return stop('read_after'); }
    const B = b.rows;
    const byId = new Map(B.map((r) => [r.id, r]));
    const keepChanged = keepA.filter((r) => {
      const q = byId.get(r.id);
      return !q || q.digits !== r.digits || q.start !== r.start || q.end !== r.end || q.type !== r.type || key(q.name) !== key(r.name);
    });
    const delLeft = delRows.filter((r) => byId.has(r.id));
    const addMissing = added.filter(({ add, id }) => {
      const q = byId.get(id);
      return !q || q.digits !== add.digits || key(q.name) !== key(add.name) || !sameMinute(q.start, add.startMs) || !sameMinute(q.end, add.endMs);
    });
    const expectIds = new Set([...A.map((r) => r.id).filter((id) => !delRows.some((d) => d.id === id)), ...added.map((x) => x.id)]);
    const final = {
      count_before: A.length,
      deleted: plan.deletes.length - delLeft.length,
      added: added.length - addMissing.length,
      count_after: B.length,
      count_expected: A.length - plan.deletes.length + plan.adds.length,
      keep_rows_checked: keepA.length,
      keep_rows_changed: keepChanged.map((r) => r.name),
      deletes_still_on_lock: delLeft.map((r) => r.name),
      adds_missing: addMissing.map((x) => x.add.name),
      other_rows_same: sameSet(ids(B), expectIds),
    };
    const ok = !keepChanged.length && !delLeft.length && !addMissing.length && final.count_after === final.count_expected && final.other_rows_same;
    log({ step: 'read_after', ok, count: B.length });
    out.final = final;
    out.ok = ok;
    return ok ? json({ ...out, writes_made: writes }) : stop('final_check');
  } catch (e) {
    const name = e instanceof Error ? mask(e.name, 40) : 'failed';
    log({ step: 'error', ok: false, error: name });
    return stop('error');
  }
}
