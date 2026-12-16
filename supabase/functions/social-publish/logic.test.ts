// deno test --node-modules-dir=none --allow-env --allow-read social-publish/logic.test.ts
// s137: the publish state machine with a fake Graph: off, nothing due, waiting_for_meta (switch off or no token), a container still pending, finished
// (Instagram, permalink, then Facebook), Instagram done and Facebook failed (and the retry that skips Instagram), the third failure, a dead container,
// the cached Instagram id, a claim lost to another run, the token only in the Authorization header, and the exact table and RPC names.
// Frozen clock: sleep moves the fake clock; no Date.now() anywhere.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { errorText, fullCaption, type Graph, type GraphResult, handle, type Patch, type PostRow, type PublishDeps, runPublish, type Settings } from './logic.ts';
import { type DbLike, makeDeps, makeGraph } from './deps.ts';

const T0 = Date.UTC(2026, 11, 16, 10, 0, 0); // Wednesday 18:00 Manila
const PAGE = '699640026568720', IG = '17841400000000000';
const row = (n: number, o: Partial<PostRow> = {}): PostRow => ({
  id: `e1370000-0000-4000-8000-00000000000${n}`, status: 'approved', image_url: `https://cascadereservations-del.github.io/Stay_At_CascadeGSC/assets/images/social/p${n}.jpg`,
  caption: 'Fresh linens and a quiet afternoon. Book through the link in bio.', hashtags: ['#CascadeHideaway', '#GenSan'], attempts: 0,
  ig_container_id: null, ig_media_id: null, ig_permalink: null, fb_post_id: null, ...o,
});
const okJ = (json: Record<string, unknown>): GraphResult => ({ ok: true, json });
const metaErr = (code: string, message: string): GraphResult => ({ ok: false, status: 400, code, message });

type Script = Record<string, GraphResult | GraphResult[]>;
function fakeGraph(script: Script) {
  const calls: string[] = [];
  const take = (k: string): GraphResult => {
    const v = script[k];
    if (!v) return metaErr('unexpected', k);
    if (Array.isArray(v)) return v.length > 1 ? v.shift()! : v[0];
    return v;
  };
  const g: Graph = {
    get: async (path, fields) => { calls.push(`GET ${path}?fields=${fields}`); return take(`GET ${path}?fields=${fields}`); },
    post: async (path, form) => { calls.push(`POST ${path} ${JSON.stringify(form)}`); return take(`POST ${path}`); },
  };
  return { g, calls };
}

function fake(rows: PostRow[], o: { settings?: Settings | null; graph?: Graph | null; claim?: boolean | null } = {}) {
  let now = T0;
  const patches: Array<{ id: string; p: Patch }> = [], waiting: string[][] = [], saved: string[] = [], logs: string[] = [];
  const s: Settings | null = o.settings === undefined ? { on: true, publish_live: true, ig_user_id: IG } : o.settings;
  const d: PublishDeps = {
    nowMs: () => now,
    sleep: async (ms) => { now += ms; },
    settings: async () => (s ? { ...s } : null),
    saveIgUserId: async (id) => { saved.push(id); },
    due: async () => rows.map((r) => ({ ...r })),
    claim: async () => (o.claim === undefined ? true : o.claim),
    patch: async (id, p) => { patches.push({ id, p }); return true; },
    markWaiting: async (ids) => { waiting.push(ids); return true; },
    graph: o.graph === undefined ? null : o.graph,
    pageId: PAGE,
    log: (m) => logs.push(m),
  };
  return { d, patches, waiting, saved, logs, elapsed: () => now - T0 };
}
const FULL = (r: PostRow) => fullCaption(r);

Deno.test('caption sent: caption, a blank line, then the tags; no tags = the caption alone', () => {
  assertEquals(fullCaption(row(1)), 'Fresh linens and a quiet afternoon. Book through the link in bio.\n\n#CascadeHideaway #GenSan');
  assertEquals(fullCaption(row(1, { hashtags: [] })), 'Fresh linens and a quiet afternoon. Book through the link in bio.');
});

