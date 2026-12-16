// deno test --node-modules-dir=none --allow-env --allow-read social-draft/logic.test.ts
// s137: the kind rotation, Wednesday 18:00 Manila, the photo pick, the caption post-check and its template fallback, the hashtags, the order of events
// of a run (exists, library, insert, one push), the caller check and the exact table and RPC names. Frozen clock: no Date.now() anywhere.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import {
  BASE_TAGS, buildHashtags, checkCaption, claimKey, type DraftDeps, handle, isoWeek, KINDS, kindFor, type Library, makeCaption, type NewPost, parseCaption,
  parseLibrary, pickPhoto, PUSH_MESSAGE, publishAtFor, runDraft, TAG_RE, TEMPLATE, weekStartManila, type Sub, type PushResult,
} from './logic.ts';
import { type DbLike, draftModel, makeDeps } from './deps.ts';

const NOW = Date.UTC(2026, 11, 14, 1, 0, 0); // Monday 14 Dec 2026, 09:00 Manila (the cron time)
const LIB_RAW = {
  version: 1, base: 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/',
  photos: [
    { key: 'bed-bright', file: 'assets/images/social/bed-bright.jpg', alt: 'Queen bed with crisp white linens', kinds: ['feature', 'guest_love'] },
    { key: 'living-corner', file: 'assets/images/social/living-corner.jpg', alt: 'Cosy corner', kinds: ['feature', 'tip'] },
    { key: 'kitchen', file: 'assets/images/social/kitchen.jpg', alt: 'White kitchenette', kinds: ['feature', 'tip'] },
    { key: 'coffee-steam', file: 'assets/images/social/coffee-steam.jpg', alt: 'Coffee', kinds: ['tip', 'guest_love'] },
    { key: 'porch', file: 'assets/images/social/porch.jpg', alt: 'Porch', kinds: ['tip'] },
    { key: 'shower', file: 'assets/images/social/shower.jpg', alt: 'Shower', kinds: ['feature'] },
  ],
};
const lib = (): Library => parseLibrary(LIB_RAW)!;
const ok: PushResult = { ok: true, status: 201, gone: false, transient: false };
const subs: Sub[] = [{ id: 's1', endpoint: 'https://fcm.googleapis.com/fcm/send/a', p256dh: 'p', auth: 'a' }, { id: 's2', endpoint: 'https://fcm.googleapis.com/fcm/send/b', p256dh: 'p', auth: 'a' }];
const GOOD = 'Slow mornings are our favourite part of a stay. Pour a coffee, open the curtains and let the light do the rest. Message us to plan your visit.';

function fake(o: Partial<DraftDeps> & { model?: () => Promise<{ text: string; model: string }>; results?: PushResult[] } = {}) {
  const calls: string[] = [], inserted: NewPost[] = [], pushed: string[] = [], results = [...(o.results ?? [])];
  const deps: DraftDeps = {
    nowMs: () => NOW,
    weekExists: async (w) => { calls.push(`exists:${w}`); return false; },
    library: async () => { calls.push('library'); return LIB_RAW; },
    usedPhotos: async () => { calls.push('used'); return []; },
    callModel: o.model ?? (async () => { calls.push('model'); return { text: JSON.stringify({ caption: GOOD }), model: 'google/gemini-3.6-flash' }; }),
    insert: async (p) => { calls.push('insert'); inserted.push(p); return 'e1370000-0000-4000-8000-000000000001'; },
    recipients: async () => { calls.push('recipients'); return subs; },
    claim: async (k) => { calls.push(`claim:${k}`); return true; },
    push: async (s) => { pushed.push(s.id); return results.shift() ?? ok; },
    deleteSub: async (id) => { calls.push(`delete:${id}`); },
    touchSub: async (id) => { calls.push(`touch:${id}`); },
    log: () => {},
    ...o,
  };
  return { deps, calls, inserted, pushed };
}

