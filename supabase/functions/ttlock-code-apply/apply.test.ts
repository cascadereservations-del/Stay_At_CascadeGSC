// ttlock-code-apply: fakes only (fake digits, fake names). Nothing reaches TTLock.
import { assert, assertEquals, assertRejects } from 'jsr:@std/assert@1';
import { handle, manila, manilaToMs, NotAllowed, parseBody, PATHS, sameMinute, TIME_BUDGET_MS, ttPost } from './apply.ts';

const TOK = 'a'.repeat(48);
const ENV: Record<string, string> = { TTLOCK_TEST_TOKEN: TOK, TTLOCK_CLIENT_ID: 'cid', TTLOCK_CLIENT_SECRET: 'csec', TTLOCK_USERNAME: 'owner_user', TTLOCK_PASSWORD: 'pw-secret', TTLOCK_API_BASE: 'https://api.example.test' };
const env = (k: string) => ENV[k];
const NOW = Date.UTC(2026, 11, 24, 4, 0); // 2026-12-24 12:00 Manila
const H = 3_600_000;
const deps = { sleep: async () => {} };
const req = (body: unknown, auth: string | null = TOK, method = 'POST') =>
  new Request('https://fn.test/ttlock-code-apply', {
    method, headers: auth === null ? {} : { authorization: `Bearer ${auth}` }, ...(method === 'POST' ? { body: JSON.stringify(body) } : {}),
  });

type R = { keyboardPwdId: number; keyboardPwd: string; keyboardPwdName: string; keyboardPwdType: number; startDate: number; endDate: number };
// Fake digits: 5501..5599 range only. Fake names: Guest A.., Spare, Family X.
const START0 = Date.UTC(2026, 11, 23, 6, 0);
const seed = (): R[] => [
  { keyboardPwdId: 31, keyboardPwd: '5501', keyboardPwdName: 'Spare', keyboardPwdType: 2, startDate: START0, endDate: 0 },
  { keyboardPwdId: 32, keyboardPwd: '5502', keyboardPwdName: 'Family X', keyboardPwdType: 2, startDate: START0, endDate: 0 },
  { keyboardPwdId: 33, keyboardPwd: '5503', keyboardPwdName: 'Partner', keyboardPwdType: 2, startDate: START0, endDate: 0 },
  { keyboardPwdId: 41, keyboardPwd: '5511', keyboardPwdName: 'Guest A', keyboardPwdType: 3, startDate: START0, endDate: START0 + 70 * H },
  { keyboardPwdId: 42, keyboardPwd: '5512', keyboardPwdName: 'Guest B', keyboardPwdType: 3, startDate: START0 + 70 * H, endDate: START0 + 94 * H },
];
const KEEP = ['Spare', 'Family X', 'partner'];
const DELETES = [{ name: 'Guest A', digits: '5511' }, { name: 'guest b', digits: '5512' }];
const ADDS = [
  { name: 'Guest C', digits: '5521', start_manila: '2026-12-26 12:00', end_manila: '2026-12-27 12:00' },
  { name: 'Guest D', digits: '5522', start_manila: '2026-12-27 12:00', end_manila: '2026-12-28 12:00' },
  { name: 'Guest E', digits: '5523', start_manila: '2026-12-28 12:00', end_manila: '2027-01-08 12:00' },
];
const FAKE_DIGITS = ['5501', '5502', '5503', '5511', '5512', '5521', '5522', '5523'];
const body = (o: Record<string, unknown> = {}) => ({ dry_run: false, lock_alias: 'Front Door', keep: KEEP, deletes: DELETES, adds: ADDS, ...o });