Deno.test('off, nothing due, a failed read', async () => {
  assertEquals(await runPublish(fake([row(1)], { settings: { on: false, publish_live: true, ig_user_id: null } }).d), { ok: true, due: 0, rows: [], skipped: 'off' });
  assertEquals(await runPublish(fake([], { graph: fakeGraph({}).g }).d), { ok: true, due: 0, rows: [], skipped: 'none_due' });
  assertEquals(await runPublish(fake([row(1)], { settings: null }).d), { ok: false, due: 0, rows: [], reason: 'settings_failed' });
});

Deno.test('waiting_for_meta: publish_live false, or no token: the error only, nothing sent, status and attempts untouched', async () => {
  const fg = fakeGraph({});
  const a = fake([row(1), row(2)], { settings: { on: true, publish_live: false, ig_user_id: IG }, graph: fg.g });
  assertEquals(await runPublish(a.d), { ok: true, due: 2, rows: [], waiting_for_meta: 2 });
  assertEquals(a.waiting, [[row(1).id, row(2).id]]);
  assertEquals(a.patches, []);
  assertEquals(fg.calls, []);
  const b = fake([row(1)], { settings: { on: true, publish_live: true, ig_user_id: IG }, graph: null });
  assertEquals((await runPublish(b.d)).waiting_for_meta, 1);
  assertEquals(b.patches, []);
});

Deno.test('finished: container, poll, publish, permalink, then the Facebook Page; published', async () => {
  const r = row(1);
  const fg = fakeGraph({
    [`POST ${IG}/media`]: okJ({ id: 'c1' }),
    'GET c1?fields=status_code': [okJ({ status_code: 'IN_PROGRESS' }), okJ({ status_code: 'FINISHED' })],
    [`POST ${IG}/media_publish`]: okJ({ id: 'm1' }),
    'GET m1?fields=permalink': okJ({ permalink: 'https://www.instagram.com/p/abc/' }),
    [`POST ${PAGE}/photos`]: okJ({ id: 'photo1', post_id: `${PAGE}_99` }),
  });
  const f = fake([r], { graph: fg.g });
  const out = await runPublish(f.d);
  assertEquals(out.rows, [{ id: r.id, step: 'published', ok: true, status: 'published' }]);
  assertEquals(fg.calls, [
    `POST ${IG}/media ${JSON.stringify({ image_url: r.image_url, caption: FULL(r) })}`,
    'GET c1?fields=status_code', 'GET c1?fields=status_code',
    `POST ${IG}/media_publish {"creation_id":"c1"}`,
    'GET m1?fields=permalink',
    `POST ${PAGE}/photos ${JSON.stringify({ url: r.image_url, message: FULL(r) })}`,
  ]);
  assertEquals(f.patches.map((x) => x.p), [
    { ig_container_id: 'c1' }, { ig_media_id: 'm1' }, { ig_permalink: 'https://www.instagram.com/p/abc/' }, { fb_post_id: `${PAGE}_99` }, { status: 'published', error: null },
  ]);
  assertEquals(f.elapsed(), 5000, 'one 5 s wait between the two polls');
  assertEquals(f.logs, [`social-publish ${r.id} published true`]);
});

Deno.test('container still pending after 40 s: container kept, back to approved, no attempt counted, Facebook not touched', async () => {
  const r = row(1);
  const fg = fakeGraph({ [`POST ${IG}/media`]: okJ({ id: 'c1' }), 'GET c1?fields=status_code': okJ({ status_code: 'IN_PROGRESS' }) });
  const f = fake([r], { graph: fg.g });
  const out = await runPublish(f.d);
  assertEquals(out.rows, [{ id: r.id, step: 'ig_pending', ok: true, status: 'approved' }]);
  assertEquals(f.patches.map((x) => x.p), [{ ig_container_id: 'c1' }, { status: 'approved', ig_container_id: 'c1', error: null }]);
  assertEquals(fg.calls.filter((c) => c.startsWith('GET c1')).length, 9); // t = 0, 5 .. 40 s
  assert(f.elapsed() <= 40_000);
  assert(!fg.calls.some((c) => c.includes('/photos')) && !fg.calls.some((c) => c.includes('media_publish')));
});