// ---- dates and kinds ------------------------------------------------------------------------------------------------------------------------------------------------
Deno.test('kind: ISO week % 3 = 0 tip, 1 feature, 2 guest_love (the same weeks as the pgTAP test)', () => {
  assertEquals([isoWeek('2030-03-04'), isoWeek('2030-03-11'), isoWeek('2030-03-18'), isoWeek('2026-12-28'), isoWeek('2026-12-14'), isoWeek('2027-01-04')], [10, 11, 12, 53, 51, 1]);
  assertEquals([kindFor('2030-03-04'), kindFor('2030-03-11'), kindFor('2030-03-18'), kindFor('2026-12-28')], ['feature', 'guest_love', 'tip', 'guest_love']);
  assertEquals(kindFor('2026-12-14'), 'tip');
  assertEquals(kindFor('2027-01-04'), 'feature');
});

Deno.test('week: the Manila Monday, across the UTC day line', () => {
  assertEquals(weekStartManila(NOW), '2026-12-14');
  assertEquals(weekStartManila(Date.UTC(2026, 11, 13, 15, 59)), '2026-12-07'); // Sunday 23:59 Manila
  assertEquals(weekStartManila(Date.UTC(2026, 11, 13, 16, 0)), '2026-12-14'); // Monday 00:00 Manila (still Sunday in UTC)
  assertEquals(weekStartManila(Date.UTC(2026, 11, 20, 15, 0)), '2026-12-14'); // Sunday 23:00 Manila
});

Deno.test('publish time: Wednesday 18:00 Manila of the week = 10:00 UTC', () => {
  assertEquals(publishAtFor('2026-12-14'), '2026-12-16T10:00:00.000Z');
  assertEquals(publishAtFor('2026-12-28'), '2026-12-30T10:00:00.000Z');
  assertEquals(new Date(publishAtFor('2026-12-14')).getUTCDay(), 3);
});