type Opts = {
  locks?: unknown[]; rows?: R[];
  addErr?: number; delErr?: number; addThrow?: number; // 1-based index of the add/delete call that fails
  addShift?: number; // ms added to the stored endDate (bad read-back)
  lagReads?: number; // read-backs that still show the old list after a write
  onDelete?: (rows: R[]) => void;
};
function cloud(o: Opts = {}) {
  const rows = o.rows ?? seed();
  const calls: { path: string; body: URLSearchParams }[] = [];
  let nextId = 100, adds = 0, dels = 0, lag = 0;
  let stale: R[] | null = null;
  const f = async (url: string, init?: RequestInit) => {
    const path = new URL(url).pathname;
    const b = new URLSearchParams(String(init?.body ?? ''));
    calls.push({ path, body: b });
    const ok = (j: unknown) => new Response(JSON.stringify(j));
    if (path === '/oauth2/token') return ok({ access_token: 'TOKEN-SECRET' });
    if (path === '/v3/lock/list') return ok({ list: o.locks ?? [{ lockId: 77, lockAlias: 'Front door' }, { lockId: 78, lockAlias: 'Gate' }] });
    if (path === '/v3/lock/listKeyboardPwd') {
      const view = lag > 0 && stale ? (lag--, stale) : rows;
      const n = Number(b.get('pageNo'));
      return ok({ list: view.slice((n - 1) * 100, n * 100).map((r) => ({ ...r, lockId: 77, isCustom: 1 })), pages: Math.max(1, Math.ceil(view.length / 100)), total: view.length });
    }
    if (path === '/v3/keyboardPwd/add') {
      adds++;
      if (o.addThrow === adds) throw new TypeError('timeout 5521');
      if (o.addErr === adds) return ok({ errcode: -3008, errmsg: 'gateway offline 5521' });
      stale = rows.map((r) => ({ ...r })); lag = o.lagReads ?? 0;
      const id = nextId++;
      rows.push({ keyboardPwdId: id, keyboardPwd: b.get('keyboardPwd')!, keyboardPwdName: b.get('keyboardPwdName')!, keyboardPwdType: 3, startDate: Number(b.get('startDate')), endDate: Number(b.get('endDate')) + (o.addShift ?? 0) });
      return ok({ keyboardPwdId: id });
    }
    if (path === '/v3/keyboardPwd/delete') {
      dels++;
      if (o.delErr === dels) return ok({ errcode: -2012, errmsg: 'lock not connected' });
      stale = rows.map((r) => ({ ...r })); lag = o.lagReads ?? 0;
      const i = rows.findIndex((r) => r.keyboardPwdId === Number(b.get('keyboardPwdId')));
      if (i >= 0) rows.splice(i, 1);
      o.onDelete?.(rows);
      return ok({ errcode: 0, errmsg: 'none' });
    }
    return ok({});
  };
  return { f, calls, rows, paths: () => calls.map((c) => c.path), writes: () => calls.filter((c) => c.path.startsWith('/v3/keyboardPwd/')) };
}
const run = async (b: unknown, c: ReturnType<typeof cloud>, now: () => number = () => NOW) => {
  const res = await handle(req(b), env, c.f, now, deps);
  return { status: res.status, r: await res.json() };
};
const noDigits = (x: unknown) => { const s = JSON.stringify(x); for (const d of FAKE_DIGITS) assert(!s.includes(d), `digits ${d} leaked`); };

Deno.test('caller check: POST only, missing token 401, wrong/short token 403, bad body 400; TTLock untouched', async () => {
  const c = cloud();
  assertEquals((await handle(req(null, TOK, 'GET'), env, c.f, () => NOW, deps)).status, 405);
  assertEquals((await handle(req(body(), null), env, c.f, () => NOW, deps)).status, 401);
  assertEquals((await handle(req(body(), 'b'.repeat(48)), env, c.f, () => NOW, deps)).status, 403);
  assertEquals((await handle(req(body(), 'short'), (k) => (k === 'TTLOCK_TEST_TOKEN' ? 'short' : ENV[k]), c.f, () => NOW, deps)).status, 403);
  const bad = await run({ dry_run: 'yes', lock_alias: 'Front door', keep: [], deletes: [], adds: [] }, c);
  assertEquals(bad.status, 400);
  assertEquals(c.calls.length, 0);
});

Deno.test('body check: digits, Manila times, on the hour, duplicates, keep overlap, limits; errors carry no digits', () => {
  const e = (o: Record<string, unknown>) => { const p = parseBody(body(o), NOW); return 'errors' in p ? p.errors : []; };
  assertEquals(e({}), []);
  assert(e({ deletes: [{ name: 'Guest A', digits: '55x1' }] }).some((x) => x.includes('deletes[0] digits')));
  assert(e({ deletes: [{ name: 'Guest A', digits: '551' }] }).length === 1);
  assert(e({ adds: [{ ...ADDS[0], start_manila: '2026-12-26 12:30' }] }).some((x) => x.includes('on the hour')));
  assert(e({ adds: [{ ...ADDS[0], start_manila: '2026-02-30 12:00' }] }).some((x) => x.includes('start_manila')));
  assert(e({ adds: [{ ...ADDS[0], end_manila: '2026-12-26 12:00' }] }).some((x) => x.includes('end must be after')));
  assert(e({ adds: [{ ...ADDS[0], start_manila: '2026-12-20 12:00', end_manila: '2026-12-21 12:00' }] }).some((x) => x.includes('already past')));
  assert(e({ adds: [ADDS[0], { ...ADDS[1], name: 'GUEST C' }] }).includes('two adds share a name'));
  assert(e({ adds: [ADDS[0], { ...ADDS[1], digits: '5521' }] }).includes('two adds share digits'));
  assert(e({ deletes: [{ name: 'spare', digits: '5501' }] }).some((x) => x.includes('also in keep')));
  assert(e({ adds: [{ ...ADDS[0], name: 'Family x' }] }).some((x) => x.includes('also in keep')));
  assert(e({ deletes: [], adds: [] }).includes('nothing to do'));
  assert(e({ adds: Array.from({ length: 11 }, (_, i) => ({ ...ADDS[0], name: `G${i}`, digits: String(6600 + i) })) }).some((x) => x.includes('at most 10')));
  assert(e({ dry_run: undefined }).includes('dry_run must be true or false'));
  for (const o of [{ deletes: [{ name: 'Guest A', digits: '55119' + 'x' }] }, { adds: [ADDS[0], { ...ADDS[1], digits: '5521' }] }]) noDigits(e(o));
});