Deno.test('a pending container is reused on the next run (no second container)', async () => {
  const r = row(1, { ig_container_id: 'c1' });
  const fg = fakeGraph({
    'GET c1?fields=status_code': okJ({ status_code: 'FINISHED' }), [`POST ${IG}/media_publish`]: okJ({ id: 'm1' }),
    'GET m1?fields=permalink': okJ({ permalink: 'https://www.instagram.com/p/abc/' }), [`POST ${PAGE}/photos`]: okJ({ post_id: 'fb1' }),
  });
  const f = fake([r], { graph: fg.g });
  assertEquals((await runPublish(f.d)).rows[0].status, 'published');
  assert(!fg.calls.some((c) => c.startsWith(`POST ${IG}/media `)));
});

Deno.test('Instagram done, Facebook failed: ig_media_id kept, attempts + 1, approved, the short Meta error; the next run skips Instagram', async () => {
  const r = row(1);
  const fg = fakeGraph({
    [`POST ${IG}/media`]: okJ({ id: 'c1' }), 'GET c1?fields=status_code': okJ({ status_code: 'FINISHED' }), [`POST ${IG}/media_publish`]: okJ({ id: 'm1' }),
    'GET m1?fields=permalink': okJ({ permalink: 'https://www.instagram.com/p/abc/' }),
    [`POST ${PAGE}/photos`]: metaErr('meta_200', '(#200) Requires pages_manage_posts permission'),
  });
  const f = fake([r], { graph: fg.g });
  const out = await runPublish(f.d);
  assertEquals(out.rows, [{ id: r.id, step: 'facebook', ok: false, status: 'approved', error: 'meta_200: (#200) Requires pages_manage_posts permission' }]);
  assertEquals(f.patches.at(-1)!.p, { status: 'approved', attempts: 1, error: 'meta_200: (#200) Requires pages_manage_posts permission' });
  assert(f.patches.some((x) => x.p.ig_media_id === 'm1'));
  // the next run: the row comes back with ig_media_id set and attempts 1
  const again = row(1, { ig_media_id: 'm1', ig_permalink: 'https://www.instagram.com/p/abc/', attempts: 1 });
  const fg2 = fakeGraph({ [`POST ${PAGE}/photos`]: okJ({ post_id: 'fb1' }) });
  const f2 = fake([again], { graph: fg2.g });
  assertEquals((await runPublish(f2.d)).rows, [{ id: r.id, step: 'published', ok: true, status: 'published' }]);
  assertEquals(fg2.calls, [`POST ${PAGE}/photos ${JSON.stringify({ url: again.image_url, message: FULL(again) })}`], 'Instagram is never published twice');
  assertEquals(f2.patches.map((x) => x.p), [{ fb_post_id: 'fb1' }, { status: 'published', error: null }]);
});

Deno.test('the third failure: failed', async () => {
  const fg = fakeGraph({ [`POST ${IG}/media`]: metaErr('meta_9004_2207052', 'Media download has failed') });
  const f = fake([row(1, { attempts: 2 })], { graph: fg.g });
  const out = await runPublish(f.d);
  assertEquals(out.rows[0], { id: row(1).id, step: 'ig_container', ok: false, status: 'failed', error: 'meta_9004_2207052: Media download has failed' });
  assertEquals(f.patches.at(-1)!.p, { status: 'failed', attempts: 3, error: 'meta_9004_2207052: Media download has failed' });
});

Deno.test('a dead container (ERROR): cleared so the next try makes a new one, attempt counted', async () => {
  const fg = fakeGraph({ 'GET c9?fields=status_code': okJ({ status_code: 'ERROR' }) });
  const f = fake([row(1, { ig_container_id: 'c9' })], { graph: fg.g });
  const out = await runPublish(f.d);
  assertEquals(out.rows[0].status, 'approved');
  assertEquals(f.patches.map((x) => x.p), [{ ig_container_id: null }, { status: 'approved', attempts: 1, error: 'container_error: Instagram could not prepare the photo' }]);
});