// ---- library and photo pick -------------------------------------------------------------------------------------------------------------------------------------------
Deno.test('library: https image urls from base + file; bad photos dropped; a bad file is null', () => {
  const l = lib();
  assertEquals(l.photos.length, 6);
  assertEquals(l.photos[0].image_url, 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/assets/images/social/bed-bright.jpg');
  const bad = parseLibrary({ base: 'https://x.invalid/', photos: [{ key: 'A B', file: 'a.jpg', kinds: ['tip'] }, { key: 'ok', file: '../a.jpg', kinds: ['tip'] }, { key: 'k', file: 'k.jpg', kinds: ['promo'] }] });
  assertEquals(bad, null);
  assertEquals(parseLibrary({ base: 'http://x.invalid/', photos: LIB_RAW.photos }), null);
  assertEquals(parseLibrary(null), null);
  assertEquals(parseLibrary({ base: 'https://x.invalid/', photos: 'no' }), null);
});

Deno.test('photo: the kind only, never used first in library order', () => {
  assertEquals(pickPhoto(lib(), 'tip', [])!.key, 'living-corner');
  assertEquals(pickPhoto(lib(), 'guest_love', [])!.key, 'bed-bright');
});

Deno.test('photo: never one of the last 3 used, then the least recently used', () => {
  // tip photos: living-corner, kitchen, coffee-steam, porch. Used (newest first): kitchen, bed-bright, porch, living-corner (older), coffee-steam (oldest).
  const used = [
    { photo_key: 'kitchen', week_start: '2026-12-07' }, { photo_key: 'bed-bright', week_start: '2026-11-30' }, { photo_key: 'porch', week_start: '2026-11-23' },
    { photo_key: 'living-corner', week_start: '2026-11-16' }, { photo_key: 'coffee-steam', week_start: '2026-11-09' },
  ];
  assertEquals(pickPhoto(lib(), 'tip', used)!.key, 'coffee-steam'); // kitchen and porch are in the last 3; of living-corner and coffee-steam, coffee-steam is older
  const shuffled = [used[4], used[1], used[3], used[0], used[2]];
  assertEquals(pickPhoto(lib(), 'tip', shuffled)!.key, 'coffee-steam', 'order of the input does not matter');
  // feature: never-used shower beats every used photo
  assertEquals(pickPhoto(lib(), 'feature', used)!.key, 'shower');
});

Deno.test('photo: none left when every photo of the kind is among the last 3', () => {
  const one: Library = { base: 'https://x.invalid/', photos: [lib().photos[4]] }; // porch, tip only
  assertEquals(pickPhoto(one, 'tip', [{ photo_key: 'porch', week_start: '2026-12-07' }]), null);
  assertEquals(pickPhoto(one, 'feature', []), null);
});

// ---- caption ----------------------------------------------------------------------------------------------------------------------------------------------------------
Deno.test('caption check: a caption in the voice passes, trimmed', () => {
  assertEquals(checkCaption(`  ${GOOD}  `), { ok: true, caption: GOOD });
  assertEquals(checkCaption('Fresh linens and a quiet afternoon. We keep it ready for you! Book through the link in bio. \u2728\ud83c\udf3f').ok, true);
});

Deno.test('caption check: each refusal names its reason', () => {
  const r = (s: unknown) => { const c = checkCaption(s); return c.ok ? 'ok' : c.reason; };
  assertEquals(r(''), 'empty');
  assertEquals(r(42), 'not_text');
  assertEquals(r('x'.repeat(601)), 'too_long');
  assertEquals(r('Stay 2 nights with us. Message us.'), 'digit');
  assertEquals(r('Stay with us. Visit cascade.ph today.'), 'url');
  assertEquals(r('Stay with us. See https://x.invalid'), 'url');
  assertEquals(r('Stay with us. www.example soon.'), 'url');
  assertEquals(r('Stay with us. Tag @cascade.'), 'at_sign');
  assertEquals(r('Stay with us. #GenSan'), 'hashtag');
  assertEquals(r('Stay with us \u2014 we mean it. Message us.'), 'dash');
  assertEquals(r('Stay with us \u2013 we mean it. Message us.'), 'dash');
  assertEquals(r('A guest said \u201cperfect\u201d. Message us.'), 'quote');
  assertEquals(r('Rooms from \u20b1 only. Message us.'), 'currency');
  assertEquals(r('Best price in town. Message us.'), 'banned_word');
  assertEquals(r('A special discount awaits. Message us.'), 'banned_word');
  assertEquals(r('See you in December. Message us.'), 'banned_word');
  assertEquals(r('Call us anytime. Message us.'), 'banned_word');
  assertEquals(r('Your door code is ready. Message us.'), 'banned_word');
  assertEquals(r('Come stay! Message us!'), 'exclamations');
  assertEquals(r('Come stay \u2728\ud83c\udf3f\u2600\ufe0f. Message us.'), 'emoji');
});

Deno.test('caption: every template passes its own check', () => {
  for (const k of KINDS) assertEquals(checkCaption(TEMPLATE[k]), { ok: true, caption: TEMPLATE[k] }, k);
});

Deno.test('caption: the model text when it passes, the template when it is refused, bad JSON or the model fails', async () => {
  const photo = lib().photos[1];
  const m = (text: string) => async () => ({ text, model: 'm1' });
  assertEquals(await makeCaption('tip', photo, m(JSON.stringify({ caption: GOOD }))), { caption: GOOD, source: 'model', reason: null, model: 'm1' });
  assertEquals(await makeCaption('tip', photo, m('```json\n' + JSON.stringify({ caption: GOOD }) + '\n```')), { caption: GOOD, source: 'model', reason: null, model: 'm1' });
  assertEquals(await makeCaption('tip', photo, m(JSON.stringify({ caption: 'Book now for only 999. Message us.' }))), { caption: TEMPLATE.tip, source: 'template', reason: 'digit', model: 'm1' });
  assertEquals(await makeCaption('feature', photo, m('not json')), { caption: TEMPLATE.feature, source: 'template', reason: 'bad_json', model: 'm1' });
  assertEquals(await makeCaption('guest_love', photo, async () => { throw new Error('timeout'); }), { caption: TEMPLATE.guest_love, source: 'template', reason: 'model_timeout', model: null });
  assertEquals(parseCaption('{"caption": 5}'), null);
  assertEquals(parseCaption('[]'), null);
});

// ---- hashtags ---------------------------------------------------------------------------------------------------------------------------------------------------------
Deno.test('hashtags: the four house tags plus two of the kind, all valid, at most 12, rotating by week', () => {
  for (const k of KINDS) {
    const t = buildHashtags(k, '2026-12-14');
    assertEquals(t.slice(0, 4), BASE_TAGS);
    assert(t.length >= 5 && t.length <= 7 && t.length <= 12, `${k}: ${t.length}`);
    assert(t.every((x) => TAG_RE.test(x)), k);
    assertEquals(new Set(t).size, t.length);
  }
  assertEquals(buildHashtags('tip', '2026-12-14'), [...BASE_TAGS, '#TravelTips', '#GenSanTravel']); // week 51: floor(51 / 3) % 4 = 1
  assertEquals(buildHashtags('tip', '2027-02-08'), [...BASE_TAGS, '#GenSanTravel', '#MindanaoTravel']); // week 6: floor(6 / 3) % 4 = 2
});

// ---- the run ----------------------------------------------------------------------------------------------------------------------------------------------------------
Deno.test('run: a draft for this week, the photo, the caption, the tags, Wednesday 18:00 Manila, then one push to the owners and admins', async () => {
  const f = fake();
  const out = await runDraft(f.deps);
  assertEquals(out, {
    ok: true,
    created: { id: 'e1370000-0000-4000-8000-000000000001', week_start: '2026-12-14', kind: 'tip', photo_key: 'living-corner', caption_source: 'model', caption_reason: null },
    push: { status: 'sent', sent: 2, gone: 0, failed: 0 },
  });
  assertEquals(f.inserted, [{
    property_id: '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', week_start: '2026-12-14', kind: 'tip', photo_key: 'living-corner',
    image_url: 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/assets/images/social/living-corner.jpg', caption: GOOD,
    hashtags: buildHashtags('tip', '2026-12-14'), publish_at: '2026-12-16T10:00:00.000Z',
  }]);
  assertEquals(f.calls, ['exists:2026-12-14', 'library', 'used', 'model', 'insert', 'recipients', `claim:${claimKey('e1370000-0000-4000-8000-000000000001')}`, 'touch:s1', 'touch:s2']);
  assertEquals(PUSH_MESSAGE, { title: 'Cascade', body: 'New post to approve', url: './#posts', tag: 'social' });
});

Deno.test('run: a row for this week already: skipped, nothing else read', async () => {
  const f = fake({ weekExists: async () => true });
  assertEquals(await runDraft(f.deps), { ok: true, skipped: 'exists', week_start: '2026-12-14' });
  assertEquals(f.inserted.length, 0);
});

Deno.test('run: a unique clash on insert (another run made it) is skipped and nobody is pushed', async () => {
  const f = fake({ insert: async () => 'exists' });
  assertEquals(await runDraft(f.deps), { ok: true, skipped: 'exists', week_start: '2026-12-14' });
  assertEquals(f.pushed.length, 0);
});

Deno.test('run: the model fails, the template still lands', async () => {
  const f = fake({ model: async () => { throw new Error('openrouter_503'); } });
  const out = await runDraft(f.deps);
  assert(out.ok && 'created' in out && out.created.caption_source === 'template' && out.created.caption_reason === 'model_openrouter_503');
  assertEquals(f.inserted[0].caption, TEMPLATE.tip);
});

Deno.test('run: no library, no photo, a failed read or insert: no row and a reason', async () => {
  assertEquals(await runDraft(fake({ library: async () => null }).deps), { ok: false, reason: 'library_failed' });
  assertEquals(await runDraft(fake({ library: async () => ({ base: 'https://x.invalid/', photos: [{ key: 'p', file: 'p.jpg', kinds: ['feature'] }] }) }).deps), { ok: false, reason: 'no_photo' });
  assertEquals(await runDraft(fake({ weekExists: async () => null }).deps), { ok: false, reason: 'rpc_failed' });
  assertEquals(await runDraft(fake({ usedPhotos: async () => null }).deps), { ok: false, reason: 'rpc_failed' });
  assertEquals(await runDraft(fake({ insert: async () => null }).deps), { ok: false, reason: 'insert_failed' });
});

Deno.test('push: no VAPID, no phones, already claimed, a gone phone, one retry on a transient answer', async () => {
  const noPush = await runDraft(fake({ push: null }).deps);
  assert(noPush.ok && 'push' in noPush && noPush.push.status === 'push_not_configured');
  const none = await runDraft(fake({ recipients: async () => [] }).deps);
  assert(none.ok && 'push' in none && none.push.status === 'no_recipients');
  const taken = fake({ claim: async () => false });
  const t = await runDraft(taken.deps);
  assert(t.ok && 'push' in t && t.push.status === 'already_sent' && taken.pushed.length === 0);
  const f = fake({ results: [{ ok: false, status: 503, gone: false, transient: true }, ok, { ok: false, status: 410, gone: true, transient: false }] });
  const out = await runDraft(f.deps);
  assert(out.ok && 'push' in out);
  if (out.ok && 'push' in out) assertEquals(out.push, { status: 'sent', sent: 1, gone: 1, failed: 0 });
  assertEquals(f.pushed, ['s1', 's1', 's2']);
  assert(f.calls.includes('delete:s2') && f.calls.includes('touch:s1'));
});

// ---- the request ------------------------------------------------------------------------------------------------------------------------------------------------------
Deno.test('handle: preflight, POST only, the caller check before anything runs', async () => {
  const f = fake();
  assertEquals((await handle(new Request('https://x.invalid/', { method: 'OPTIONS' }), { authorized: () => false, deps: f.deps })).status, 200);
  assertEquals((await handle(new Request('https://x.invalid/', { method: 'GET' }), { authorized: () => true, deps: f.deps })).status, 405);
  const r = await handle(new Request('https://x.invalid/', { method: 'POST', body: '{}' }), { authorized: () => false, deps: f.deps });
  assertEquals([r.status, await r.json()], [401, { ok: false, reason: 'unauthorized' }]);
  assertEquals(f.calls.length, 0);
  const good = await handle(new Request('https://x.invalid/', { method: 'POST', body: '{"source":"cron"}' }), { authorized: () => true, deps: f.deps });
  assertEquals(good.status, 200);
});

// ---- deps: the exact names ----------------------------------------------------------------------------------------------------------------------------------------------
Deno.test('deps: the table, columns, filters and RPC names; the library URL from env; the model from env', async () => {
  const log: string[] = [];
  const q = (t: string) => {
    const chain: Record<string, unknown> = {};
    const rec = (m: string) => (...a: unknown[]) => { log.push(`${t}.${m}(${JSON.stringify(a)})`); return chain; };
    for (const m of ['select', 'eq', 'order', 'limit', 'insert', 'single', 'delete', 'update', 'in']) chain[m] = rec(m);
    chain.then = (res: (v: unknown) => void) => res(t === 'social_posts' && log.at(-1)?.includes('single') ? { data: { id: 'new-id' }, error: null } : { data: [], error: null });
    return chain;
  };
  const db: DbLike = { from: q, rpc: (fn, args) => { log.push(`rpc ${fn} ${JSON.stringify(args ?? null)}`); return Promise.resolve({ data: fn === 'staff_push_claim_v1' ? true : [], error: null }); } };
  const fetched: string[] = [];
  const fetcher = (async (u: string) => { fetched.push(String(u)); return new Response(JSON.stringify(LIB_RAW), { status: 200 }); }) as unknown as typeof fetch;
  const env = (k: string) => ({ SOCIAL_LIBRARY_URL: 'https://lib.invalid/library.json' } as Record<string, string>)[k];
  const d = makeDeps({ db, env, nowMs: () => NOW, push: null, fetcher, timeout: () => undefined });
  assertEquals(await d.weekExists('2026-12-14'), false);
  assertEquals(await d.library(), LIB_RAW);
  assertEquals(fetched, ['https://lib.invalid/library.json']);
  assertEquals(await d.usedPhotos(), []);
  assertEquals(await d.insert({ property_id: 'p', week_start: '2026-12-14', kind: 'tip', photo_key: 'k', image_url: 'https://x', caption: 'c', hashtags: [], publish_at: 'x' }), 'new-id');
  assertEquals(await d.recipients(), []);
  assertEquals(await d.claim('social:a'), true);
  assertEquals(log.slice(0, 3), [
    'social_posts.select(["id"])', 'social_posts.eq(["property_id","6ae230f4-c189-4547-84b1-cb6e0b2cc9bd"])', 'social_posts.eq(["week_start","2026-12-14"])',
  ]);
  assert(log.includes('social_posts.select(["photo_key,week_start"])') && log.includes('social_posts.order(["week_start",{"ascending":false}])'));
  assert(log.includes('rpc staff_push_inbox_recipients_v1 null') && log.includes('rpc staff_push_claim_v1 {"p_key":"social:a"}'));
  assertEquals(draftModel((k) => ({ SOCIAL_DRAFT_MODEL: 'x/y' } as Record<string, string>)[k]), 'x/y');
  assertEquals(draftModel((k) => ({ CASCADE_OPENROUTER_MODEL: 'g/h' } as Record<string, string>)[k]), 'g/h');
  assertEquals(draftModel(() => undefined), 'google/gemini-3.6-flash');
  // a library URL that is not https is never fetched
  const d2 = makeDeps({ db, env: (k) => (k === 'SOCIAL_LIBRARY_URL' ? 'http://lib.invalid/x.json' : undefined), nowMs: () => NOW, push: null, fetcher, timeout: () => undefined });
  assertEquals(await d2.library(), null);
  assertEquals(fetched.length, 1);
});

Deno.test('deps: a unique clash on insert reads as exists', async () => {
  const chain: Record<string, unknown> = {};
  for (const m of ['insert', 'select', 'single']) chain[m] = () => chain;
  chain.then = (res: (v: unknown) => void) => res({ data: null, error: { code: '23505' } });
  const db: DbLike = { from: () => chain, rpc: () => Promise.resolve({ data: null, error: null }) };
  const d = makeDeps({ db, env: () => undefined, nowMs: () => NOW, push: null });
  assertEquals(await d.insert({ property_id: 'p', week_start: 'w', kind: 'tip', photo_key: 'k', image_url: 'https://x', caption: 'c', hashtags: [], publish_at: 'x' }), 'exists');
});

Deno.test('model call: no key throws before any request; JSON mode with the chosen model', async () => {
  const { makeCallModel } = await import('./deps.ts');
  const sent: Array<{ url: string; body: Record<string, unknown>; auth: string }> = [];
  const fetcher = (async (u: string, init: RequestInit) => {
    sent.push({ url: String(u), body: JSON.parse(String(init.body)), auth: String((init.headers as Record<string, string>).Authorization) });
    return new Response(JSON.stringify({ model: 'google/gemini-3.6-flash', choices: [{ message: { content: '{"caption":"x"}' }, finish_reason: 'stop' }] }), { status: 200 });
  }) as unknown as typeof fetch;
  let threw = false;
  try { await makeCallModel(() => undefined, fetcher, () => undefined)('s', 'q', 1000); } catch { threw = true; }
  assert(threw && sent.length === 0);
  const r = await makeCallModel((k) => ({ CASCADE_OPENROUTER_BOT_KEY: 'test-key' } as Record<string, string>)[k], fetcher, () => undefined)('s', 'q', 1000);
  assertEquals(r, { text: '{"caption":"x"}', model: 'google/gemini-3.6-flash' });
  assertEquals(sent[0].url, 'https://openrouter.ai/api/v1/chat/completions');
  assertEquals(sent[0].body.response_format, { type: 'json_object' });
  assertEquals(sent[0].body.model, 'google/gemini-3.6-flash');
});