Deno.test('dry run: reads, checks, returns the plan with names only; makes no write', async () => {
  const c = cloud();
  const { status, r } = await run(body({ dry_run: true }), c);
  assertEquals(status, 200);
  assertEquals([r.ok, r.dry_run, r.writes_made], [true, true, 0]);
  assertEquals(c.writes().length, 0);
  assertEquals(c.paths(), ['/oauth2/token', '/v3/lock/list', '/v3/lock/listKeyboardPwd']);
  assert(r.preconditions.every((p: { ok: boolean }) => p.ok));
  assertEquals(r.plan.deletes.map((d: { name: string; matched: boolean }) => [d.name, d.matched]), [['Guest A', true], ['guest b', true]]);
  assertEquals(r.plan.deletes[0].start_manila, '2026-12-23 14:00');
  assertEquals(r.plan.keep, [{ name: 'Spare', rows: 1 }, { name: 'Family X', rows: 1 }, { name: 'partner', rows: 1 }]);
  assertEquals([r.plan.count_before, r.plan.count_expected_after], [5, 6]);
  noDigits(r);
});

Deno.test('preconditions stop before any write: name/digits mismatch, missing keep, clash, duplicate name, lock alias not exactly one', async () => {
  const cases: [Record<string, unknown>, Opts, string][] = [
    [{ deletes: [{ name: 'Guest Z', digits: '5511' }] }, {}, 'delete_matches_one'],
    [{ deletes: [{ name: 'Guest A', digits: '5512' }] }, {}, 'delete_matches_one'],
    [{ keep: ['Spare', 'Missing one'] }, {}, 'keep_present'],
    [{ adds: [{ ...ADDS[0], digits: '5503' }] }, {}, 'add_digits_free'],
    [{ adds: [{ ...ADDS[0], name: 'guest a' }], deletes: [DELETES[1]] }, {}, 'add_name_free'],
  ];
  for (const [o, opts, check] of cases) {
    for (const dry of [true, false]) {
      const c = cloud(opts);
      const { r } = await run(body({ ...o, dry_run: dry }), c);
      assertEquals([r.ok, r.stopped_at, r.writes_made], [false, 'preconditions', 0], check);
      assert(r.preconditions.some((p: { check: string; ok: boolean }) => p.check === check && !p.ok), check);
      assertEquals(c.writes().length, 0, check);
      noDigits(r);
    }
  }
  for (const locks of [[{ lockId: 77, lockAlias: 'Front door' }, { lockId: 79, lockAlias: 'front door' }], [{ lockId: 78, lockAlias: 'Gate' }]]) {
    const c = cloud({ locks });
    const { r } = await run(body(), c);
    assertEquals([r.ok, r.stopped_at], [false, 'find_lock']);
    assertEquals(c.paths(), ['/oauth2/token', '/v3/lock/list']);
  }
});