Deno.test('the Instagram id: read once from the Page and cached; a Page without one is an error on the row', async () => {
  const fg = fakeGraph({
    [`GET ${PAGE}?fields=instagram_business_account`]: okJ({ instagram_business_account: { id: IG }, id: PAGE }),
    [`POST ${IG}/media`]: okJ({ id: 'c1' }), 'GET c1?fields=status_code': okJ({ status_code: 'FINISHED' }), [`POST ${IG}/media_publish`]: okJ({ id: 'm1' }),
    'GET m1?fields=permalink': okJ({ permalink: 'https://www.instagram.com/p/a/' }), [`POST ${PAGE}/photos`]: okJ({ post_id: 'fb1' }),
  });
  const f = fake([row(1), row(2)], { graph: fg.g, settings: { on: true, publish_live: true, ig_user_id: null } });
  const out = await runPublish(f.d);
  assertEquals(out.rows.map((x) => x.status), ['published', 'published']);
  assertEquals(f.saved, [IG]);
  assertEquals(fg.calls.filter((c) => c.includes('instagram_business_account')).length, 1);
  const none = fakeGraph({ [`GET ${PAGE}?fields=instagram_business_account`]: okJ({ id: PAGE }) });
  const f2 = fake([row(1)], { graph: none.g, settings: { on: true, publish_live: true, ig_user_id: null } });
  assertEquals((await runPublish(f2.d)).rows[0].step, 'ig_user');
  assertEquals(f2.patches.at(-1)!.p.attempts, 1);
});

Deno.test('a claim lost to another run: nothing sent for that row; a failed claim is reported', async () => {
  const fg = fakeGraph({});
  const f = fake([row(1)], { graph: fg.g, claim: false });
  assertEquals((await runPublish(f.d)).rows, [{ id: row(1).id, step: 'taken', ok: true }]);
  assertEquals(fg.calls, []);
  const f2 = fake([row(1)], { graph: fg.g, claim: null });
  const out = await runPublish(f2.d);
  assertEquals([out.ok, out.reason], [false, 'rpc_failed']);
});

Deno.test('errorText: short, no control characters, long opaque runs cut out', () => {
  assertEquals(errorText('meta_190', 'Invalid OAuth access token - Cannot parse access token EAAGm0PX4ZCpsBAKZCZBvh8aLn5rYqDZD12345678901234'), 'meta_190: Invalid OAuth access token - Cannot parse access token [x]');
  assertEquals(errorText('meta_1', 'a\nb'), 'meta_1: a b');
  assertEquals(errorText('', ''), 'error');
  assert(errorText('x', 'y'.repeat(1000)).length <= 300);
});

Deno.test('handle: preflight, POST only, the caller check before anything runs', async () => {
  const f = fake([row(1)], { graph: fakeGraph({}).g });
  let read = false;
  f.d.settings = async () => { read = true; return { on: true, publish_live: false, ig_user_id: null }; };
  assertEquals((await handle(new Request('https://x.invalid/', { method: 'OPTIONS' }), { authorized: () => false, deps: f.d })).status, 200);
  assertEquals((await handle(new Request('https://x.invalid/', { method: 'GET' }), { authorized: () => true, deps: f.d })).status, 405);
  const r = await handle(new Request('https://x.invalid/', { method: 'POST' }), { authorized: () => false, deps: f.d });
  assertEquals([r.status, await r.json(), read], [401, { ok: false, reason: 'unauthorized' }, false]);
  assertEquals((await handle(new Request('https://x.invalid/', { method: 'POST', body: '{}' }), { authorized: () => true, deps: f.d })).status, 200);
});

