// deno test --no-lock --allow-env --allow-read supabase/functions/report-problem/
// r6 set B (board R6MProblem): the body check, the team post's words, and the order of events (saved first, posted once, a failed post loses nothing).
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { type Body, type Deps, handle, parseBody, type Saved, teamText } from './problem.ts';

const P = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
const KEY = 'pb-0123456789abcdef';
const req = (body: unknown, o: { auth?: string | null; method?: string } = {}) => new Request('https://x.test/report-problem', {
  method: o.method ?? 'POST',
  headers: { 'Content-Type': 'application/json', ...(o.auth === null ? {} : { Authorization: o.auth ?? 'Bearer caller-token' }) },
  body: (o.method ?? 'POST') === 'POST' ? (typeof body === 'string' ? body : JSON.stringify(body)) : undefined,
});
const good = { propertyId: P, text: '  Bathroom fan is very noisy  ', blocks: true, photoPath: `${P}/u1/sub/fan.jpg`, key: KEY };
const saved: Saved = { ok: true, id: 'wo-1', created: true, title: 'Bathroom fan is very noisy', blocks_arrival: true, reporter: 'Zz Cleaner',
  photo_path: `${P}/u1/sub/fan.jpg`, next_guest: 'Ana', next_checkin: '2026-12-24' };

function fake(answer: { data: Saved | null; error: { message: string } | null }, o: { postOk?: boolean[]; sign?: string | null; noBot?: boolean } = {}) {
  const calls: string[] = [], posts: Array<{ method: string; body: Record<string, unknown> }> = [], seen: { token?: string; body?: Body } = {};
  const oks = [...(o.postOk ?? [])];
  const deps: Deps = {
    save: async (token, b) => { calls.push('save'); seen.token = token; seen.body = b; return answer; },
    sign: async (p) => { calls.push(`sign:${p}`); return o.sign === undefined ? 'https://signed.test/fan.jpg' : o.sign; },
    post: o.noBot ? null : async (method, body) => { calls.push(`post:${method}`); posts.push({ method, body }); return { ok: oks.length ? oks.shift()! : true }; },
  };
  return { deps, calls, posts, seen };
}

Deno.test('parseBody: trims the text, keeps the flag and the photo; refuses what the database would refuse', () => {
  assertEquals(parseBody(good), { propertyId: P, text: 'Bathroom fan is very noisy', blocks: true, photoPath: `${P}/u1/sub/fan.jpg`, key: KEY });
  assertEquals(parseBody({ ...good, blocks: 'yes', photoPath: '  ' })?.blocks, false);
  assertEquals(parseBody({ ...good, photoPath: '' })?.photoPath, null);
  assertEquals(parseBody({ ...good, text: ' ab ' }), null);
  assertEquals(parseBody({ ...good, text: 'x'.repeat(1001) }), null);
  assertEquals(parseBody({ ...good, key: 'short' }), null);
  assertEquals(parseBody({ ...good, propertyId: 'nope' }), null);
  assertEquals(parseBody({ ...good, photoPath: `${P}/u1/../x.jpg` }), null);
  assertEquals(parseBody(null), null);
});

Deno.test('teamText: the old first lines, then who reported it and the next guest; no flag, no next guest, no name', () => {
  assertEquals(teamText('Fan is noisy', saved),
    'Problem: Fan is noisy\nBlocks the next guest\nReported by Zz Cleaner in the Staff app\nNext guest: Ana on 24 Dec\nIt is on Needs you. Close it on Tasks when it is fixed.');
  assertEquals(teamText('Dryer will not start', { ok: true, blocks_arrival: false, reporter: null, next_checkin: null }),
    'Problem: Dryer will not start\nReported in the Staff app\nIt is on Needs you. Close it on Tasks when it is fixed.');
});

Deno.test('saved under the caller\'s own token, then the photo is posted to the team group with the words as its caption', async () => {
  const f = fake({ data: saved, error: null });
  const res = await handle(req(good), f.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, id: 'wo-1', created: true, posted: true });
  assertEquals(f.calls, ['save', `sign:${P}/u1/sub/fan.jpg`, 'post:sendPhoto']);
  assertEquals(f.seen.token, 'caller-token');
  assertEquals(f.seen.body?.text, 'Bathroom fan is very noisy');
  assertEquals(f.posts[0].body.photo, 'https://signed.test/fan.jpg');
  assert(String(f.posts[0].body.caption).startsWith('Problem: Bathroom fan is very noisy\nBlocks the next guest'));
});

Deno.test('no photo, or a photo that cannot be sent: the words go as a message', async () => {
  const a = fake({ data: { ...saved, photo_path: null }, error: null });
  assertEquals((await (await handle(req({ ...good, photoPath: null }), a.deps)).json()).posted, true);
  assertEquals(a.calls, ['save', 'post:sendMessage']);
  const b = fake({ data: saved, error: null }, { postOk: [false, true] });
  assertEquals((await (await handle(req(good), b.deps)).json()).posted, true);
  assertEquals(b.calls, ['save', `sign:${P}/u1/sub/fan.jpg`, 'post:sendPhoto', 'post:sendMessage']);
  const c = fake({ data: saved, error: null }, { sign: null });
  await handle(req(good), c.deps);
  assertEquals(c.calls, ['save', `sign:${P}/u1/sub/fan.jpg`, 'post:sendMessage']);
});

Deno.test('a failed post or no bot loses nothing: saved, posted false', async () => {
  const a = fake({ data: { ...saved, photo_path: null }, error: null }, { postOk: [false] });
  assertEquals(await (await handle(req(good), a.deps)).json(), { ok: true, id: 'wo-1', created: true, posted: false });
  const b = fake({ data: saved, error: null }, { noBot: true });
  assertEquals(await (await handle(req(good), b.deps)).json(), { ok: true, id: 'wo-1', created: true, posted: false });
  assertEquals(b.calls, ['save']);
});

Deno.test('the same key again: saved once, posted once', async () => {
  const f = fake({ data: { ...saved, created: false }, error: null });
  assertEquals(await (await handle(req(good), f.deps)).json(), { ok: true, id: 'wo-1', created: false, posted: false });
  assertEquals(f.calls, ['save']);
});

Deno.test('refusals: no token 401, bad body 400, not allowed 403, the database\'s own refusals 400, no answer 503; nothing is posted', async () => {
  const f = fake({ data: saved, error: null });
  assertEquals((await handle(req(good, { auth: null }), f.deps)).status, 401);
  assertEquals((await handle(req('not json'), f.deps)).status, 400);
  assertEquals((await handle(req({ ...good, text: 'ab' }), f.deps)).status, 400);
  assertEquals((await handle(req(good, { method: 'GET' }), f.deps)).status, 405);
  assertEquals((await handle(req(good, { method: 'OPTIONS' }), f.deps)).status, 204);
  assertEquals(f.calls, []);
  const no = fake({ data: { ok: false, reason: 'not_authorized' }, error: null });
  const r403 = await handle(req(good), no.deps);
  assertEquals([r403.status, (await r403.json()).error], [403, 'not_authorized']);
  const bad = fake({ data: { ok: false, reason: 'bad_photo_path' }, error: null });
  const r400 = await handle(req(good), bad.deps);
  assertEquals([r400.status, (await r400.json()).error], [400, 'bad_photo_path']);
  const down = fake({ data: null, error: { message: 'function staff_problem_report_v1 does not exist' } });
  const r503 = await handle(req(good), down.deps);
  assertEquals([r503.status, (await r503.json()).error], [503, 'unavailable']);
  assertEquals([...no.calls, ...bad.calls, ...down.calls], ['save', 'save', 'save']);
});