Deno.test('happy path: first add then read back, other adds, deletes, final read; keep rows untouched', async () => {
  const c = cloud();
  const { r } = await run(body(), c);
  assertEquals([r.ok, r.writes_made, r.stopped_at], [true, 5, undefined]);
  const L = '/v3/lock/listKeyboardPwd', A = '/v3/keyboardPwd/add', D = '/v3/keyboardPwd/delete';
  assertEquals(c.paths(), ['/oauth2/token', '/v3/lock/list', L, A, L, A, L, A, L, D, L, D, L, L]);
  assertEquals(r.steps.map((s: { step: string }) => s.step), ['sign_in', 'find_lock', 'read_before', 'preconditions', 'add_first', 'add', 'add', 'delete', 'delete', 'read_after']);
  const add1 = c.writes()[0].body;
  assertEquals([add1.get('lockId'), add1.get('addType'), add1.get('keyboardPwdType'), add1.get('keyboardPwdName'), add1.get('keyboardPwd')], ['77', '2', '3', 'Guest C', '5521']);
  assertEquals([Number(add1.get('startDate')), Number(add1.get('endDate'))], [Date.UTC(2026, 11, 26, 4), Date.UTC(2026, 11, 27, 4)]);
  assertEquals(c.writes().slice(3).map((w) => [w.body.get('keyboardPwdId'), w.body.get('deleteType')]), [['41', '2'], ['42', '2']]);
  assertEquals(r.final, { count_before: 5, deleted: 2, added: 3, count_after: 6, count_expected: 6, keep_rows_checked: 3, keep_rows_changed: [], deletes_still_on_lock: [], adds_missing: [], other_rows_same: true });
  assertEquals(c.rows.map((x) => x.keyboardPwdName).sort(), ['Family X', 'Guest C', 'Guest D', 'Guest E', 'Partner', 'Spare']);
  assertEquals(r.steps[4].start_manila, '2026-12-26 12:00');
  noDigits(r);
});

Deno.test('read-back lag: the list catching up a moment later still passes (retries the read)', async () => {
  let slept = 0;
  const c = cloud({ lagReads: 1 });
  const res = await handle(req(body()), env, c.f, () => NOW, { sleep: async () => { slept++; } });
  const r = await res.json();
  assertEquals(r.ok, true);
  assertEquals(slept, 5);
});

Deno.test('stop on first failure: later steps are not done', async () => {
  // First add refused: nothing else written.
  let c = cloud({ addErr: 1 });
  let { r } = await run(body(), c);
  assertEquals([r.ok, r.stopped_at, r.writes_made, c.writes().length], [false, 'add_first', 1, 1]);
  assertEquals([r.steps.at(-1).errcode, r.steps.at(-1).errmsg, r.steps.at(-1).on_lock_after_error], [-3008, 'gateway offline ****', false]);
  // First add stored with a different end: stops after the read-back, no second add, no delete.
  c = cloud({ addShift: H });
  ({ r } = await run(body(), c));
  assertEquals([r.ok, r.stopped_at, c.writes().length], [false, 'add_first_read_back', 1]);
  assert(String(r.steps.at(-1).note).startsWith('end differs'));
  // Second add times out: no deletes; the caller learns it is not on the lock.
  c = cloud({ addThrow: 2 });
  ({ r } = await run(body(), c));
  assertEquals([r.ok, r.stopped_at, c.writes().length, r.steps.at(-1).error, r.steps.at(-1).on_lock_after_error], [false, 'add', 2, 'TypeError', false]);
  assert(!c.paths().includes('/v3/keyboardPwd/delete'));
  // First delete refused: second delete not tried, adds stay (guests still have their new codes).
  c = cloud({ delErr: 1 });
  ({ r } = await run(body(), c));
  assertEquals([r.ok, r.stopped_at, c.writes().length, r.steps.at(-1).gone_after_error], [false, 'delete', 4, false]);
  assertEquals(c.writes().filter((w) => w.path.endsWith('/delete')).length, 1);
  // Time budget: no new write starts once it is used up.
  let t = NOW;
  c = cloud();
  ({ r } = await run(body(), c, () => (t += TIME_BUDGET_MS / 3)));
  assertEquals([r.ok, r.stopped_at], [false, 'time_budget']);
  assert(c.writes().length < 5);
  for (const x of [r]) noDigits(x);
});

Deno.test('final check catches a keep row that changed (and another row that appeared)', async () => {
  const c = cloud({ onDelete: (rows) => { if (rows.length === 6) rows.find((x) => x.keyboardPwdName === 'Spare')!.endDate = NOW + 48 * H; } });
  const { r } = await run(body(), c);
  assertEquals([r.ok, r.stopped_at], [false, 'final_check']);
  assertEquals(r.final.keep_rows_changed, ['Spare']);
  const c2 = cloud({ onDelete: (rows) => { if (rows.length === 6) rows.push({ keyboardPwdId: 999, keyboardPwd: '5599', keyboardPwdName: 'Intruder', keyboardPwdType: 2, startDate: NOW, endDate: 0 }); } });
  const r2 = (await run(body(), c2)).r;
  assertEquals([r2.ok, r2.stopped_at], [false, 'delete_read_back']);
  assertEquals(r2.steps.at(-1).note, 'other rows changed');
});