Deno.test('Graph client: the token only in the Authorization header, form bodies, Meta errors kept short', async () => {
  const seen: Array<{ url: string; method: string; auth: string; body: string }> = [];
  const replies = [
    new Response(JSON.stringify({ id: 'c1' }), { status: 200 }),
    new Response(JSON.stringify({ error: { message: 'Unsupported post request', type: 'GraphMethodException', code: 100, error_subcode: 33, fbtrace_id: 'AbCdEf' } }), { status: 400 }),
    new Response('not json', { status: 502 }),
  ];
  const fetcher = (async (u: string, init: RequestInit) => {
    seen.push({ url: String(u), method: String(init.method), auth: String((init.headers as Record<string, string>).Authorization), body: String(init.body ?? '') });
    return replies.shift()!;
  }) as unknown as typeof fetch;
  const g = makeGraph('test-token-value', fetcher, () => undefined);
  assertEquals(await g.post(`${IG}/media`, { image_url: 'https://x.invalid/a.jpg', caption: 'Hi there\n\n#GenSan' }), { ok: true, json: { id: 'c1' } });
  assertEquals(await g.get('c1', 'status_code'), { ok: false, status: 400, code: 'meta_100_33', message: 'Unsupported post request' });
  assertEquals(await g.get('m1', 'permalink'), { ok: false, status: 502, code: 'http_502', message: '' });
  assertEquals(seen.map((s) => s.url), [`https://graph.facebook.com/v21.0/${IG}/media`, 'https://graph.facebook.com/v21.0/c1?fields=status_code', 'https://graph.facebook.com/v21.0/m1?fields=permalink']);
  assert(seen.every((s) => s.auth === 'Bearer test-token-value' && !s.url.includes('test-token-value') && !s.body.includes('test-token-value')));
  assertEquals(new URLSearchParams(seen[0].body).get('caption'), 'Hi there\n\n#GenSan');
  assertEquals(await g.get('../me', 'id'), { ok: false, status: 0, code: 'bad_path', message: '' });
  assertEquals(seen.length, 3, 'a bad path is never requested');
});

Deno.test('deps: app_settings social, social_due_v1, the claim only while approved, the waiting mark only on approved rows', async () => {
  const log: string[] = [];
  const q = (t: string) => {
    const chain: Record<string, unknown> = {};
    const rec = (m: string) => (...a: unknown[]) => { log.push(`${t}.${m}(${JSON.stringify(a)})`); return chain; };
    for (const m of ['select', 'eq', 'in', 'update', 'maybeSingle']) chain[m] = rec(m);
    chain.then = (res: (v: unknown) => void) => res(t === 'app_settings' ? { data: { value: { on: true, publish_live: true, ig_user_id: IG } }, error: null } : { data: [{ id: 'x' }], error: null });
    return chain;
  };
  const db: DbLike = { from: q, rpc: (fn, args) => { log.push(`rpc ${fn} ${JSON.stringify(args ?? null)}`); return Promise.resolve({ data: [{ ...row(1), extra: 'dropped' }], error: null }); } };
  const d = makeDeps({ db, graph: null, pageId: PAGE, nowMs: () => T0 });
  assertEquals(await d.settings(), { on: true, publish_live: true, ig_user_id: IG });
  assertEquals(await d.due(), [row(1)]);
  assertEquals(await d.claim('id1'), true);
  assertEquals(await d.markWaiting(['id1', 'id2']), true);
  assertEquals(await d.patch('id1', { status: 'published', error: null }), true);
  assert(log.includes('app_settings.eq(["key","social"])'));
  assert(log.includes('rpc social_due_v1 null'));
  assert(log.includes('social_posts.update([{"status":"publishing"}])') && log.includes('social_posts.eq(["status","approved"])'));
  assert(log.includes('social_posts.update([{"error":"waiting_for_meta"}])') && log.includes('social_posts.in(["id",["id1","id2"]])'));
  // a setting without the switch reads as on, publish_live off
  const db2: DbLike = { from: () => { const c: Record<string, unknown> = {}; for (const m of ['select', 'eq', 'maybeSingle']) c[m] = () => c; c.then = (res: (v: unknown) => void) => res({ data: null, error: null }); return c; }, rpc: db.rpc };
  assertEquals(await makeDeps({ db: db2, graph: null, pageId: PAGE, nowMs: () => T0 }).settings(), { on: true, publish_live: false, ig_user_id: null });
});