Deno.test('allowlist: only sign-in, lock list, passcode list, gateway period add, gateway delete', async () => {
  assertEquals([...PATHS].sort(), ['/oauth2/token', '/v3/keyboardPwd/add', '/v3/keyboardPwd/delete', '/v3/lock/list', '/v3/lock/listKeyboardPwd']);
  let calls = 0;
  const post = ttPost(async () => { calls++; return new Response('{}'); }, 'https://api.example.test');
  for (const p of ['/v3/lock/unlock', '/v3/lock/lock', '/v3/keyboardPwd/change', '/v3/keyboardPwd/get', '/v3/lock/deleteAllKeyboardPwd', '/v3/identityCard/list',
    '/v3/identityCard/add', '/v3/identityCard/delete', '/v3/identityCard/clear', '/v3/lock/delete', '/v3/lock/rename', '/v3/key/send', '/v3/gateway/unlock',
    '/v3/keyboardPwd/add/../../lock/unlock', '/v3/keyboardPwd/delete?x=1', '']) {
    await assertRejects(() => post(p, {}), NotAllowed);
  }
  await assertRejects(() => post('/v3/keyboardPwd/add', { addType: '1', keyboardPwdType: '3' }), NotAllowed);
  await assertRejects(() => post('/v3/keyboardPwd/add', { addType: '2', keyboardPwdType: '2' }), NotAllowed);
  await assertRejects(() => post('/v3/keyboardPwd/delete', { deleteType: '1' }), NotAllowed);
  assertEquals(calls, 0);
  const src = await Deno.readTextFile(new URL('./apply.ts', import.meta.url));
  for (const w of ['unlock\'', '/lock/lock', '/change', '/clear', 'identityCard', 'deleteAll', '/rename', '/key/send', '/gateway/']) assert(!src.includes(w), w);
  const c = cloud();
  await run(body(), c);
  assert(c.paths().every((p) => PATHS.has(p)));
});

Deno.test('Manila conversion: UTC+8 both ways, impossible dates refused, minute compare', () => {
  assertEquals(manilaToMs('2026-12-26 14:00'), Date.UTC(2026, 11, 26, 6, 0));
  assertEquals(manilaToMs('2027-01-01 07:00'), Date.UTC(2026, 11, 31, 23, 0));
  assertEquals(manilaToMs('2026-12-29 00:00'), Date.UTC(2026, 11, 28, 16, 0));
  assertEquals(manila(manilaToMs('2027-01-08 12:00')), '2027-01-08 12:00');
  for (const bad of ['2026-02-30 12:00', '2026-12-26 24:00', '2026-12-26T12:00', '26-12-2026 12:00', '', null, 5]) assertEquals(manilaToMs(bad), null, String(bad));
  assert(sameMinute(Date.UTC(2026, 11, 26, 6, 0, 0), Date.UTC(2026, 11, 26, 6, 0, 59, 999)));
  assert(!sameMinute(Date.UTC(2026, 11, 26, 6, 0), Date.UTC(2026, 11, 26, 6, 1)));
  assert(!sameMinute(null, 1));
});

Deno.test('logs carry step names, counts and error codes only: no digits, names or secrets', async () => {
  const logged: string[] = [];
  const keep = { log: console.log, info: console.info, warn: console.warn, error: console.error, debug: console.debug };
  const spy = (...a: unknown[]) => { logged.push(a.map((x) => (typeof x === 'string' ? x : JSON.stringify(x))).join(' ')); };
  Object.assign(console, { log: spy, info: spy, warn: spy, error: spy, debug: spy });
  try {
    await run(body(), cloud());
    await run(body({ dry_run: true }), cloud());
    await run(body(), cloud({ addErr: 1 }));
    await run(body(), cloud({ addThrow: 2 }));
    await run(body(), cloud({ delErr: 2 }));
    await run(body({ deletes: [{ name: 'Guest Z', digits: '5511' }] }), cloud());
    await run({ ...body(), adds: [{ ...ADDS[0], digits: '55x1' }] }, cloud());
    await handle(req(body()), env, (async () => { throw new TypeError('boom 5521'); }) as never, () => NOW, deps);
  } finally {
    Object.assign(console, keep);
  }
  assert(logged.length >= 20);
  const all = logged.join('\n');
  for (const bad of [...FAKE_DIGITS, 'Guest', 'Spare', 'Family', 'Partner', 'owner_user', 'Front', 'TOKEN-SECRET', 'csec', 'pw-secret', 'boom', 'keyboardPwd']) assert(!all.includes(bad), bad);
  // TTLock error codes (like -3008) are the only numbers allowed; nothing else with 4+ digits.
  assert(!/\d{4,}/.test(all.replace(/errcode=-?\d+/g, 'errcode=N')), all);
});
